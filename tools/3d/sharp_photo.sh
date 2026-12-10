#!/bin/bash
# Makes a photo's local SHARP result for Marble, in one go:
#   photo with a 3D bust beside it (<photo>.bust)  → Busts/<photo>.bust with a SHARP face
#   any other photo (drawn as a 2.5D relief)       → Busts/<photo>.depth, SHARP's depth
# Busts/ is ~/Library/Application Support/Marble/Busts, outside the repo: SHARP's license is
# research-only, so nothing it makes is committed or released (see SHARP_PLAN.md).
#
# usage: tools/3d/sharp_photo.sh <photo>
# Needs SHARP set up as in tools/3d/README.md ("SHARP face (local only)"); override the places
# with SHARP_DIR (default ~/Developer/sharp) and WORK_DIR (default ~/Developer/3d-tools/work).
set -euo pipefail
[ -f "${1:-}" ] || { echo "usage: $0 <photo>  (no photo at '${1:-}')" >&2; exit 1; }
PHOTO="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SHARP_DIR="${SHARP_DIR:-$HOME/Developer/sharp}"
NAME="$(basename "${PHOTO%.*}")"
SAFE="$(printf '%s' "$NAME" | tr -c 'A-Za-z0-9._-' '_')"
W="${WORK_DIR:-$HOME/Developer/3d-tools/work}/$SAFE"
BUSTS="$HOME/Library/Application Support/Marble/Busts"
CKPT="$SHARP_DIR/checkpoints/sharp_2572gikvuh.pt"
[ -f "$CKPT" ] || { echo "SHARP isn't set up: missing $CKPT (see tools/3d/README.md)" >&2; exit 1; }
[ -x "$REPO/tools/3d/landmarks" ] || swiftc -O "$REPO/tools/3d/landmarks.swift" -o "$REPO/tools/3d/landmarks"
source "$SHARP_DIR/.venv/bin/activate"

echo "1/3 Marble's crop of the photo"
[ -x "$REPO/.build/release/Marble" ] || (cd "$REPO" && swift build -c release >/dev/null)
mkdir -p "$W/in"
MARBLE_NO_LOCAL_BUSTS=1 "$REPO/.build/release/Marble" --dump-relief "$PHOTO" "$W" 2>/dev/null | grep -v FBBA
cp "$W/color.png" "$W/in/$SAFE.png"

echo "2/3 SHARP (about a minute)"
sharp predict -i "$W/in" -o "$W/sharp" -c "$CKPT" 2>&1 | grep -E "Running|Saving|Error|error" || true

echo "3/3 Depth for Marble"
mkdir -p "$BUSTS"
BESIDE="${PHOTO%.*}.bust"
if [ -f "$BESIDE" ]; then
    python "$REPO/tools/3d/sharp_depth.py" "$W/sharp/$SAFE.ply" "$W" "$W/depth"
    python "$REPO/tools/3d/sharp_face.py" "$BESIDE" "$W" "$W/depth" "$BUSTS/$NAME.bust" "$W/prev" 2>&1 | grep -v FBBA
else
    python "$REPO/tools/3d/sharp_depth.py" "$W/sharp/$SAFE.ply" "$W" "$W/depth" "$BUSTS/$NAME.depth"
fi
echo "Done. In Marble, pick the photo, then Settings › Wallpaper › Face: With SHARP."
