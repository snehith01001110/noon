#!/bin/bash
# OG4: scripts/land.sh on disposable repositories: a bare origin, a main checkout, a
# task worktree and a Play worktree (detached), each refusal with its exit status and
# nothing moved (origin's main ahead, the Sparkle key anywhere in what would be pushed, a
# failing static check among them), a dry run, a landing that pushes, deletes the task's
# remote branch and moves Play, a Play with changes left alone (exit 3), a rerun
# finishing what is left, a remote task branch holding other commits kept, and a failed
# push (exit 4) that still moves Play; and a worktree of the folder for work outside Noon,
# removed with its branch only once all of it landed.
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
  output=$(cd "${dir}" && ATLAS_LAND_PLAY="${root}/play" ATLAS_LAND_OUTSIDE="${root}/developer" "${land}" "$@" 2>&1)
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
git -C "${root}/main" push -q origin main
run_land "${root}/task"
expect 1 "doesn't contain main (1 commits behind)" "refused when the branch doesn't contain main"
git -C "${root}/task" merge -q --no-edit main

before=$(heads)
echo secret >"${root}/task/noon-sparkle-key.txt"
git -C "${root}/task" add noon-sparkle-key.txt && git -C "${root}/task" commit -qm key
run_land "${root}/task"
expect 1 "adds or changes noon-sparkle-key.txt" "refused with the Sparkle key committed"
# Added, then removed: still in what would be pushed.
git -C "${root}/task" rm -q noon-sparkle-key.txt && git -C "${root}/task" commit -qm "no key"
run_land "${root}/task"
expect 1 "adds or changes noon-sparkle-key.txt" "refused with the key in the branch's history"
mkdir -p "${root}/task/deep"
echo secret >"${root}/task/deep/noon-sparkle-key.txt"
git -C "${root}/task" reset -q --hard HEAD~2
git -C "${root}/task" add deep && git -C "${root}/task" commit -qm "key in a folder"
run_land "${root}/task"
expect 1 "adds or changes noon-sparkle-key.txt" "refused with the key in a folder"
git -C "${root}/task" reset -q --hard HEAD~1
# Added and removed on a side branch the task merged: still in what would be pushed.
task_tip=$(git -C "${root}/task" rev-parse HEAD)
git -C "${root}/task" switch -q -c side
echo secret >"${root}/task/noon-sparkle-key.txt"
git -C "${root}/task" add noon-sparkle-key.txt && git -C "${root}/task" commit -qm "side key"
git -C "${root}/task" rm -q noon-sparkle-key.txt && git -C "${root}/task" commit -qm "side no key"
echo side >"${root}/task/side.txt" && git -C "${root}/task" add side.txt && git -C "${root}/task" commit -qm side
git -C "${root}/task" switch -q atlas/task
git -C "${root}/task" merge -q --no-ff --no-edit side
run_land "${root}/task"
expect 1 "adds or changes noon-sparkle-key.txt" "refused with the key on a merged-in side"
git -C "${root}/task" reset -q --hard "${task_tip}"
git -C "${root}/task" branch -q -D side

# Someone pushed to origin's main (a pull request merged on GitHub): refused until taken.
git clone -q "${root}/origin.git" "${root}/elsewhere"
echo theirs >"${root}/elsewhere/theirs.txt"
git -C "${root}/elsewhere" add theirs.txt && git -C "${root}/elsewhere" commit -qm theirs
git -C "${root}/elsewhere" push -q origin main
before=$(heads)
run_land "${root}/task"
expect 1 "origin's main has commits atlas/task doesn't (1)" "refused when origin's main is ahead"
[ "$(heads)" = "${before}" ] && pass "nothing moved while origin was ahead" || fail "something moved while origin was ahead"
git -C "${root}/main" pull -q --ff-only origin main
git -C "${root}/task" merge -q --no-edit main
before=$(heads)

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
grep -qF "deleted origin's atlas/task" <<<"${output}" && pass "the landed copy on origin is deleted" ||
  fail "the landed copy on origin is deleted: ${output}"
git -C "${root}/main" reflog -1 --format=%gs main | grep -qF "merge atlas/task: Fast-forward" &&
  pass "main's reflog names the task's branch" || fail "main's reflog: $(git -C "${root}/main" reflog -1 --format=%gs main)"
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

# A third task whose copy on origin has a commit it lacks: landed, the copy kept.
git -C "${root}/main" worktree add -q -b atlas/third "${root}/third" main
echo five >"${root}/third/five.txt"
git -C "${root}/third" add five.txt && git -C "${root}/third" commit -qm "third task"
git -C "${root}/third" push -q origin atlas/third
git clone -q -b atlas/third "${root}/origin.git" "${root}/reviewer"
echo suggestion >"${root}/reviewer/suggestion.txt"
git -C "${root}/reviewer" add suggestion.txt && git -C "${root}/reviewer" commit -qm "a suggestion"
git -C "${root}/reviewer" push -q origin atlas/third
run_land "${root}/third"
expect 0 "has commits that didn't land" "a remote task branch with other commits is kept"
git -C "${root}/origin.git" rev-parse --verify --quiet refs/heads/atlas/third >/dev/null &&
  pass "origin still has atlas/third" || fail "origin still has atlas/third"

# A push origin refuses: landed locally (exit 4), and Play still follows main.
git -C "${root}/main" worktree add -q -b atlas/fourth "${root}/fourth" main
echo six >"${root}/fourth/six.txt"
git -C "${root}/fourth" add six.txt && git -C "${root}/fourth" commit -qm "fourth task"
printf '#!/bin/sh\necho "refused by the test" >&2\nexit 1\n' >"${root}/origin.git/hooks/pre-receive"
chmod +x "${root}/origin.git/hooks/pre-receive"
run_land "${root}/fourth"
expect 4 "pushing it to origin failed" "a refused push exits 4"
fourth_head=$(git -C "${root}/fourth" rev-parse HEAD)
[ "$(git -C "${root}/main" rev-parse main)" = "${fourth_head}" ] && [ "$(git -C "${root}/play" rev-parse HEAD)" = "${fourth_head}" ] &&
  pass "main and Play are at the fourth task though the push failed" || fail "main and Play after a failed push"
rm "${root}/origin.git/hooks/pre-receive"
run_land "${root}/fourth"
expect 0 "pushed main to origin" "a rerun pushes"
[ "$(heads)" = "${fourth_head} ${fourth_head}" ] && pass "origin has the fourth task" || fail "origin has the fourth task"

# Work outside Noon, in the folder for it: the worktree goes once all of it landed.
mkdir "${root}/developer"
run_land "${root}/fourth"
expect 0 "now builds main" "a landed worktree elsewhere, a Noon workspace"
[ -d "${root}/fourth" ] && pass "stays" || fail "stays"
outside="${root}/developer/fifth"
git -C "${root}/main" worktree add -q -b outside/fifth "${outside}" main
printf 'build\ntarget\n*.key\n' >"${outside}/.gitignore"
mkdir -p "${outside}/build/logs" "${outside}/deep/target"
echo log >"${outside}/build/logs/a.log" && echo object >"${outside}/deep/target/a.o"
git -C "${outside}" add .gitignore && git -C "${outside}" commit -qm "fifth task"
run_land "${outside}" --dry-run
expect 0 "remove this worktree" "a dry run says the worktree would go"
[ -d "${outside}" ] && pass "and leaves it" || fail "and leaves it"
echo edit >>"${root}/play/file.txt"
run_land "${outside}"
expect 3 "Play NOT updated" "with Play held up, the worktree isn't removed"
[ -d "${outside}" ] && pass "it can be run again there" || fail "it can be run again there"
git -C "${root}/play" checkout -q -- file.txt
# Origin refuses the push of another commit: landed here only, so the worktree stays.
echo more >"${outside}/more.txt" && git -C "${outside}" add more.txt && git -C "${outside}" commit -qm "more"
printf '#!/bin/sh\nexit 1\n' >"${root}/origin.git/hooks/pre-receive"
chmod +x "${root}/origin.git/hooks/pre-receive"
run_land "${outside}"
expect 4 "pushing it to origin failed" "a refused push from there"
[ -d "${outside}" ] && pass "keeps the worktree" || fail "keeps the worktree"
# Somebody commits in it during the push.
cat >"${root}/origin.git/hooks/pre-receive" <<EOF
#!/bin/sh
unset GIT_DIR GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
echo late >"${outside}/late.txt"
git -C "${outside}" add late.txt && git -C "${outside}" commit -qm late
EOF
run_land "${outside}"
expect 0 "it changed while it landed" "a commit made during the push"
[ -e "${outside}/late.txt" ] && pass "keeps the worktree and the commit" || fail "keeps the worktree and the commit"
rm "${root}/origin.git/hooks/pre-receive"
git -C "${root}/main" worktree add -q --detach "${outside}/build/inner" main
run_land "${outside}"
expect 0 "another worktree is inside it" "a worktree inside its build folder"
[ -d "${outside}/build/inner" ] && pass "keeps both" || fail "keeps both"
git -C "${root}/main" worktree remove "${outside}/build/inner"
echo mine >"${outside}/private.key"
run_land "${outside}"
expect 0 "private.key" "an ignored file that isn't build output is named"
[ -e "${outside}/private.key" ] && pass "and keeps the worktree" || fail "and keeps the worktree"
rm "${outside}/private.key"
run_land "${outside}" --keep
expect 0 "now builds main" "--keep lands"
[ -d "${outside}" ] && pass "and keeps the worktree when asked" || fail "and keeps the worktree when asked"
git -C "${root}/main" worktree lock "${outside}"
run_land "${outside}"
expect 0 "kept " "a locked worktree is kept"
[ -d "${outside}" ] && pass "with its files" || fail "with its files"
git -C "${root}/main" worktree unlock "${outside}"
run_land "${outside}"
expect 0 "removed the worktree" "a landed worktree outside Noon is removed"
[ ! -e "${outside}" ] && ! git -C "${root}/main" rev-parse --verify --quiet refs/heads/outside/fifth >/dev/null &&
  pass "its folder and its branch are gone" || fail "its folder and its branch are gone"
git -C "${root}/main" cat-file -e main:.gitignore && [ "$(git -C "${root}/main" rev-parse main)" = "$(git -C "${root}/origin.git" rev-parse main)" ] &&
  pass "its work is on main, here and on origin" || fail "its work is on main, here and on origin"

# The Play folder is in that folder too, and could be on a branch.
git -C "${root}/main" worktree move "${root}/play" "${root}/developer/play"
ln -s "${root}/developer/play" "${root}/play"
git -C "${root}/play" switch -q -c by-mistake
echo oops >"${root}/play/oops.txt" && git -C "${root}/play" add oops.txt && git -C "${root}/play" commit -qm oops
before=$(heads)
run_land "${root}/developer/play"
expect 1 "this is the Play folder" "refused in the Play folder"
[ -e "${root}/developer/play/oops.txt" ] && [ "$(heads)" = "${before}" ] && pass "which stays, and nothing moved" || fail "which stays, and nothing moved"

if [ "${failures}" -gt 0 ]; then
  echo "test_land: ${failures} failed"
  exit 1
fi
echo "test_land: all passed"
