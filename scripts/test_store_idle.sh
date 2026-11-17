#!/bin/bash
# SP4b: the store stops forwarding. Structurally: the store forwards no sub-model's
# change; the window (ContentView) observes only the store, the workspace and the
# workbench, as the fixture's stand-in window does; every view reading a sub-model
# through the store observes it (check_store_observers.py, with a control). Counted,
# off screen: 60 idle ticks → body.ContentView ≤ 2 and no store publish; a changed
# snapshot → exactly one store publish; controls (a forward put back, the window
# observing the inspections) break the bar.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-store-idle.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT

python3 - <<'EOF'
import pathlib, re, sys
def observed(path, name):
    source = pathlib.Path(path).read_text()
    start = re.search(r"^(?:private )?struct " + name + r"\b", source, re.M).start()
    first = source.index("\n", start) + 1
    following = re.search(r"^(?![}/\s])\S", source[first:], re.M)
    body = source[start:first + following.start()] if following else source[start:]
    return sorted(set(re.findall(r"@(?:EnvironmentObject|ObservedObject|StateObject)\s+(?:private\s+)?var\s+\w+\s*:\s*(\w+)", body)))
window = observed("Atlas/Views/ContentView.swift", "ContentView")
stand_in = [("AtlasStore" if t == "StoreStandIn" else t) for t in observed("scripts/test_store_idle.swift", "ContentStandIn")]
if window != ["AtlasStore", "WorkbenchModel", "WorkspaceModel"] or sorted(stand_in) != window:
    sys.exit(f"the window observes {window}; the stand-in {sorted(stand_in)} (want the store, workspace, workbench in both)")
forwards = [f"{p}:{n}" for p in pathlib.Path("Atlas").rglob("*.swift") for n, line in enumerate(p.read_text().splitlines(), 1)
            if re.search(r"objectWillChange\.sink.*objectWillChange\.send\(\)", line)]
if forwards:
    sys.exit("a sub-model's change is forwarded through a model: " + ", ".join(forwards))
print(f"structure: the window and its stand-in observe {window}; no objectWillChange forwards in Atlas/")
EOF

python3 scripts/check_store_observers.py
# Control: a view that stops observing a sub-model it reads is caught.
mkdir -p "$task_directory/control/Atlas"
cp -R Atlas/Views "$task_directory/control/Atlas/Views"
python3 - "$task_directory/control/Atlas/Views/SessionInspector.swift" <<'EOF'
import sys
path = sys.argv[1]
source = open(path).read()
line = "    @EnvironmentObject private var observedRecovery: WorkspaceRecoveryModel\n"
assert line in source, "control: SessionInspector's recovery observation not found"
open(path, "w").write(source.replace(line, "", 1))
EOF
if python3 scripts/check_store_observers.py "$task_directory/control" 2> "$task_directory/control.err"; then
  echo "control: removing SessionInspector's WorkspaceRecoveryModel observation was not caught" >&2; exit 1
fi
echo "control (SessionInspector stops observing the recovery model): $(head -1 "$task_directory/control.err")"

swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -swift-version 6 -parse-as-library -D DEBUG -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Models/StoreTick.swift Atlas/Models/WorkspaceModel.swift \
    Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift Atlas/Models/FilesModel.swift Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift \
    Atlas/Models/InspectionCoordinator*.swift Atlas/Models/InspectionQueue.swift Atlas/Models/FileLookupModels.swift \
    Atlas/Models/RepositoryModel.swift scripts/test_store_idle.swift -o "$task_directory/store-idle-fixture"
"$task_directory/store-idle-fixture"
