#!/bin/bash
# Builds ClipVault.app into ./build using only SwiftPM (Xcode is not required).
#
#   ./scripts/build.sh                 release build, universal if the toolchain allows
#   CONFIG=debug ./scripts/build.sh    debug build for the host architecture
#   UNIVERSAL=0 ./scripts/build.sh     host architecture only (faster)
#
# By default the app is ad-hoc signed, which is all a local build needs.
# To sign for distribution, set SIGN_IDENTITY to the name of a signing
# certificate in your keychain (see BUILD.md).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
UNIVERSAL="${UNIVERSAL:-1}"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
BUNDLE_ID="${BUNDLE_ID:-com.clipvault.app}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="$ROOT/build/ClipVault.app"

ARCH_FLAGS=()
if [[ "$CONFIG" == "release" && "$UNIVERSAL" == "1" ]]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

echo "==> Building ClipVault $VERSION ($CONFIG)"
if ! swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product ClipVault; then
    if [[ ${#ARCH_FLAGS[@]} -gt 0 ]]; then
        echo "==> Universal build failed; falling back to the host architecture"
        ARCH_FLAGS=()
        swift build -c "$CONFIG" --product ClipVault
    else
        exit 1
    fi
fi
BIN_DIR="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

echo "==> Assembling build/ClipVault.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ClipVault" "$APP/Contents/MacOS/ClipVault"

ICONSET="$ROOT/build/AppIcon.iconset"
rm -rf "$ICONSET"
swift "$ROOT/scripts/make-icon.swift" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD_NUMBER@/$BUILD_NUMBER/g" -e "s/@BUNDLE_ID@/$BUNDLE_ID/g" \
    "$ROOT/Resources/Info.plist.template" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" > /dev/null

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Signing (ad-hoc)"
    codesign --force --sign - "$APP"
else
    echo "==> Signing with the configured identity"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"

echo "==> Done: build/ClipVault.app"
echo "    architectures: $(lipo -archs "$APP/Contents/MacOS/ClipVault")"
