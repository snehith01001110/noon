#!/bin/bash
# SP0: the runtime client's serial decode, measured against SP2's bar: a small
# reply behind a 6 MB one is delivered within 5 ms. Built -O as a Release app is.
# Usage: scripts/measure_client_decode.sh [--enforce]: prints the numbers; exits 1
# past the bar only with --enforce (or ATLAS_ENFORCE_SPEED_BARS=1), which verify.sh
# passes since SP2.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sp0-decode.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -O -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" \
    -o "$task_directory/libAtlasCore.dylib"
swiftc -O -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" scripts/measure_client_decode.swift -o "$task_directory/measure-client-decode"
# The stand-in runtime: answers `architecture.*` with a ~6 MB whole-map page and,
# once it has written that, `session.output` with ~100 bytes stamped with the
# moment it was written. Alone, the small one is answered at once.
python="$(command -v python3)"
cat > "$task_directory/stand-in-runtime" <<PY
#!${python}
import json, sys, time
files = [[i // 40, f"src/module-{i // 400}/file-{i}.swift", -1, 1, -1] for i in range(120_000)]
folders = [f"src/module-{i // 10}/folder-{i}" for i in range(120_000 // 40 + 1)]
waiting = {}
def write(message):
    sys.stdout.buffer.write(json.dumps(message, separators=(",", ":")).encode() + b"\n")
    sys.stdout.buffer.flush()
for line in sys.stdin.buffer:
    request = json.loads(line)
    method, ident = request["method"], request["id"]
    if method.startswith("architecture."):
        waiting["big"] = ident
        continue
    if method == "session.output" and "big" not in waiting:
        write({"id": ident, "version": 1, "result": {"written_ns": time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)}})
        continue
    if method == "session.output":
        write({"id": waiting.pop("big"), "version": 1, "result": {"status": "complete", "generation": 1, "revision": 1,
                                                                    "folders": folders, "files": files}})
        write({"id": ident, "version": 1, "result": {"written_ns": time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)}})
PY
chmod +x "$task_directory/stand-in-runtime"
"$task_directory/measure-client-decode" "$task_directory/stand-in-runtime" "$@"
