#!/bin/bash
# TH1: an open file with unsaved text when the user picks another theme, off screen.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-theme-change.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Views/AtlasTheme.swift Atlas/Views/FileViewer.swift Atlas/Views/FileTextView.swift \
    Atlas/Views/FileTextCommands.swift Atlas/Views/FileTextCursors.swift Atlas/Views/FileTextFolds.swift Atlas/Views/FindBar.swift Atlas/Views/SearchSwitch.swift Atlas/Models/FileFind.swift \
    scripts/test_theme_change.swift -o "$task_directory/theme-change-fixture"
"$task_directory/theme-change-fixture"
