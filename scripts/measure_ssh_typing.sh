#!/bin/bash
# ST1 (#199): typing in a task's terminal on a computer reached over SSH, measured
# through the app's own client and terminals against the bars of the SSH typing
# sprint (#163), in a private Linux container behind a shaped link. Builds the
# Swift side -O, as a Release app is, then runs scripts/measure_ssh_typing.py,
# which takes the arguments (--help lists them). Exits 1 when a bar is missed, 2
# when it couldn't run. No application launch, real host, account, key or agent.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
for argument in "$@"; do
  if [[ "$argument" == --help || "$argument" == -h ]]; then exec python3 scripts/measure_ssh_typing.py --help; fi
done
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-st1-typing.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -O -swift-version 6 -enable-testing
# SwiftTerm as the package builds it for macOS (Swift 5 mode, optimized, no run-time
# exclusivity checks; no Metal shaders).
harness_module "$task_directory" SwiftTerm -O -enforce-exclusivity=unchecked -swift-version 5
# Compiled into AtlasTerminal itself, to wrap its internal transport.
swiftc -O -swift-version 6 -parse-as-library -module-name AtlasTerminal -I "$task_directory" -L "$task_directory" \
    -lAtlasCore -lSwiftTerm -Xlinker -rpath -Xlinker "$task_directory" \
    Terminal/Sources/AtlasTerminal/*.swift scripts/measure_ssh_typing.swift -o "$task_directory/measure-ssh-typing"
python3 scripts/measure_ssh_typing.py --binary "$task_directory/measure-ssh-typing" "$@"
