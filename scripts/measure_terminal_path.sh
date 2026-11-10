#!/bin/bash
# SP0: the terminal path's main-actor costs (feed, send, wake), measured against
# SP1's bars with a stand-in transport, built -O as a Release app is.
# Usage: scripts/measure_terminal_path.sh [--enforce]: prints the numbers; exits 1
# past a bar only with --enforce (or ATLAS_ENFORCE_SPEED_BARS=1), which SP1 turns
# on in verify.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sp0-terminal.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -O -swift-version 6 -parse-as-library -enable-testing -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
# SwiftTerm as the package builds it for macOS (Swift 5 mode, optimized, no run-time
# exclusivity checks; no Metal shaders).
swiftc -O -enforce-exclusivity=unchecked -swift-version 5 -parse-as-library -emit-library -emit-module -module-name SwiftTerm \
    $(find Terminal/vendor/SwiftTerm/Sources/SwiftTerm -name '*.swift' -not -path '*/iOS/*') \
    -emit-module-path "$task_directory/SwiftTerm.swiftmodule" -o "$task_directory/libSwiftTerm.dylib"
# The harness is compiled into AtlasTerminal itself, to drive its internal transport.
swiftc -O -swift-version 6 -parse-as-library -module-name AtlasTerminal -I "$task_directory" -L "$task_directory" \
    -lAtlasCore -lSwiftTerm -Xlinker -rpath -Xlinker "$task_directory" \
    Terminal/Sources/AtlasTerminal/*.swift scripts/measure_terminal_path.swift -o "$task_directory/measure-terminal-path"
"$task_directory/measure-terminal-path" "$@"
