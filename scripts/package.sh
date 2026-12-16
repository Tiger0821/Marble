#!/bin/bash
# Packages Marble.app for a release: dist/Marble-<version>.zip and its signature .zip.sig (what
# installed copies update from), and dist/Marble-<version>.dmg (drag to Applications).
# Builds a fresh copy in a temporary folder (your installed Marble keeps running).
# Usage: scripts/package.sh
#
# The zip is signed with the release key in your login Keychain ("Marble update signing key",
# made once with `Marble --update-keygen`; see UPDATE_PLAN.md). MARBLE_UPDATE_KEY_FILE=<file>
# signs with a key file instead (for tests). Publishing is a separate step: this prints the
# `gh release create` command and never runs it.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
PUBLIC_KEY=$(/usr/libexec/PlistBuddy -c "Print MarbleUpdatePublicKey" Resources/Info.plist 2>/dev/null || true)
if [ -z "$PUBLIC_KEY" ]; then
    echo "error: Resources/Info.plist has no MarbleUpdatePublicKey, so installed copies couldn't check this release." >&2
    exit 1
fi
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
# Installed copies only take an update signed by the same Apple team as themselves, and macOS
# keeps Marble's permissions only for the same certificate: an ad hoc build can't be a release.
TEAM=$(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/ { print $2 }')
if [ -z "$TEAM" ] || [ "$TEAM" = "not set" ]; then
    echo "error: the app is signed ad hoc. Releases need your Apple Development certificate (see scripts/build-app.sh)." >&2
    exit 1
fi

ZIP="$OUT/Marble-$VERSION.zip"
DMG="$OUT/Marble-$VERSION.dmg"
rm -f "$ZIP" "$ZIP.sig" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"

# Sign the zip, then check the signature with the public key inside the app, so a release
# signed with the wrong key can't go out.
MARBLE="$APP/Contents/MacOS/Marble"
if [ -n "${MARBLE_UPDATE_KEY_FILE:-}" ]; then
    "$MARBLE" --sign-update "$ZIP" --key-file "$MARBLE_UPDATE_KEY_FILE" > "$ZIP.sig"
else
    "$MARBLE" --sign-update "$ZIP" > "$ZIP.sig"
fi
"$MARBLE" --verify-update "$ZIP" "$ZIP.sig"

DMGROOT="$WORK/dmg-root"
mkdir -p "$DMGROOT"
cp -R "$APP" "$DMGROOT/"
ln -s /Applications "$DMGROOT/Applications"
hdiutil create -volname "Marble $VERSION" -srcfolder "$DMGROOT" -ov -format UDZO "$DMG" >/dev/null

echo "Packaged Marble $VERSION:"
ls -lh "$DMG" "$ZIP" "$ZIP.sig" | awk '{print "  " $5 "  " $9}'
shasum -a 256 "$DMG" "$ZIP"
echo
echo "To publish it (installed copies update from the latest release), write the release notes"
echo "to a file and run:"
echo "  gh release create v$VERSION dist/Marble-$VERSION.zip dist/Marble-$VERSION.zip.sig dist/Marble-$VERSION.dmg --title \"Marble $VERSION\" --notes-file <notes.md>"
