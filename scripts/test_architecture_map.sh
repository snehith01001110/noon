#!/bin/bash
# SM08.2: the app's map controller (navigation, layout, packing, hits, Find, reveal, retain).
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sm08-map.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/ArchitectureMapController.swift Atlas/Models/ArchitectureMapListings.swift Atlas/Models/ArchitectureMapRoutes.swift \
    Atlas/Views/WholeMapTileDrawing.swift Atlas/Views/WholeMapDrawing.swift \
    scripts/test_architecture_map.swift scripts/test_architecture_map_lines.swift scripts/test_architecture_map_log.swift -o "$task_directory/architecture-map-fixture"
"$task_directory/architecture-map-fixture" Core/Tests/AtlasCoreTests/Fixtures/Architecture
