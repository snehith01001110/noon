#!/bin/bash
# GH1/GH2: the Repository panel's history pages, a commit tab's model and page, and the
# document area's diff and commit tabs, off screen with fakes for the runtime
# (scripts/test_repository_history.swift says what each check covers).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-repository-history.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/AtlasTheme.swift Atlas/Models/ChangesPatchModel.swift \
    Atlas/Views/ChangesScrollView.swift Atlas/Models/RepositoryHistoryModel.swift Atlas/Views/RepositoryHistoryViews.swift \
    Atlas/Views/CommitDocumentView.swift scripts/test_repository_history.swift -o "$task_directory/repository-history-fixture"
"$task_directory/repository-history-fixture"
