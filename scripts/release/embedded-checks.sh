#!/bin/bash
# The extracted app's own runtime and layout helper against the source's suites
# (fixture data only), into <out>/embedded.txt. Old runtimes for the task-context
# upgrade check: <out>/old-runtimes/<name> for each name in
# ATLAS_PRE_CONTEXT_RUNTIMES (runtimes from before task context).
source "$(dirname "$0")/common.sh"
need_app
E=$OUT/extract/Noon.app/Contents
cd "$SOURCE" || exit 1
export ATLAS_TEST_TMPDIR=$OUT/fixtures
mkdir -p "$ATLAS_TEST_TMPDIR"
: > "$OUT/embedded.txt"
failed=0
ATLAS_RUNTIME="$E/MacOS/atlas-runtime" python3 scripts/test_workspace_cleanup_commit.py > "$OUT/embedded-cleanup-commit.log" 2>&1
code=$?; echo "test_workspace_cleanup_commit (embedded runtime) exit $code" >> "$OUT/embedded.txt"
[ "$code" -eq 0 ] || failed=1
for old in ${ATLAS_PRE_CONTEXT_RUNTIMES:-r4-907484b a21-current pre-sm12}; do
  ATLAS_RUNTIME="$E/MacOS/atlas-runtime" ATLAS_PRE_CONTEXT_RUNTIME="$OUT/old-runtimes/$old" python3 scripts/test_task_context.py > "$OUT/embedded-task-context-$old.log" 2>&1
  code=$?; echo "test_task_context upgrade from $old (embedded runtime) exit $code" >> "$OUT/embedded.txt"
  [ "$code" -eq 0 ] || failed=1
done
ATLAS_LAYOUT_HELPER="$E/MacOS/atlas-layout" ATLAS_LAYOUT_ELK="$E/Resources/elk/elk.bundled.js" swift test --package-path Core --filter LayoutHelperClientTests > "$OUT/embedded-layout-helper.log" 2>&1
code=$?; echo "LayoutHelperClientTests (embedded helper) exit $code" >> "$OUT/embedded.txt"
[ "$code" -eq 0 ] || failed=1
python3 scripts/check_remote_resources.py "$E/Resources/remote" --installer "$SOURCE/scripts/remote/install.sh" > "$OUT/embedded-remote-resources.json" 2>&1
code=$?; echo "Linux resource inventory (extracted app) exit $code" >> "$OUT/embedded.txt"
[ "$code" -eq 0 ] || failed=1
if command -v container >/dev/null || command -v docker >/dev/null || command -v podman >/dev/null; then
  ATLAS_REMOTE_DIR="$E/Resources/remote" python3 scripts/test_remote_host.py --container-smoke > "$OUT/embedded-remote-host.log" 2>&1
  code=$?; echo "OpenSSH/Linux helper (extracted app) exit $code" >> "$OUT/embedded.txt"
  [ "$code" -eq 0 ] || failed=1
else
  echo "OpenSSH/Linux helper not run: no container runtime installed" >> "$OUT/embedded.txt"
fi
cat "$OUT/embedded.txt"
exit "$failed"
