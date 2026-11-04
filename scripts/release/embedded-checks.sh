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
ATLAS_RUNTIME="$E/MacOS/atlas-runtime" python3 scripts/test_workspace_cleanup_commit.py > "$OUT/embedded-cleanup-commit.log" 2>&1
echo "test_workspace_cleanup_commit (embedded runtime) exit $?" >> "$OUT/embedded.txt"
for old in ${ATLAS_PRE_CONTEXT_RUNTIMES:-r4-907484b a21-current pre-sm12}; do
  ATLAS_RUNTIME="$E/MacOS/atlas-runtime" ATLAS_PRE_CONTEXT_RUNTIME="$OUT/old-runtimes/$old" python3 scripts/test_task_context.py > "$OUT/embedded-task-context-$old.log" 2>&1
  echo "test_task_context upgrade from $old (embedded runtime) exit $?" >> "$OUT/embedded.txt"
done
ATLAS_LAYOUT_HELPER="$E/MacOS/atlas-layout" ATLAS_LAYOUT_ELK="$E/Resources/elk/elk.bundled.js" swift test --package-path Core --filter LayoutHelperClientTests > "$OUT/embedded-layout-helper.log" 2>&1
echo "LayoutHelperClientTests (embedded helper) exit $?" >> "$OUT/embedded.txt"
cat "$OUT/embedded.txt"
