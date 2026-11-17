#!/bin/bash
# WB3: the map inspector's "Files (N)" and Go to File (⌘P), off screen (no window is
# shown): paging with the first page's publication, rows opening tabs, the error
# sentence, layout at 340 pt; Go to File's debounce, one search in flight, stale
# replies dropped, keys, scope and recents; neither polling, and both leaving the
# inspection queue's last places to Changes and forced refreshes.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-entity-files.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift \
    Atlas/Views/AtlasTheme.swift Atlas/Views/AtlasRow.swift Atlas/Views/FileTreeView.swift Atlas/Views/FileLookupViews.swift \
    scripts/test_entity_files.swift -o "$task_directory/entity-files-fixture"
"$task_directory/entity-files-fixture"
