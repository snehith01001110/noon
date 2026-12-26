#!/bin/bash
# PL0: the window's screens, drawn off screen from made-up data.
# Usage: scripts/render_screens.sh [--out DIR] [--only a,b] [--check] [--accessibility] [--theme FILE]
# Writes DIR/<screen>-<width>x<height>.png and DIR/report.json (default build/PL0/screens).
# Links the objects of a private Debug build: $ATLAS_PRIVATE_BUILD, else build/PrivateDebug
# (built here when missing, never Play's or build/Current). No app is launched, nothing is
# put on screen or captured from the display; the store talks to a stand-in runtime
# (scripts/render_screens_runtime.py) answering from scripts/fixtures/screens/.
# --check exits 1 when a screen fails to draw, is blank or takes over 10 s.
# --accessibility draws as under Increase Contrast and Reduce Transparency (PL18).
# --theme draws in a Zed theme file's colours (scripts/fixtures/themes/blueprint.json shows
# what doesn't follow the theme).
# --layout-fixture FILE FOCUS ENGINE draws an opened system from a committed architecture
# fixture. ENGINE is native or elk; use ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK for elk.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/PL0/screens
args=()
while [ $# -gt 0 ]; do
    case "$1" in
        --out) out="$2"; shift 2 ;;
        --only|--theme) args+=("$1" "$2"); shift 2 ;;
        --layout-fixture) args+=("$1" "$2" "$3" "$4"); shift 4 ;;
        --check|--accessibility) args+=("$1"); shift ;;
        *) echo "usage: scripts/render_screens.sh [--out DIR] [--only a,b] [--check] [--accessibility] [--theme FILE]" >&2; exit 2 ;;
    esac
done
build="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}"
products="$build/Build/Products/Debug"
objects="$build/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
if [ ! -f "$objects/ContentView.o" ] || [ -n "$(find Atlas Core/Sources Terminal/Sources -name '*.swift' -newer "$objects/ContentView.o" -print -quit)" ]; then
    xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$build" build > "${TMPDIR:-/tmp}/render-screens-build.log" 2>&1 \
        || { tail -30 "${TMPDIR:-/tmp}/render-screens-build.log" >&2; exit 1; }
fi
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-screens.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
app_objects=()
for object in "$objects"/*.o; do
    # The app's entry point (@main) is the renderer's own.
    [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
    -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
    -Xlinker -rpath -Xlinker "$products" scripts/render_screens.swift \
    "${app_objects[@]}" "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" \
    -o "$task_directory/render-screens" 2> "$task_directory/build.log" || { cat "$task_directory/build.log" >&2; exit 1; }
mkdir -p "$out"
# The program's own preferences domain (the store keeps settings there) is emptied by
# the program as it exits; its empty file goes too, so nothing stays in the user's
# ~/Library/Preferences.
status=0
ATLAS_TEST_DATA_DIR="$task_directory/data" "$task_directory/render-screens" \
    --fixture "${PWD}/scripts/fixtures/screens" --out "$out" --data "$task_directory/data" ${args[@]+"${args[@]}"} || status=$?
rm -f "${HOME}/Library/Preferences/render-screens.plist"
exit "$status"
