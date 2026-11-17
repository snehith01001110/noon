#!/bin/bash
# SP7: one clock for the animations (PulseClock). The curves are the old keyframes; the
# pulse views keep no animator or timeline of their own and the window has one display
# link for 3N pulses; the clock pauses with nothing pulsing, while occluded and with
# Reduce Motion; a view made mid-cycle draws the shared phase; frames don't redraw
# relative times. Prints a CPU report (old animators against the clock, N = 20, off
# screen; not a bar). PULSE_SECONDS sets each measurement's length (default 5).
set -euo pipefail
cd "$(dirname "$0")/.."
pulse_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-pulse-clock.XXXXXX")
trap 'rm -rf "$pulse_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$pulse_directory/AtlasCore.swiftmodule" \
    -o "$pulse_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$pulse_directory" -L "$pulse_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$pulse_directory" Atlas/Views/AtlasTheme.swift Atlas/Views/AtlasRow.swift Atlas/Models/TaskRowModel.swift \
    Atlas/Views/TaskRowViews.swift Atlas/Views/PulseClock.swift scripts/test_pulse_clock.swift \
    -o "$pulse_directory/pulse-clock-fixture"
"$pulse_directory/pulse-clock-fixture" "$PWD"
