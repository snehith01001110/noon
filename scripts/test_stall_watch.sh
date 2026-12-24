#!/bin/bash
# The freeze detector (PF2) tells of a freeze also when the process's idle worker threads are
# suspended, as in the freeze of December 23 (scripts/test_stall_watch.swift). No window is
# shown; the sampler is a stand-in.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/atlas-stall-watch.XXXXXX")
trap 'rm -rf "$work"' EXIT
harness_module "$work" AtlasCore -swift-version 6
swiftc -swift-version 5 -I "$work" -L "$work" -lAtlasCore -Xlinker -rpath -Xlinker "$work" \
  scripts/test_stall_watch.swift -o "$work/proof"
printf '#!/bin/sh\necho sampled > "$4"\n' >"$work/sampler"
chmod +x "$work/sampler"
for mode in healthy suspended; do
  mkdir "$work/$mode"
  "$work/proof" "$work/$mode" "$work/sampler" "$mode" >"$work/$mode.txt" &
done
wait
cat "$work/healthy.txt" "$work/suspended.txt"
grep -qx 'suspended: workers suspended' "$work/suspended.txt"
for mode in healthy suspended; do
  for told in 'told during the freeze' 'sampled during the freeze' 'told its length afterwards'; do
    grep -qx "$mode: $told: true" "$work/$mode.txt"
  done
done
echo "test_stall_watch: a freeze is told while it lasts, worker threads or not"
