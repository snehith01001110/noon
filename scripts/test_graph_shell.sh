#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-g09-build.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift \
    Atlas/Models/InspectionQueue.swift Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift \
    scripts/test_graph_shell.swift scripts/test_refresh_publications.swift -o "$task_directory/graph-shell-fixture"
"$task_directory/graph-shell-fixture"
