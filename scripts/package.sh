#!/bin/bash
# Packages build/ClipVault.app as a ZIP and a DMG in ./dist.
# Builds the app first if it is missing (or always, with REBUILD=1).
#
# Notarization is optional and not needed for local use: see BUILD.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="$(tr -d '[:space:]' < VERSION)"
APP="$ROOT/build/ClipVault.app"
DIST="$ROOT/dist"
ZIP="$DIST/ClipVault-$VERSION.zip"
DMG="$DIST/ClipVault-$VERSION.dmg"

if [[ ! -d "$APP" || "${REBUILD:-0}" == "1" ]]; then
    "$ROOT/scripts/build.sh"
fi

mkdir -p "$DIST"
rm -f "$ZIP" "$DMG"

echo "==> Creating dist/ClipVault-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "==> Creating dist/ClipVault-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "ClipVault $VERSION" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Notarizing"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
fi

echo "==> Done"
(cd "$DIST" && ls -lh "ClipVault-$VERSION.zip" "ClipVault-$VERSION.dmg" | awk '{print "    " $5 "  " $9}')
(cd "$DIST" && shasum -a 256 "ClipVault-$VERSION.zip" "ClipVault-$VERSION.dmg" | sed 's/^/    /')
