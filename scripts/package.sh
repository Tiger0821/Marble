#!/bin/bash
# Packages Marble.app for sharing: dist/Marble-<version>.dmg (drag to Applications) and .zip.
# Builds a fresh copy in a temporary folder (your installed Marble keeps running).
# Usage: scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
OUT="$PWD/dist"
mkdir -p "$OUT"
# Build outside iCloud-synced folders (like ~/Desktop): iCloud re-adds Finder metadata to files,
# which codesign rejects.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/marble-package.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/stage"

MARBLE_INSTALL_DIR="$STAGE" scripts/build-app.sh
APP="$STAGE/Marble.app"
codesign --verify --deep --strict "$APP"

ZIP="$OUT/Marble-$VERSION.zip"
DMG="$OUT/Marble-$VERSION.dmg"
rm -f "$ZIP" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"

DMGROOT="$WORK/dmg-root"
mkdir -p "$DMGROOT"
cp -R "$APP" "$DMGROOT/"
ln -s /Applications "$DMGROOT/Applications"
hdiutil create -volname "Marble $VERSION" -srcfolder "$DMGROOT" -ov -format UDZO "$DMG" >/dev/null

echo "Packaged Marble $VERSION:"
ls -lh "$DMG" "$ZIP" | awk '{print "  " $5 "  " $9}'
shasum -a 256 "$DMG" "$ZIP"
