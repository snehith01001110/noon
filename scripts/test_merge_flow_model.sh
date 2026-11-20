#!/bin/bash
# PL10: Commit and Merge's runs survive Noon stopping: scripts/test_merge_flow_model.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-merge-flow.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/MergeFlowModel.swift scripts/test_merge_flow_model.swift \
    -o "$task_directory/merge-flow-model"
"$task_directory/merge-flow-model"
