#!/bin/bash
# WB1: the document area off screen (no window is shown). The tab bar at the minimum
# window's center width with 20 tabs, closing and activating, showFile, which file the
# coordinator reads (the active document every 3 s, nothing for inactive tabs), at
# most 8 kept contents, the hidden map drawing nothing on store changes while keeping
# its identity, and saving through the coalescing writer off the main thread.
# WB2: the Explorer's sections, status letters, Reveal in Explorer and ⌘3, its reads
# (only while shown, at most six sections), its layout at 200/256/400 pt in a 720 pt
# window, and the Repository shown with nothing selected.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-workbench.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Views/AtlasTheme.swift Atlas/Views/AtlasRow.swift \
    Atlas/Views/DocumentArea.swift Atlas/Views/FileTreeView.swift Atlas/Views/ExplorerView.swift \
    scripts/test_workbench.swift -o "$task_directory/workbench-fixture"
ATLAS_WORKBENCH_FIXTURE_DIR="$task_directory" "$task_directory/workbench-fixture"
