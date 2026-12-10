#!/bin/bash
# Builds Marble.app (release) with the depth model and photos bundled, and installs it to
# ~/Applications (outside iCloud Desktop sync, and where Launch at Login expects it).
# Usage: scripts/build-app.sh [--run]      Override the destination with MARBLE_INSTALL_DIR.
#
# Signing uses MARBLE_SIGN_IDENTITY, else the first free "Apple Development" certificate in your
# keychain (`security find-identity -p codesigning` lists them), else an ad-hoc signature. Ad hoc
# gives every build a new identity, so macOS asks for Automation permission (used by Lyrics) again
# after each rebuild; a certificate keeps it. To reset the permission:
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
# Quit only the copy being replaced (building elsewhere, e.g. for a package, leaves the live one running).
pkill -f "$APP/Contents/MacOS/Marble" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Marble"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -d "$MODEL" ] && cp -R "$MODEL" "$APP/Contents/Resources/"
[ -d Photos ] && cp -R Photos "$APP/Contents/Resources/Photos"
# The static backup wallpaper bundled with the app (used until Marble renders stills for the
# actual screens, or if it can't render at all). Local busts (Application Support/Marble/Busts,
# e.g. made with SHARP) are ignored here so nothing made from them ships inside the app.
MARBLE_NO_LOCAL_BUSTS=1 "$BIN" --backdrop "$APP/Contents/Resources/Backdrop.png" --photo Photos/tim-wired.png >/dev/null 2>&1 \
    || echo "warning: couldn't render the bundled backup wallpaper" >&2

xattr -cr "$APP"
# A stable identity keeps macOS permissions (Automation for Lyrics) across rebuilds: use
# MARBLE_SIGN_IDENTITY, else the keychain's first free "Apple Development" certificate, else ad hoc.
SIGN_IDENTITY="${MARBLE_SIGN_IDENTITY:-$(security find-identity -p codesigning -v 2>/dev/null \
    | awk -F'"' '/Apple Development/ { print $2; exit }')}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1)), signed with $([ "$SIGN_IDENTITY" = "-" ] && echo "an ad-hoc signature" || echo "$SIGN_IDENTITY")"

# The copy you run (not one built elsewhere for a package): give it the SHARP helpers, so it can make
# each photo's local SHARP version by itself when SHARP is set up (tools/3d/README.md). They're copied
# to Application Support because macOS asks before an app reads Desktop or Documents, where a repo
# often lives; their Marble runs this app's. Nothing here goes inside the app.
if [ -z "${MARBLE_INSTALL_DIR:-}" ]; then
    SHARP_TOOLS="$HOME/Library/Application Support/Marble/SharpTools"
    rm -rf "$SHARP_TOOLS"
    mkdir -p "$SHARP_TOOLS/tools/3d" "$SHARP_TOOLS/.build/release"
    cp tools/3d/sharp_photo.sh tools/3d/sharp_depth.py tools/3d/sharp_face.py tools/3d/bustlib.py \
        tools/3d/landmarks.swift "$SHARP_TOOLS/tools/3d/"
    [ -x tools/3d/landmarks ] && cp tools/3d/landmarks "$SHARP_TOOLS/tools/3d/"
    # A launcher, not a link: run from inside the app, Marble finds its depth model as the app does.
    printf '#!/bin/bash\nexec "%s/Contents/MacOS/Marble" "$@"\n' "$APP" > "$SHARP_TOOLS/.build/release/Marble"
    chmod +x "$SHARP_TOOLS/.build/release/Marble"
    defaults write local.marble.livewallpaper sharpTools "$SHARP_TOOLS"
fi

if [ "${1:-}" = "--run" ]; then
    open "$APP"
fi
