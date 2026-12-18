#!/bin/bash
# End-to-end test of Marble's updater (UPDATE_PLAN.md) on throwaway copies in a temporary
# folder. Never touches ~/Applications/Marble.app, never opens Marble, never uses the real
# signing key: it makes a test key and copies of the app as "1.9" and newer, behind fake feeds.
#
# Usage: scripts/test-update.sh [path/to/Marble.app]
#   Without an app, builds one into the temporary folder first (scripts/build-app.sh).
#   Needs an "Apple Development" certificate in the keychain, as releases do.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/marble-update-test.XXXXXX")"
SERVER_PID=""
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
    [ -n "$SERVER_PID" ] && { kill "$SERVER_PID"; wait "$SERVER_PID"; } 2>/dev/null
    for app in "$ROOT"/relaunch/*.app; do [ -d "$app" ] && "$LSREGISTER" -u "$app" 2>/dev/null; done
    rm -rf "$ROOT"
}
trap cleanup EXIT

if [ $# -ge 1 ]; then
    STAGE="$1"
else
    echo "Building a test copy…"
    MARBLE_INSTALL_DIR="$ROOT/stage" scripts/build-app.sh 2>&1 | grep -E "^error|Build complete" | sed 's/signed with .*/signed/'
    STAGE="$ROOT/stage/Marble.app"
fi
[ -x "$STAGE/Contents/MacOS/Marble" ] || { echo "No app at $STAGE"; exit 1; }
M="$STAGE/Contents/MacOS/Marble"
ID=$(security find-identity -p codesigning -v 2>/dev/null | awk -F'"' '/Apple Development/ { print $2; exit }')
[ -n "$ID" ] || { echo "Needs an Apple Development certificate (releases are signed with one)."; exit 1; }
PB=/usr/libexec/PlistBuddy
W="$ROOT/work"
mkdir -p "$W"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok    $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL  $1"; }

"$M" --update-keygen --key-file "$W/test.key" > "$W/keygen.txt" || { echo "keygen failed"; exit 1; }
PUB=$(tail -1 "$W/keygen.txt")
"$M" --update-keygen --key-file "$W/other.key" > /dev/null

# make_app <dir> <version> <build> [cert|adhoc] [bundle id]: a copy of the app with that version,
# the test key, signed with the certificate (as releases are) or ad hoc.
make_app() {
    local dir=$1 short=$2 build=$3 sign=${4:-cert} bid=${5:-local.marble.livewallpaper}
    rm -rf "$dir"; mkdir -p "$dir"
    ditto "$STAGE" "$dir/Marble.app"
    local plist="$dir/Marble.app/Contents/Info.plist"
    $PB -c "Set :CFBundleShortVersionString $short" -c "Set :CFBundleVersion $build" -c "Set :CFBundleIdentifier $bid" "$plist"
    $PB -c "Delete :MarbleUpdatePublicKey" "$plist" 2>/dev/null
    $PB -c "Add :MarbleUpdatePublicKey string $PUB" "$plist"
    if [ "$sign" = adhoc ]; then codesign --force --deep --sign - "$dir/Marble.app" 2>/dev/null
    else codesign --force --deep --sign "$ID" "$dir/Marble.app" 2>/dev/null; fi
}

# write_feed <feed.json> <tag> <base url> <file>…: a GitHub "latest release" answer listing the files.
write_feed() {
    python3 -I - "$@" <<'PY'
import json, os, sys
out, tag, base, files = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
assets = []
for f in files:
    size = os.path.getsize(f)
    if os.environ.get("SIZE_FIX") and f.endswith(".zip"): size += int(os.environ["SIZE_FIX"])
    assets.append({"name": os.path.basename(f), "size": size, "browser_download_url": base + "/" + os.path.basename(f)})
json.dump({"tag_name": tag, "name": "Marble " + tag.lstrip("v"), "draft": False, "prerelease": False,
           "body": "Test release.", "html_url": "https://github.com/Tiger0821/Marble/releases/tag/" + tag,
           "assets": assets}, open(out, "w"), indent=1)
PY
}

# release <case dir> <tag> <version> <build> [cert|adhoc] [bundle id]: the new app zipped and signed.
release() {
    local dir=$1 tag=$2 short=$3 build=$4 sign=${5:-cert} bid=${6:-local.marble.livewallpaper}
    make_app "$dir/new" "$short" "$build" "$sign" "$bid"
    mkdir -p "$dir/rel"
    ZIP="$dir/rel/Marble-${tag#v}.zip"
    ditto -c -k --keepParent "$dir/new/Marble.app" "$ZIP"
    "$M" --sign-update "$ZIP" --key-file "$W/test.key" > "$ZIP.sig"
}

# install_case <name> <case dir> <expect ok|fail|same> <pattern> [feed url]: a fresh "1.9 (9)" copy
# runs --update-install against the case's feed.
install_case() {
    local name=$1 dir=$2 expect=$3 pattern=$4 url=${5:-"file://$2/rel/feed.json"}
    make_app "$dir/installed" 1.9 9
    local out status
    out=$("$dir/installed/Marble.app/Contents/MacOS/Marble" --update-install --feed "$url" 2>&1); status=$?
    echo "$out" > "$dir/output.txt"
    local app="$dir/installed/Marble.app"
    local now; now="$($PB -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist") ($($PB -c "Print :CFBundleVersion" "$app/Contents/Info.plist"))"
    local intact="yes"; codesign --verify --deep --strict "$app" 2>/dev/null || intact="no"
    if ! echo "$out" | grep -q -- "$pattern"; then bad "$name: output lacks \"$pattern\""; echo "$out" | sed 's/^/        /'; return; fi
    case $expect in
        ok)   [ $status -eq 0 ] && [ "$now" != "1.9 (9)" ] && [ $intact = yes ] && ok "$name → $now" || bad "$name (exit $status, now $now, signature intact $intact)";;
        fail) [ $status -ne 0 ] && [ "$now" = "1.9 (9)" ] && [ $intact = yes ] && ok "$name: refused, still 1.9 (9)" || bad "$name (exit $status, now $now)";;
        same) [ $status -eq 0 ] && [ "$now" = "1.9 (9)" ] && ok "$name: nothing to do" || bad "$name (exit $status, now $now)";;
    esac
}

echo "Updating a copy of Marble from fake feeds:"

C="$W/file"; release "$C" v1.9.1 1.9.1 10
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "file feed: 1.9 → 1.9.1" "$C" ok "Installed 1.9.1"

C="$W/http"; release "$C" v1.10 1.10 10
write_feed "$C/rel/feed.json" v1.10 "http://127.0.0.1:PORT" "$ZIP" "$ZIP.sig"
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory "$C/rel" > "$W/server.log" 2>&1 &
SERVER_PID=$!
PORT=""
for _ in $(seq 50); do PORT=$(grep -oE 'port [0-9]+' "$W/server.log" | awk '{print $2}'); [ -n "$PORT" ] && break; sleep 0.1; done
sed -i '' "s/PORT/$PORT/" "$C/rel/feed.json"
install_case "http download with progress: 1.9 → 1.10" "$C" ok "downloading… 100%" "http://127.0.0.1:$PORT/feed.json"
{ kill "$SERVER_PID"; wait "$SERVER_PID"; } 2>/dev/null; SERVER_PID=""

C="$W/quarantine"; make_app "$C/new" 1.9.1 10
xattr -w com.apple.quarantine "0081;00000000;Test;" "$C/new/Marble.app"
mkdir -p "$C/rel"; ZIP="$C/rel/Marble-1.9.1.zip"
ditto -c -k --keepParent "$C/new/Marble.app" "$ZIP"; "$M" --sign-update "$ZIP" --key-file "$W/test.key" > "$ZIP.sig"
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "quarantined app inside the zip" "$C" ok "Installed 1.9.1"
xattr -p com.apple.quarantine "$C/installed/Marble.app" >/dev/null 2>&1 && bad "quarantine flag still on the new copy" || ok "quarantine flag cleared"

C="$W/tampered"; release "$C" v1.9.1 1.9.1 10
python3 -I -c "import sys; p=sys.argv[1]; b=bytearray(open(p,'rb').read()); b[len(b)//2]^=1; open(p,'wb').write(b)" "$ZIP"
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "one changed byte in the zip" "$C" fail "signature doesn't match"

C="$W/wrongkey"; release "$C" v1.9.1 1.9.1 10
"$M" --sign-update "$ZIP" --key-file "$W/other.key" > "$ZIP.sig"
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "signed with another key" "$C" fail "signature doesn't match"

C="$W/adhoc"; release "$C" v1.9.1 1.9.1 10 adhoc
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
# Another developer's signature (here none) is fine: the release key on the zip proves it's ours.
install_case "app signed ad hoc, not by the team" "$C" ok "Installed 1.9.1"

C="$W/wrongapp"; release "$C" v1.9.1 1.9.1 10 cert com.example.notmarble
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "another app's bundle id" "$C" fail "isn't Marble"

C="$W/samebuild"; release "$C" v1.9.2 1.9.2 9
write_feed "$C/rel/feed.json" v1.9.2 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "newer tag but the same build (downgrade guard)" "$C" fail "isn't newer"

C="$W/size"; release "$C" v1.9.1 1.9.1 10
SIZE_FIX=1 write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "size differs from the release" "$C" fail "wrong size"

C="$W/extra"; make_app "$C/new" 1.9.1 10
mkdir -p "$C/rel" "$C/payload"; ditto "$C/new/Marble.app" "$C/payload/Marble.app"; echo hi > "$C/payload/readme.txt"
ZIP="$C/rel/Marble-1.9.1.zip"; ditto -c -k "$C/payload" "$ZIP"; "$M" --sign-update "$ZIP" --key-file "$W/test.key" > "$ZIP.sig"
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "zip with more than Marble.app" "$C" fail "just Marble.app"

C="$W/unsigned"; release "$C" v1.9.1 1.9.1 10
write_feed "$C/rel/feed.json" v1.9.1 "file://$C/rel" "$ZIP"
install_case "release without a .sig" "$C" fail "isn't signed"

C="$W/older"; release "$C" v1.8 1.8 8
write_feed "$C/rel/feed.json" v1.8 "file://$C/rel" "$ZIP" "$ZIP.sig"
install_case "older release" "$C" same "Up to date"

echo "Signatures from the command line (as package.sh checks them):"
C="$W/file"
"$M" --verify-update "$C/rel/Marble-1.9.1.zip" "$C/rel/Marble-1.9.1.zip.sig" --public-key "$PUB" >/dev/null && ok "--verify-update accepts the right signature" || bad "--verify-update rejected a good signature"
"$M" --verify-update "$W/tampered/rel/Marble-1.9.1.zip" "$W/tampered/rel/Marble-1.9.1.zip.sig" --public-key "$PUB" >/dev/null 2>&1 && bad "--verify-update accepted a changed zip" || ok "--verify-update rejects a changed zip"

echo "Relaunching (with a stand-in app, so the running Marble is never touched):"
R="$ROOT/relaunch"; mkdir -p "$R"
cat > "$R/stand-in.swift" <<SWIFT
import Foundation
try? "opened \(ProcessInfo.processInfo.processIdentifier)\n".write(toFile: "$R/" + (Bundle.main.bundleIdentifier ?? "x") + ".marker", atomically: true, encoding: .utf8)
SWIFT
swiftc -O -o "$R/stand-in" "$R/stand-in.swift" 2>/dev/null || { bad "couldn't compile the stand-in app"; }
make_stand_in() {
    local app="$R/$1.app" bid=$2
    mkdir -p "$app/Contents/MacOS"
    cp "$R/stand-in" "$app/Contents/MacOS/StandIn"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bid</string>
<key>CFBundleExecutable</key><string>StandIn</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>$1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
    codesign --force --sign - "$app" 2>/dev/null
}
make_stand_in StandIn local.marble.updatetest
"$M" --update-relaunch-test "$R/StandIn.app" > /dev/null 2>&1
for _ in $(seq 50); do [ -f "$R/local.marble.updatetest.marker" ] && break; sleep 0.1; done
[ -f "$R/local.marble.updatetest.marker" ] && ok "opens the new copy as a new instance" || bad "the stand-in app didn't open"
make_stand_in LooksLikeMarble local.marble.livewallpaper
"$M" --update-relaunch-test "$R/LooksLikeMarble.app" > /dev/null 2>&1 && bad "opened an app with Marble's bundle id" || ok "refuses to open Marble from a test"
sleep 1
[ -f "$R/local.marble.livewallpaper.marker" ] && bad "an app with Marble's bundle id was started" || true

echo "$PASS passed, $FAIL failed."
[ $FAIL -eq 0 ]
