#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-g04-build.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift Atlas/Models/FilesModel.swift \
    Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Views/AtlasTheme.swift Atlas/Views/DiffTextView.swift \
    scripts/test_session_inspector.swift -o "$task_directory/session-inspector-fixture"
"$task_directory/session-inspector-fixture"

# SP5: the switch. The app's files keep one inspector and one terminal host across tasks
# (no `.id` on SessionInspector's case in ContentView, nor on its ManagedTerminal); then
# ten switches off screen with the real host and SP0's stamps (test_terminal_switch.swift).
python3 - <<'PY'
import re, sys
inspector = open("Atlas/Views/SessionInspector.swift").read()
content = open("Atlas/Views/ContentView.swift").read()
terminal = inspector[inspector.index("ManagedTerminal("):]
terminal = terminal[:terminal.index("\n                    } else { ProgressView(")]
if ".id(" in terminal:
    sys.exit("SessionInspector keys its ManagedTerminal by the task: a switch rebuilds the host")
case = re.search(r"case \.session\(let id\): SessionInspector\(sessionID: id\)[^\n]*", content)
if not case or ".id(" in case.group(0):
    sys.exit("ContentView keys SessionInspector by the task: a switch rebuilds the inspector")
print("structure: one SessionInspector and one terminal host across task switches")
PY
mkdir -p "$task_directory/switch"
# Built -O, as a Release app is (measure_terminal_path.sh's flags).
swiftc -O -swift-version 6 -parse-as-library -enable-testing -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/switch/AtlasCore.swiftmodule" \
    -o "$task_directory/switch/libAtlasCore.dylib"
swiftc -O -enforce-exclusivity=unchecked -swift-version 5 -parse-as-library -emit-library -emit-module -module-name SwiftTerm \
    $(find Terminal/vendor/SwiftTerm/Sources/SwiftTerm -name '*.swift' -not -path '*/iOS/*') \
    -emit-module-path "$task_directory/switch/SwiftTerm.swiftmodule" -o "$task_directory/switch/libSwiftTerm.dylib"
swiftc -O -swift-version 6 -parse-as-library -module-name AtlasTerminal -I "$task_directory/switch" -L "$task_directory/switch" \
    -lAtlasCore -lSwiftTerm -Xlinker -rpath -Xlinker "$task_directory/switch" \
    Terminal/Sources/AtlasTerminal/*.swift scripts/test_terminal_switch.swift -o "$task_directory/switch/terminal-switch"
"$task_directory/switch/terminal-switch"
