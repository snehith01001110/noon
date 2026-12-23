#!/bin/bash
# FV2: the Files tab's viewer (gutter, wrapping, line tints, images, ⌘F) and its
# data (late replies, when Files reads run), off screen. FV3: Changes' File mode
# (reads and tints), a project's Files (root: {project}) and showFile links.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-file-viewer.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Views/AtlasTheme.swift Atlas/Views/FileViewer.swift Atlas/Views/FileTextView.swift Atlas/Views/FilePreview.swift Atlas/Views/EditorDecorations.swift Atlas/Views/CodeEditorView.swift Atlas/Views/EditorMinimap.swift Atlas/Views/EditorStickyScroll.swift Atlas/Views/EditorHeader.swift Atlas/Views/FileMark.swift \
    scripts/test_file_viewer.swift scripts/test_file_viewer_editor.swift -o "$task_directory/file-viewer-fixture"
"$task_directory/file-viewer-fixture"
