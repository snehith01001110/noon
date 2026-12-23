#!/bin/bash
# KB3: the window's and the files' commands in the app's own store, off screen: the palette,
# Go to Line, Go Back and Forward, Reopen Closed Tab, Close All, Zen Mode, languages, New
# File and Save As. No window is put on screen; files are made-up and in memory.
# Links the objects of a private Debug build, as render_screens.sh does: $ATLAS_PRIVATE_BUILD,
# else build/PrivateDebug (built here when missing or old).
set -euo pipefail
cd "$(dirname "$0")/.."
build="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}"
products="$build/Build/Products/Debug"
objects="$build/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
if [ ! -f "$objects/ContentView.o" ] || [ -n "$(find Atlas Core/Sources Terminal/Sources -name '*.swift' -newer "$objects/ContentView.o" -print -quit)" ]; then
    xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$build" build > "${TMPDIR:-/tmp}/window-commands-build.log" 2>&1 \
        || { tail -30 "${TMPDIR:-/tmp}/window-commands-build.log" >&2; exit 1; }
fi
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-window-commands.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
app_objects=()
for object in "$objects"/*.o; do
    [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
    -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
    -Xlinker -rpath -Xlinker "$products" scripts/test_window_commands.swift scripts/test_window_groups.swift \
    "${app_objects[@]}" "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" \
    -o "$task_directory/window-commands" 2> "$task_directory/build.log" || { cat "$task_directory/build.log" >&2; exit 1; }
status=0
ATLAS_TEST_DATA_DIR="$task_directory/data" "$task_directory/window-commands" "$task_directory" || status=$?
rm -f "${HOME}/Library/Preferences/window-commands.plist"
exit "$status"
