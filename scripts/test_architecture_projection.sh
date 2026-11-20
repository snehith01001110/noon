#!/bin/bash
# SM07: projected scenes are byte-identical across processes (independent Swift hash seeds).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sm07-projection.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" scripts/test_architecture_projection.swift -o "$task_directory/projection"
fixtures=Core/Tests/AtlasCoreTests/Fixtures/Architecture
env -u SWIFT_DETERMINISTIC_HASHING "$task_directory/projection" "$fixtures" "$task_directory/first"
env -u SWIFT_DETERMINISTIC_HASHING "$task_directory/projection" "$fixtures" "$task_directory/second"
diff -r "$task_directory/first" "$task_directory/second"
count=$(ls "$task_directory/first" | wc -l | tr -d ' ')
test "$count" -gt 100
echo "Projected scenes identical across processes ($count files)"
