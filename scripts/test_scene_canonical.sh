#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sm01-canonical.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" scripts/test_scene_canonical.swift -o "$task_directory/scene-canonical"
fixtures=Core/Tests/AtlasCoreTests/Fixtures/SceneLayout
# Separate processes get independent Swift hash seeds; differently permuted inputs must give identical bytes.
env -u SWIFT_DETERMINISTIC_HASHING "$task_directory/scene-canonical" "$fixtures" 11 "$task_directory/first"
env -u SWIFT_DETERMINISTIC_HASHING "$task_directory/scene-canonical" "$fixtures" 4242 "$task_directory/second"
diff -r "$task_directory/first" "$task_directory/second"
count=$(ls "$task_directory/first" | wc -l | tr -d ' ')
test "$count" -eq 8
echo "Scene canonical bytes identical across processes ($count files)"
