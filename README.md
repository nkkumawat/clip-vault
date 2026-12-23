<div align="center">

# ClipVault

### A free, open-source clipboard manager for macOS

Searchable clipboard history for text, images, files, links and code — private by design, built natively in Swift, and stored only on your Mac.

![Platform: macOS 13+](https://img.shields.io/badge/platform-macOS%2013%2B-blue)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange)
![Version 1.0.0](https://img.shields.io/badge/version-1.0.0-brightgreen)
![Dependencies: none](https://img.shields.io/badge/dependencies-none-lightgrey)

[Install](#install) · [Features](#features) · [Usage](#usage) · [Privacy](#privacy-and-security) · [Development](#development) · [FAQ](#faq)

</div>

---

ClipVault is a lightweight menu bar app that remembers everything you copy on your Mac and lets you find it again in a keystroke. Press <kbd>⌘</kbd><kbd>⇧</kbd><kbd>V</kbd>, type a few letters, and press <kbd>↩</kbd> to reuse anything from your clipboard history.

It is written in Swift with AppKit and SwiftUI, has **no third-party dependencies**, contains **no networking code**, and keeps your history in a local SQLite database that can be encrypted with AES-256-GCM.

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [First launch](#first-launch)
- [Usage](#usage)
- [Privacy and security](#privacy-and-security)
- [Development](#development)
- [Uninstall](#uninstall)
- [FAQ](#faq)
- [Contributing](#contributing)

## Features

### Clipboard history

- Captures **text, rich text, HTML, images, files, PDFs, links, colors and code**
- Keeps 1,000 items by default; the limit and retention period are configurable, including unlimited
- De-duplicates repeated copies (move to top, keep in place, or allow duplicates)
- **Pin**, **favorite**, **tag** and group items into **collections**
- Paste as plain text, paste several items sequentially, or join them by new lines, commas or as a Markdown list

### Fast search

- Full-text search backed by SQLite FTS5, with optional fuzzy matching
- Structured filters you can combine with free text:

  | Filter | Example |
  | --- | --- |
  | `type:` | `type:image`, `type:code`, `type:link` |
  | `app:` | `app:"Google Chrome"` |
  | `is:` | `is:pinned`, `is:favorite`, `is:sensitive` |
  | `before:` `after:` `on:` | `after:7d`, `on:yesterday`, `before:2026-01-31` |
  | `tag:` `collection:` | `tag:work` |
  | `lang:` | `lang:swift` |
  | Negation | `-type:image` |

### Developer tools

- **Language detection and syntax highlighting** for Go, Python, JavaScript, TypeScript, Java, Swift, Kotlin, Rust, C, C++, SQL, Bash, JSON, YAML, XML, HTML, CSS, Markdown, Dockerfile and Terraform
- **Text transforms:** format, minify, escape and unescape JSON; Base64 and URL encode/decode; `camelCase`, `snake_case`, `kebab-case`, Title Case, upper and lower case; sort lines, remove duplicate lines, trim whitespace, wrap as a Markdown code block
- **Smart detection** of emails, phone numbers, URLs, IP addresses, UUIDs, JSON, JWTs, hex colors, dates and addresses, with matching one-click actions
- **Image tools:** convert between PNG and JPEG, resize, compress, copy as Base64 or data URI
- UUID generator

### Automation rules

Build rules that run when something is copied.

- **Conditions:** contains text, matches a regular expression, content type, source app, URL domain, file extension, text length, looks sensitive
- **Actions:** add a tag, add to a collection, pin, mark as favorite, ignore, exclude from history, save a transformed copy, show a notification

### Customization

- Light, dark or system theme; compact or comfortable density; adjustable preview pane
- Rebindable global and in-popup keyboard shortcuts, with conflict detection against macOS-reserved shortcuts
- Launch at login, optional Dock icon

### Import, export and backup

- Export and import history as JSON, with images and PDFs inline or as separate files
- Whole-store backup and restore

## Requirements

| | |
| --- | --- |
| **To run** | macOS 13 (Ventura) or later |
| **To build** | Swift 5.9 or later — Xcode **or** the Xcode Command Line Tools |

Check your toolchain:

```bash
swift --version
```

If the command is missing, install the Command Line Tools:

```bash
xcode-select --install
```

## Install

ClipVault is installed by building it from source. The build needs only SwiftPM — the full Xcode app is not required.

### Option 1 — Build and install (recommended)

**1. Clone the repository**

```bash
git clone https://github.com/nkkumawat/clip-vault.git
cd clip-vault
```

**2. Build the app**

```bash
./scripts/build.sh
```

This produces `build/ClipVault.app`, ad-hoc signed for local use.

**3. Move it to Applications**

```bash
cp -R build/ClipVault.app /Applications/
```

**4. Launch it**

```bash
open /Applications/ClipVault.app
```

ClipVault appears in the menu bar. It has no Dock icon by default.

### Option 2 — Build a DMG installer

To install on another Mac, or to keep an installer around:

```bash
./scripts/package.sh
```

This writes `dist/ClipVault-<version>.dmg` and `dist/ClipVault-<version>.zip` and prints their SHA-256 checksums. Open the DMG and drag **ClipVault** onto **Applications**.

> **Note**
> A locally built app is ad-hoc signed, not notarized. If you copy it to a different Mac, macOS Gatekeeper will block the first launch: Control-click the app, choose **Open**, then confirm.

### Build options

| Variable | Default | Effect |
| --- | --- | --- |
| `CONFIG` | `release` | Set to `debug` for a debug build |
| `UNIVERSAL` | `1` | Tries an arm64 + x86_64 build, falling back to the host architecture. Set to `0` to build for the host only (faster) |
| `SIGN_IDENTITY` | `-` (ad-hoc) | Name of a signing certificate in your keychain, for distribution builds |
| `BUNDLE_ID` | `com.clipvault.app` | Bundle identifier |
| `NOTARY_PROFILE` | unset | `notarytool` keychain profile; when set, `package.sh` notarizes and staples the DMG |

Example:

```bash
UNIVERSAL=0 CONFIG=debug ./scripts/build.sh
```

## First launch

1. **Open the history** with <kbd>⌘</kbd><kbd>⇧</kbd><kbd>V</kbd>, or click the menu bar icon.
2. **Grant Accessibility access (optional).** ClipVault needs it only to paste directly into the active app. Without it, selecting an item copies it and you paste with <kbd>⌘</kbd><kbd>V</kbd> yourself. Enable it under **System Settings → Privacy & Security → Accessibility**. ClipVault asks for this permission only when you trigger it.
3. **Start at login (optional).** Turn on **Settings → Launch at login**.

## Usage

### Keyboard shortcuts

All shortcuts can be changed in Settings.

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd><kbd>⇧</kbd><kbd>V</kbd> | Open clipboard history (global) |
| <kbd>↑</kbd> <kbd>↓</kbd> | Move selection |
| <kbd>⇧</kbd><kbd>↑</kbd> <kbd>⇧</kbd><kbd>↓</kbd> | Extend selection |
| <kbd>↩</kbd> | Copy selected |
| <kbd>⌘</kbd><kbd>↩</kbd> | Paste selected |
| <kbd>⌘</kbd><kbd>⇧</kbd><kbd>↩</kbd> | Paste as plain text |
| <kbd>⌘</kbd><kbd>1</kbd> … <kbd>⌘</kbd><kbd>9</kbd> | Use the item at that position |
| <kbd>⌘</kbd><kbd>F</kbd> | Search |
| <kbd>⌘</kbd><kbd>K</kbd> | Show actions |
| <kbd>⌘</kbd><kbd>P</kbd> | Toggle pin |
| <kbd>⌘</kbd><kbd>D</kbd> | Toggle favorite |
| <kbd>⌘</kbd><kbd>⌫</kbd> | Delete selected |
| <kbd>⌘</kbd><kbd>⇧</kbd><kbd>A</kbd> | Select all |
| <kbd>⌘</kbd><kbd>,</kbd> | Open settings |
| <kbd>⌘</kbd><kbd>/</kbd> | Shortcut help |

<kbd>↩</kbd> copies by default. To make it paste instead, change the default action in Settings.

### Search examples

```text
invoice type:pdf after:30d
app:Xcode lang:swift
is:pinned -type:image
tag:work on:yesterday
```

## Privacy and security

Your clipboard never leaves your Mac.

- **Local only.** History lives in `~/Library/Application Support/ClipVault/`. ClipVault contains no networking code, no analytics and no telemetry.
- **Optional encryption at rest.** Item text and binary payloads are sealed with AES-256-GCM. The key is stored in your login Keychain and is bound to this device. Metadata — timestamps, source app, content type, sizes, tag and collection names — stays in plaintext so filtering and sorting work without decrypting everything.
- **Sensitive data detection.** Private keys, JWTs, API keys, access tokens and card-like numbers are flagged, masked in lists and, by default, deleted after 10 minutes. Text that merely looks like a password is masked but not auto-expired. Detection is best effort: it is a safety net, not a guarantee.
- **Password managers are excluded by default,** including 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Enpass, NordPass, Proton Pass, Keeper, Strongbox, RoboForm, Keychain Access and Apple Passwords. You can add other apps and text patterns.
- **Respects private clipboard markers.** Content that apps mark as concealed or transient is skipped.
- **Pause any time.** Clipboard monitoring can be paused from Settings or with a shortcut you assign.
- **Exports are plaintext.** A JSON export is unencrypted even when the history is encrypted; sensitive items can be left out. Backups of an encrypted history stay encrypted and can be restored only on a Mac that has the same Keychain key.

## Development

```bash
swift build            # debug build
./scripts/test.sh      # run the test suite
./scripts/build.sh     # build build/ClipVault.app
./scripts/package.sh   # build dist/ClipVault-<version>.dmg and .zip
```

### Project layout

```text
Sources/
  ClipVaultCore/   Capture, storage, search, security, automation, developer tools (no UI)
  ClipVault/       The menu bar app (AppKit + SwiftUI)
Tests/
  ClipVaultCoreTests/
scripts/           build.sh, package.sh, test.sh, make-icon.swift
Resources/         Info.plist template
```

The only system library linked beyond Apple's frameworks is `sqlite3`, which ships with macOS.

## Uninstall

1. Quit ClipVault from its menu bar icon.
2. Delete the app:

   ```bash
   rm -rf /Applications/ClipVault.app
   ```

3. To also delete your clipboard history — this cannot be undone:

   ```bash
   rm -rf ~/Library/Application\ Support/ClipVault
   ```

If you enabled encryption, you can also remove the item labelled **ClipVault database encryption key** in Keychain Access.

## FAQ

**Is ClipVault free?**
Yes. ClipVault is free and open source.

**Does ClipVault send my clipboard anywhere?**
No. The app contains no networking code. History is stored only in `~/Library/Application Support/ClipVault/` on your Mac.

**Which macOS versions are supported?**
macOS 13 Ventura and later.

**Does it work on Apple Silicon and Intel Macs?**
The build script attempts a universal (arm64 + x86_64) binary and falls back to your Mac's own architecture if the toolchain cannot produce one. A build made on your own Mac always runs on that Mac.

**Do I need Xcode?**
No. The Xcode Command Line Tools are enough.

**Why does ClipVault ask for Accessibility access?**
Only to paste into the active app for you by sending <kbd>⌘</kbd><kbd>V</kbd>. Clipboard history, search and copy work without it.

**Does it store passwords?**
Apps in the exclusion list, which includes common password managers, are never captured, and content marked as concealed is skipped. Other secrets are detected on a best-effort basis and masked or expired according to your settings.

**Where is the menu bar icon or Dock icon?**
ClipVault runs as a menu bar app with no Dock icon. You can enable one under **Settings → Show Dock icon**.

## Contributing

Issues and pull requests are welcome at [github.com/nkkumawat/clip-vault](https://github.com/nkkumawat/clip-vault).

Before opening a pull request, run the tests:

```bash
./scripts/test.sh
```

---

<div align="center">

**ClipVault** — clipboard history for macOS that stays on your Mac.

</div>
