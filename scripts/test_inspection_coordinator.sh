#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-g07-build.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift \
    scripts/test_inspection_coordinator.swift scripts/test_inspection_activity.swift scripts/test_inspection_queue_lanes.swift scripts/test_inspection_blocked_git.swift -o "$task_directory/inspection-coordinator-fixture"
"$task_directory/inspection-coordinator-fixture"
