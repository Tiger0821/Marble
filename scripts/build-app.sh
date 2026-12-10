#!/bin/bash
# Builds Marble.app (release) with the depth model and photos bundled, and installs it to
# ~/Applications (outside iCloud Desktop sync, and where Launch at Login expects it).
# Usage: scripts/build-app.sh [--run]      Override the destination with MARBLE_INSTALL_DIR.
#
# Signing is ad hoc by default, which gives every build a new identity: macOS then asks for
# Automation permission (used by Lyrics) again after each rebuild. Set MARBLE_SIGN_IDENTITY to a
# certificate in your keychain (`security find-identity -p codesigning` lists them; a free
# "Apple Development" one works) to keep the permission across builds. To reset it:
#   tccutil reset AppleEvents local.marble.livewallpaper
set -euo pipefail
cd "$(dirname "$0")/.."
DEST_DIR="${MARBLE_INSTALL_DIR:-$HOME/Applications}"

MODEL=Models/DepthAnythingV2SmallF16.mlmodelc
if [ ! -d "$MODEL" ]; then
    echo "Missing $MODEL — run scripts/fetch-model.sh first (or the app falls back to a simpler depth estimate)." >&2
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Marble"

mkdir -p "$DEST_DIR"
APP="$DEST_DIR/Marble.app"
pkill -x Marble 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Marble"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -d "$MODEL" ] && cp -R "$MODEL" "$APP/Contents/Resources/"
[ -d Photos ] && cp -R Photos "$APP/Contents/Resources/Photos"
# The static backup wallpaper bundled with the app (used until Marble renders stills for the
# actual screens, or if it can't render at all).
"$BIN" --backdrop "$APP/Contents/Resources/Backdrop.png" --photo Photos/tim-wired.png >/dev/null 2>&1 \
    || echo "warning: couldn't render the bundled backup wallpaper" >&2

xattr -cr "$APP"
SIGN_IDENTITY="${MARBLE_SIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1)), signed with ${MARBLE_SIGN_IDENTITY:-an ad-hoc signature}"

if [ "${1:-}" = "--run" ]; then
    open "$APP"
fi
