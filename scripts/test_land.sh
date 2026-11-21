#!/bin/bash
# OG4: scripts/land.sh on disposable repositories: a bare origin, a main checkout, a
# task worktree and a Play worktree (detached), each refusal with its exit status and
# nothing moved, a dry run, a landing that pushes, deletes the task's remote branch and
# moves Play, a Play with changes left alone (exit 3), a rerun finishing what is left,
# and a failing static check landing nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
land="${PWD}/scripts/land.sh"
root=$(mktemp -d "${TMPDIR:-/tmp}/atlas-land-test.XXXXXX")
trap 'rm -rf "${root}"' EXIT
unset GIT_TRACE2_EVENT GIT_TRACE2_ENV_VARS GIT_TRACE2_PARENT_SID
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

# Runs land.sh in $1 with the rest as its arguments; sets `status` and `output`.
run_land() {
  local dir=$1; shift
  set +e
  output=$(cd "${dir}" && ATLAS_LAND_PLAY="${root}/play" "${land}" "$@" 2>&1)
  status=$?
  set -e
}
expect() { # expect <status> <text in output> <name>
  if [ "${status}" = "$1" ] && grep -qF -- "$2" <<<"${output}"; then
    pass "$3"
  else
    fail "$3 (status ${status}, wanted $1 with \"$2\"): ${output}"
  fi
}
heads() { echo "$(git -C "${root}/main" rev-parse main) $(git -C "${root}/origin.git" rev-parse main)"; }

git init -q --bare -b main "${root}/origin.git"
git init -q -b main "${root}/main"
cd "${root}/main"
mkdir scripts
cat >scripts/verify.sh <<'EOF'
#!/bin/bash
# A stand-in for the static tier: fails while the tree holds STATIC_FAILS.
[ "$1" = static ] || exit 2
if [ -e STATIC_FAILS ]; then echo "check_something: failed"; exit 1; fi
echo "static: ok"
EOF
chmod +x scripts/verify.sh
echo one >file.txt
git add -A && git commit -qm base
git remote add origin "${root}/origin.git"
git push -q origin main
git worktree add -q -b atlas/task "${root}/task" main
git worktree add -q --detach "${root}/play" main
cd "${root}/task"
echo two >>file.txt
git commit -qam "task work"
git push -q origin atlas/task

run_land "${root}/main"
expect 1 "this is main itself" "refused on main"

git -C "${root}/task" checkout -q --detach
run_land "${root}/task"
expect 1 "isn't on a branch" "refused on a detached HEAD"
git -C "${root}/task" checkout -q atlas/task

echo scratch >"${root}/task/untracked.txt"
run_land "${root}/task"
expect 1 "uncommitted changes" "refused with an untracked file"
rm "${root}/task/untracked.txt"

echo local >>"${root}/main/file.txt"
run_land "${root}/task"
expect 1 "has changes (above)" "refused when the main checkout has changes"
git -C "${root}/main" checkout -q -- file.txt

git -C "${root}/main" switch -q -c other
run_land "${root}/task"
expect 1 "is on other, not main" "refused when the main checkout isn't on main"
git -C "${root}/main" switch -q main
git -C "${root}/main" branch -q -D other

# main moves ahead of the task: refused until the task takes it.
echo three >"${root}/main/other.txt"
git -C "${root}/main" add other.txt && git -C "${root}/main" commit -qm "main moved"
run_land "${root}/task"
expect 1 "doesn't contain main (1 commits behind)" "refused when the branch doesn't contain main"
git -C "${root}/task" merge -q --no-edit main

before=$(heads)
echo secret >"${root}/task/noon-sparkle-key.txt"
git -C "${root}/task" add noon-sparkle-key.txt && git -C "${root}/task" commit -qm key
run_land "${root}/task"
expect 1 "noon-sparkle-key.txt is committed" "refused with the Sparkle key committed"
git -C "${root}/task" reset -q --hard HEAD~1

touch "${root}/task/STATIC_FAILS"
git -C "${root}/task" add STATIC_FAILS && git -C "${root}/task" commit -qm "breaks a check"
run_land "${root}/task"
expect 1 "the static checks failed" "refused when the static checks fail"
grep -qF "check_something: failed" <<<"${output}" && pass "the failing check's output is shown" ||
  fail "the failing check's output is shown: ${output}"
git -C "${root}/task" reset -q --hard HEAD~1
[ "$(heads)" = "${before}" ] && pass "no refusal moved main or origin" || fail "a refusal moved main or origin"

run_land "${root}/task" --dry-run
expect 0 "dry run: nothing changed" "a dry run"
[ "$(heads)" = "${before}" ] && pass "the dry run moved nothing" || fail "the dry run moved something"
[ "$(git -C "${root}/play" rev-parse HEAD)" != "$(git -C "${root}/task" rev-parse HEAD)" ] &&
  pass "the dry run left Play alone" || fail "the dry run moved Play"

# Play has a change: the landing pushes, Play is left alone and reported (exit 3).
echo edit >>"${root}/play/file.txt"
run_land "${root}/task"
expect 3 "Play NOT updated" "a Play with changes is reported"
task_head=$(git -C "${root}/task" rev-parse HEAD)
[ "$(heads)" = "${task_head} ${task_head}" ] && pass "main landed and was pushed" ||
  fail "main landed and was pushed ($(heads), task ${task_head})"
git -C "${root}/origin.git" rev-parse --verify --quiet refs/heads/atlas/task >/dev/null &&
  fail "origin's task branch was deleted" || pass "origin's task branch was deleted"
grep -qx "edit" <(tail -1 "${root}/play/file.txt") && pass "Play's change is still there" ||
  fail "Play's change is still there"
[ "$(git -C "${root}/main" rev-parse HEAD)" = "${task_head}" ] && [ -z "$(git -C "${root}/main" status --porcelain)" ] &&
  pass "the main checkout's files follow main" || fail "the main checkout's files follow main"

# Once Play is clean, a rerun finishes: nothing to fast-forward, Play moved.
git -C "${root}/play" checkout -q -- file.txt
run_land "${root}/task"
expect 0 "Play (${root}/play) now builds main" "a rerun moves Play"
grep -qF "nothing to fast-forward" <<<"${output}" && pass "the rerun had nothing to fast-forward" ||
  fail "the rerun had nothing to fast-forward: ${output}"
[ "$(git -C "${root}/play" rev-parse HEAD)" = "${task_head}" ] && pass "Play is at main" || fail "Play is at main"

# A second task, landed in one run with a clean Play.
git -C "${root}/main" worktree add -q -b atlas/second "${root}/second" main
echo four >"${root}/second/four.txt"
git -C "${root}/second" add four.txt && git -C "${root}/second" commit -qm "second task"
run_land "${root}/second"
expect 0 "now builds main" "a landing with a clean Play"
second_head=$(git -C "${root}/second" rev-parse HEAD)
[ "$(heads)" = "${second_head} ${second_head}" ] && [ "$(git -C "${root}/play" rev-parse HEAD)" = "${second_head}" ] &&
  pass "main, origin and Play are at the second task" || fail "main, origin and Play are at the second task"

if [ "${failures}" -gt 0 ]; then
  echo "test_land: ${failures} failed"
  exit 1
fi
echo "test_land: all passed"
