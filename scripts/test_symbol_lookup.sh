#!/bin/bash
# KB4: Go to Definition, its preview, Find References and the symbol lists, in the app's own
# store against a real runtime and a disposable repository. No window is put on screen.
# Needs ATLAS_RUNTIME (verify.sh passes the debug runtime). Links the objects of a private
# Debug build, as test_window_commands.sh does.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ATLAS_RUNTIME:?Set ATLAS_RUNTIME to a built atlas-runtime}"
build="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}"
products="$build/Build/Products/Debug"
objects="$build/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
if [ ! -f "$objects/ContentView.o" ] || [ -n "$(find Atlas Core/Sources Terminal/Sources -name '*.swift' -newer "$objects/ContentView.o" -print -quit)" ]; then
    xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$build" build > "${TMPDIR:-/tmp}/symbol-lookup-build.log" 2>&1 \
        || { tail -30 "${TMPDIR:-/tmp}/symbol-lookup-build.log" >&2; exit 1; }
fi
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-symbol-lookup.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
app_objects=()
for object in "$objects"/*.o; do
    [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
    -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
    -Xlinker -rpath -Xlinker "$products" scripts/test_symbol_lookup.swift \
    "${app_objects[@]}" "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" \
    -o "$task_directory/symbol-lookup" 2> "$task_directory/build.log" || { cat "$task_directory/build.log" >&2; exit 1; }
status=0
ATLAS_TEST_DATA_DIR="$task_directory/data" "$task_directory/symbol-lookup" "$task_directory" "$ATLAS_RUNTIME" || status=$?
rm -f "${HOME}/Library/Preferences/symbol-lookup.plist"
exit "$status"
