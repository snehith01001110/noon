#!/bin/bash
# A release candidate, start to end without notarization: build, inspect,
# package, the upgrade probe and the embedded checks. Only on the user's word
# that a candidate is wanted. Then verify-run.sh (the full regression) and, on
# the user's "go", notarize.sh.
source "$(dirname "$0")/common.sh"
ARGS=(--rc "$RC" --source "$SOURCE" --out "$OUT" --app "$APP")
"$SCRIPTS/build.sh" "${ARGS[@]}" || exit 1
# Every report is written even when an earlier one failed; the exit status is 1 then.
failed=()
for step in inspect package upgrade embedded-checks; do
  "$SCRIPTS/$step.sh" "${ARGS[@]}" > /dev/null || failed+=("$step")
done
cat "$OUT/inspect.txt" "$OUT/package.txt" "$OUT/upgrade-probe.log" "$OUT/embedded.txt"
[ ${#failed[@]} -eq 0 ] || { echo "candidate: FAILED: ${failed[*]}" >&2; exit 1; }
