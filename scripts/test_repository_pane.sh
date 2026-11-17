#!/bin/bash
# GP4: the project's Repository tab (header, Fetch/Pull/Push, the operation strip,
# branches, history, remotes) and its model, off screen, with fakes for the runtime:
# states and button enablement, the confirmation's command, layout at 340/500/900 pt
# and in a short pane with a long failure and 200 files, status polls only while the
# tab shows (30 s for the navigator's ⇡⇣), operation polls every 500 ms while running,
# late replies dropped, and the quit check.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-repository-pane.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Models/WorkspaceCommitModel.swift \
    Atlas/Views/AtlasTheme.swift Atlas/Views/CommitControls.swift Atlas/Views/RepositoryInspector.swift \
    scripts/test_repository_pane.swift -o "$task_directory/repository-pane-fixture"
"$task_directory/repository-pane-fixture"
