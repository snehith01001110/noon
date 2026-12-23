#!/bin/bash
# PV1–PV3 in the window's own file tab (DocumentView over a made-up store), off screen:
# which viewer each file gets, the header's switch, a search result, links between tabs, a
# PDF written again, and places and unsaved text kept across tabs. The viewers
# themselves: test_file_previews.sh. Linked to a private Debug build's objects.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ATLAS_PRIVATE_BUILD:?Set ATLAS_PRIVATE_BUILD to an isolated Debug derived-data directory}"
products="$ATLAS_PRIVATE_BUILD/Build/Products/Debug"
objects="$ATLAS_PRIVATE_BUILD/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-preview-tabs.XXXXXX")
trap 'rm -rf "$task_directory"; rm -f "${HOME}/Library/Preferences/preview-tabs.plist"' EXIT
app_objects=()
for object in "$objects"/*.o; do
    [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
    -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
    -Xlinker -rpath -Xlinker "$products" scripts/test_preview_tabs.swift \
    "${app_objects[@]}" "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" -o "$task_directory/preview-tabs"
ATLAS_TEST_DATA_DIR="$task_directory/data" "$task_directory/preview-tabs"
