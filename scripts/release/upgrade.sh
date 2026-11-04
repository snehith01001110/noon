#!/bin/bash
# Data written by each older runtime in <out>/old-runtimes/ (newest first by
# name is not needed: each is probed on its own), opened by the extracted
# app's runtime, into <out>/upgrade-probe.log. Add the previous release's
# runtime there before a candidate.
source "$(dirname "$0")/common.sh"
need_app
E=$OUT/extract/Noon.app/Contents
OLD=()
for dir in "$OUT"/old-runtimes/*; do [ -e "$dir" ] && OLD+=("$dir"); done
[ ${#OLD[@]} -gt 0 ] || { echo "no old runtimes in $OUT/old-runtimes" >&2; exit 1; }
echo "command: upgrade_probe.py $E/MacOS/atlas-runtime ${OLD[*]#$OUT/}" > "$OUT/upgrade-probe.log"
python3 "$SCRIPTS/upgrade_probe.py" "$E/MacOS/atlas-runtime" "${OLD[@]}" >> "$OUT/upgrade-probe.log" 2>&1
code=$?
echo "upgrade probe exit $code" >> "$OUT/upgrade-probe.log"
cat "$OUT/upgrade-probe.log"
exit $code
