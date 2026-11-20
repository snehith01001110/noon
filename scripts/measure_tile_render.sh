#!/bin/bash
# LM11: the whole map's tile render probe, optimized as a Release build is.
# Usage: scripts/measure_tile_render.sh [budget ms] [--strict]: exit 1 when a
# case draws nothing or a p95 is over 3× the budget (--strict: the budget).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-lm11-build.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -O -swift-version 6
swiftc -O -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/WholeMapTileDrawing.swift Atlas/Views/WholeMapDrawing.swift \
    scripts/measure_tile_render.swift -o "$task_directory/measure-tile-render"
"$task_directory/measure-tile-render" Core/Tests/AtlasCoreTests/Fixtures/Architecture "$@"
