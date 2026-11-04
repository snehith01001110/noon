#!/bin/bash
# The full regression (scripts/verify.sh) on the candidate's source, into
# <out>/verify.log and verify-result.txt.
source "$(dirname "$0")/common.sh"
cd "$SOURCE" || exit 1
git rev-parse HEAD > "$OUT/verify-source.txt"
start=$(date +%s)
env -u GIT_TRACE2_EVENT -u GIT_TRACE2_ENV_VARS -u GIT_TRACE2_PARENT_SID -u ATLAS_SESSION_ID \
  ATLAS_PRE_CONTEXT_RUNTIME="${ATLAS_PRE_CONTEXT_RUNTIME:-$MAIN/build/SM12/atlas-runtime-pre-sm12}" bash scripts/verify.sh > "$OUT/verify.log" 2>&1
code=$?
echo "verify exit $code ($(( $(date +%s) - start )) s) at $(cat "$OUT/verify-source.txt")" | tee "$OUT/verify-result.txt"
exit $code
