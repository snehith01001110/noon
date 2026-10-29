#!/bin/bash
# GP2: Changes' commit controls (Stage All, message, Commit, Skip hooks, the result
# banner) and their model, off screen, with a fake writer for the runtime: which
# controls show for which task states, Commit's enablement, 2,000-path batches,
# banners, review refreshes, one write at a time, layout at 340/500/900 pt, a
# short pane (≈520 pt) with a long banner, typing cost, and the quit check.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-commit-controls.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceCommitModel.swift \
    Atlas/Views/CommitControls.swift Atlas/Views/AtlasTheme.swift \
    scripts/test_commit_controls.swift -o "$task_directory/commit-controls-fixture"
"$task_directory/commit-controls-fixture"
