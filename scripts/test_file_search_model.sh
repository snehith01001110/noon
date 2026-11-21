#!/bin/bash
# Find in Files' model against a real runtime: scripts/test_file_search_model.swift.
# Needs ATLAS_RUNTIME (verify.sh's app tier passes the debug runtime).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-file-search-model.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/FileSearchModel.swift scripts/test_file_search_model.swift \
    -o "$task_directory/file-search-model"
"$task_directory/file-search-model"
