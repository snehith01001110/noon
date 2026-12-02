#!/bin/bash
# SM08.2: the app's map controller (navigation, layout, packing, hits, Find, reveal, retain).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sm08-map.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/ArchitectureMapController.swift Atlas/Models/ArchitectureMapAdded.swift Atlas/Models/ArchitectureMapListings.swift Atlas/Models/ArchitectureMapRoutes.swift \
    Atlas/Views/WholeMapTileDrawing.swift Atlas/Views/WholeMapDrawing.swift \
    scripts/test_architecture_map.swift scripts/test_architecture_map_lines.swift scripts/test_architecture_map_log.swift -o "$task_directory/architecture-map-fixture"
"$task_directory/architecture-map-fixture" Core/Tests/AtlasCoreTests/Fixtures/Architecture
