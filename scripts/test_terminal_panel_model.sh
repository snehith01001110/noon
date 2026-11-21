#!/bin/bash
# T1: the terminal panel's model against a real runtime: scripts/test_terminal_panel_model.swift.
# Needs ATLAS_RUNTIME (verify.sh's app tier passes the debug runtime, which runs /bin/sh
# for a terminal when ATLAS_TERMINAL_SHELL says so).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-terminal-panel.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
harness_module "$task_directory" SwiftTerm -swift-version 5
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasTerminal \
    -emit-module-path "$task_directory/AtlasTerminal.swiftmodule" -I "$task_directory" -L "$task_directory" -lAtlasCore -lSwiftTerm \
    -Xlinker -install_name -Xlinker @rpath/libAtlasTerminal.dylib Terminal/Sources/AtlasTerminal/*.swift \
    -o "$task_directory/libAtlasTerminal.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore -lSwiftTerm -lAtlasTerminal \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/TerminalPanelModel.swift scripts/test_terminal_panel_model.swift \
    -o "$task_directory/terminal-panel-model"
"$task_directory/terminal-panel-model"
