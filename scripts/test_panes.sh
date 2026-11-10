#!/bin/bash
# SP3: the pane container off screen. A divider drag of 100 steps re-runs neither the
# window's body (a stand-in counting body.ContentView) nor the panes, the map holds its
# size until the drag rests and then re-sizes once, the width saves once on release
# (or when its pane is hidden mid-drag), a live window resize holds the map the same
# way, and Focus Map / Details / Restore take one window pass each.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-panes.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/AtlasTheme.swift Atlas/Views/WorkspacePanesView.swift \
    scripts/test_panes.swift -o "$task_directory/panes-fixture"
"$task_directory/panes-fixture"
