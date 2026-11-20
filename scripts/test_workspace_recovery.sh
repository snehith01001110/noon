#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-${PWD}/build/test-fixtures}/atlas-recovery-model.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceRecoveryModel.swift \
    scripts/test_workspace_recovery.swift -o "$task_directory/workspace-recovery-fixture"
"$task_directory/workspace-recovery-fixture"
