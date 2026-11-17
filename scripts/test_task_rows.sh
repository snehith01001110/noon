#!/bin/bash
# SP4a: the Tasks list off screen. A snapshot changing one task's state redraws that
# row only (body.AgentTaskRow +1) and not the list (body.TaskList +0); a Changes
# result, an activity read or a selection redraws the rows involved only; rows report
# whether they are on screen (decision 5's 15 s Changes interval off screen); a
# removed task's row model is dropped. A negative control shows the counts are live.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-task-rows.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/AtlasTheme.swift Atlas/Views/AtlasRow.swift Atlas/Models/TaskRowModel.swift \
    Atlas/Views/TaskRowViews.swift Atlas/Views/PulseClock.swift scripts/test_task_rows.swift -o "$task_directory/task-rows-fixture"
"$task_directory/task-rows-fixture"
