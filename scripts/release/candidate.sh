#!/bin/bash
# A release candidate, start to end without notarization: build, inspect,
# package, the upgrade probe and the embedded checks. Only on the user's word
# that a candidate is wanted. Then verify-run.sh (the full regression) and, on
# the user's "go", notarize.sh.
source "$(dirname "$0")/common.sh"
ARGS=(--rc "$RC" --source "$SOURCE" --out "$OUT" --app "$APP")
"$SCRIPTS/build.sh" "${ARGS[@]}" || exit 1
"$SCRIPTS/inspect.sh" "${ARGS[@]}" > /dev/null
"$SCRIPTS/package.sh" "${ARGS[@]}" > /dev/null
"$SCRIPTS/upgrade.sh" "${ARGS[@]}" > /dev/null
"$SCRIPTS/embedded-checks.sh" "${ARGS[@]}" > /dev/null
cat "$OUT/inspect.txt" "$OUT/package.txt" "$OUT/upgrade-probe.log" "$OUT/embedded.txt"
