#!/bin/bash
# PL8: Changes' whole-change scroll off screen (its window at −20000, −20000, never
# ordered front), drawn from made-up patches with the real ChangesScrollView,
# ChangesPatchModel and PatchFile. Measures the time to paint the screens fixture's
# nine-file change, each step of scrolling through it, and the time to open a
# 300-file, 20,000-line change. A frame is the main thread's work (update, layout,
# display, commit). Writes build/PL8/changes-measure.json; exits 1 past the ticket's
# bars (paint 150 ms, scroll frames' p95 16.7 ms, open 500 ms).
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-measure-changes.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -O -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -O -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/AtlasTheme.swift Atlas/Models/ChangesPatchModel.swift \
    Atlas/Views/ChangesScrollView.swift scripts/measure_changes.swift -o "$task_directory/measure-changes"
mkdir -p build/PL8
"$task_directory/measure-changes" scripts/fixtures/screens/runtime.json build/PL8/changes-measure.json
