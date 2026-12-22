#!/bin/bash
# Workspace Cleanup's model against a real runtime: scripts/test_workspace_cleanup_model.swift.
# Needs ATLAS_RUNTIME (verify.sh's app tier passes the debug runtime).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-cleanup-model.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceCleanupModel.swift scripts/test_workspace_cleanup_model.swift \
    -o "$task_directory/workspace-cleanup-model"
# Automatic freeing would look at the same workspaces from a minute in.
ATLAS_TEST_AUTO_FREE_START_MS=3600000 "$task_directory/workspace-cleanup-model"
