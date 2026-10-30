#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-g08-build.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift Atlas/Models/FilesModel.swift \
    scripts/test_layout_workspace.swift -o "$task_directory/layout-workspace-fixture"
"$task_directory/layout-workspace-fixture"
