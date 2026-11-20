#!/bin/bash
# MZ0: the whole map drawn off screen with the canvas's own drawing code
# (docs/ARCHITECTURE.md, "The map at any zoom"). Built optimized, as measure_tile_render.sh builds.
# Usage: scripts/render_map.sh [--out DIR] [--width W] [--height H] [--agents N] [--check] [--site fx,fy,k] [dump dir...]
# --site: one picture per map for the website (render_map.swift says how).
# With no dump dirs: the committed fixture (Core/Tests/AtlasCoreTests/Fixtures/WholeMap/*)
# and any local dumps in build/MapZoom/dumps/* (scripts/dump_map.py). --out defaults to
# build/MapZoom/renders. --check exits 1 when an enforced gate fails.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/MapZoom/renders
args=() dumps=()
while [ $# -gt 0 ]; do
    case "$1" in
        --out) out="$2"; shift 2 ;;
        --width|--height|--agents|--site) args+=("$1" "$2"); shift 2 ;;
        --check) args+=("$1"); shift ;;
        *) dumps+=("$1"); shift ;;
    esac
done
if [ ${#dumps[@]} -eq 0 ]; then
    for d in Core/Tests/AtlasCoreTests/Fixtures/WholeMap/* build/MapZoom/dumps/*; do
        [ -f "$d/publication.json" ] && dumps+=("$d")
    done
fi
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-map.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -O -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib" 2> "$task_directory/core.log" || { cat "$task_directory/core.log" >&2; exit 1; }
swiftc -O -swift-version 5 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/WholeMapTileDrawing.swift Atlas/Views/WholeMapDrawing.swift \
    scripts/render_map.swift -o "$task_directory/render-map" 2> "$task_directory/app.log" || { cat "$task_directory/app.log" >&2; exit 1; }
"$task_directory/render-map" "${dumps[@]}" --out "$out" ${args[@]+"${args[@]}"}
