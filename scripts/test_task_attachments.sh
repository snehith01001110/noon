#!/bin/bash
# AT3: files attached to a new task, in the app's own store, against a private runtime, a
# disposable repository and a stand-in agent: attached, refused, converted, sent,
# interrupted and sent again. No window is put on screen and no installed agent runs.
# Links the objects of a private Debug build, as render_screens.sh does: $ATLAS_PRIVATE_BUILD,
# else build/PrivateDebug (built here when missing or old).
set -euo pipefail
cd "$(dirname "$0")/.."
build="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}"
products="$build/Build/Products/Debug"
objects="$build/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
if [ ! -f "$objects/ContentView.o" ] || [ -n "$(find Atlas Core/Sources Terminal/Sources -name '*.swift' -newer "$objects/ContentView.o" -print -quit)" ]; then
    xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$build" build > "${TMPDIR:-/tmp}/task-attachments-build.log" 2>&1 \
        || { tail -30 "${TMPDIR:-/tmp}/task-attachments-build.log" >&2; exit 1; }
fi
[ -x Runtime/target/debug/atlas-runtime ] || cargo build --locked --manifest-path Runtime/Cargo.toml
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-task-attachments.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
app_objects=()
for object in "$objects"/*.o; do
    [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
    -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
    -Xlinker -rpath -Xlinker "$products" scripts/test_task_attachments.swift \
    "${app_objects[@]}" "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" \
    -o "$task_directory/task-attachments" 2> "$task_directory/build.log" || { cat "$task_directory/build.log" >&2; exit 1; }
status=0
# The agents' own folders are private, so no history of the user's is read.
CLAUDE_CONFIG_DIR="$task_directory/claude" CODEX_HOME="$task_directory/codex" ATLAS_TEST_DATA_DIR="$task_directory/data" \
    "$task_directory/task-attachments" "$task_directory" "$PWD" || status=$?
rm -f "${HOME}/Library/Preferences/task-attachments.plist"
exit "$status"
