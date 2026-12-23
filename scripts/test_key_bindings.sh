#!/bin/bash
# KB0: the window's shortcuts off screen (no window is shown): real key events through
# the key router, with a file's text, its find bar, a text field, a terminal's stand-in
# or nothing holding the keyboard. Which key means what, ⌘K sequences and their note,
# input methods, sheets and other windows, and other keyboard layouts. test_key_cursors.swift:
# several cursors (KB5), against what the text view does with each alone. test_key_folds.swift:
# folding (KB6), its layout against a fresh view's after random edits.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-key-bindings.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Models/KeyRouter.swift \
    Atlas/Views/AtlasTheme.swift Atlas/Views/FileViewer.swift Atlas/Views/FileTextView.swift Atlas/Views/FileTextCommands.swift Atlas/Views/FileTextCursors.swift Atlas/Views/FileTextFolds.swift Atlas/Views/FindBar.swift Atlas/Views/SearchSwitch.swift Atlas/Models/FileFind.swift \
    scripts/test_key_bindings.swift scripts/test_key_cursors.swift scripts/test_key_folds.swift -o "$task_directory/key-bindings-fixture"
"$task_directory/key-bindings-fixture"
