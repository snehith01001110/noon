#!/bin/bash
# The full regression (scripts/verify.sh) on the candidate's source, into
# <out>/verify.log and verify-result.txt.
#
# A full run that already passed on the identical source tree, with identical
# tools (scripts/verify_fingerprint.sh), is reused instead of run again: verify.sh
# records such runs, with their logs, in the main checkout's build/verify-passed/<tree>/
# (only runs on a clean checkout with no ATLAS_* override of what is tested). So running
# `scripts/verify.sh` on `main` ahead of a release takes the regression off the
# release's own path. verify-result.txt says which. ATLAS_VERIFY_REUSE=0 always runs.
source "$(dirname "$0")/common.sh"
cd "$SOURCE" || exit 1
git rev-parse HEAD > "$OUT/verify-source.txt"
tree=$(git rev-parse 'HEAD^{tree}')
run="$MAIN/build/verify-passed/$tree"
record="$run/record"
if [ "${ATLAS_VERIFY_REUSE:-1}" != 0 ] && [ -f "$record" ] && [ -z "$(git status --porcelain)" ]; then
  tools=$(bash scripts/verify_fingerprint.sh)
  if [ "$(sed -n '/^-- tools$/,$p' "$record" | tail -n +2)" = "$tools" ]; then
    # The run's own evidence travels with the candidate: its step times and suites' logs.
    rm -rf "$OUT/verify-reused" && cp -R "$run" "$OUT/verify-reused" ||
      { echo "verify-run: couldn't copy $run's evidence into $OUT" >&2; exit 1; }
    { echo "reused: $run (copied to $OUT/verify-reused)"; cat "$record"; echo "-- steps"; cat "$run/times.txt"; } > "$OUT/verify.log"
    echo "verify exit 0 (reused: $(sed -n 's/^passed //p' "$record"), same tree $tree and tools, from $(sed -n 's/^commit //p' "$record")) at $(cat "$OUT/verify-source.txt")" |
      tee "$OUT/verify-result.txt"
    exit 0
  fi
  echo "verify-run: $record has other tools; running the regression." >&2
fi
start=$(date +%s)
env -u GIT_TRACE2_EVENT -u GIT_TRACE2_ENV_VARS -u GIT_TRACE2_PARENT_SID -u ATLAS_SESSION_ID \
  bash scripts/verify.sh > "$OUT/verify.log" 2>&1
code=$?
echo "verify exit $code ($(( $(date +%s) - start )) s) at $(cat "$OUT/verify-source.txt")" | tee "$OUT/verify-result.txt"
exit $code
