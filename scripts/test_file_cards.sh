#!/bin/bash
# FC1: file cards off screen (no window is shown). 120 cards and an overflow card drawn
# from `ArchitectureFileGrid`; a hover or selection change evaluates only the cards it
# changes, a camera move (a transform of the laid-out layer) and changes elsewhere none,
# and a hidden map builds no card; a file card's selection shows the Map tab and its
# details, double-click/Return/Open open the document tab, Back returns to the map.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-file-cards.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift \
    Atlas/Models/DocumentModel.swift Atlas/Views/AtlasTheme.swift Atlas/Views/AtlasRow.swift Atlas/Views/FileTreeView.swift Atlas/Models/FilesModel.swift \
    Atlas/Views/ArchitectureFileViews.swift scripts/test_file_cards.swift -o "$task_directory/file-cards-fixture"
"$task_directory/file-cards-fixture"
