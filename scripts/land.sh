#!/bin/bash
# OG4: lands the task branch checked out where this runs into `main`, the way AGENTS.md
# says a task lands. Run it in the task's workspace once its checks and its fresh
# review passed:
#
#   scripts/land.sh            # land: fast-forward, push, update the Play folder
#   scripts/land.sh --dry-run  # the same checks; prints the plan and changes nothing
#
# It refuses, with the reason and exit 1, when the workspace is on `main`, isn't on a
# branch or has uncommitted changes; when its branch doesn't contain `main` (take `main`
# first: a conflict needs judgement, so it never merges for you); when the main checkout
# (the repository's first worktree) isn't clean and on `main`; when the static checks
# (`scripts/verify.sh static`, of the tree being landed) fail; or when the Sparkle key is
# tracked. Then it fast-forwards `main` in the main checkout, pushes it to `origin`,
# deletes the task branch's copy on `origin` if there is one, and moves the Play folder
# (CLAUDE.md; `ATLAS_LAND_PLAY`, default ~/Developer/atlas-play) to `main` when its status
# is clean. A Play folder with changes is never stashed or overwritten: it is reported,
# and the exit status is 3 (landed and pushed, Play not updated).
#
# Running it again after a failed push or a blocked Play finishes what is left. It
# doesn't replace the affected suites, the private Debug build or the fresh review, and
# it makes no release.
set -euo pipefail

target=main
dry_run=0
for argument in "$@"; do
  case "${argument}" in
    --dry-run) dry_run=1 ;;
    -h | --help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: scripts/land.sh [--dry-run]" >&2; exit 2 ;;
  esac
done

say() { echo "land: $*"; }
refuse() { echo "land: refused: $*" >&2; exit 1; }

here=$(git rev-parse --show-toplevel 2>/dev/null) || refuse "not inside a Git checkout"
cd "${here}"

branch=$(git symbolic-ref --quiet --short HEAD) ||
  refuse "this workspace isn't on a branch (a detached HEAD); check out the task's branch"
[ "${branch}" != "${target}" ] ||
  refuse "this is ${target} itself; run it in the task's workspace, on the task's branch"
git rev-parse --verify --quiet "refs/heads/${target}^{commit}" >/dev/null ||
  refuse "the repository has no ${target} branch"

if [ -n "$(git status --porcelain)" ]; then
  git status --short | head -10 >&2
  refuse "the workspace has uncommitted changes (above); commit or remove them first"
fi

# The main checkout: the repository's first worktree (`git worktree list` lists it first).
main_dir=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
[ -n "${main_dir}" ] || refuse "can't find the repository's main checkout"
[ "$(cd "${main_dir}" && pwd -P)" != "$(pwd -P)" ] ||
  refuse "this is the main checkout; run it in the task's workspace"
main_branch=$(git -C "${main_dir}" symbolic-ref --quiet --short HEAD || true)
[ "${main_branch}" = "${target}" ] ||
  refuse "the main checkout (${main_dir}) is on ${main_branch:-a detached HEAD}, not ${target}"
if [ -n "$(git -C "${main_dir}" status --porcelain)" ]; then
  git -C "${main_dir}" status --short | head -10 >&2
  refuse "the main checkout (${main_dir}) has changes (above); they aren't yours to move"
fi

head=$(git rev-parse HEAD)
main_commit=$(git rev-parse "refs/heads/${target}")
git merge-base --is-ancestor "${main_commit}" "${head}" ||
  refuse "${branch} doesn't contain ${target} ($(git rev-list --count "${head}..${main_commit}") commits behind); take ${target} first: git merge ${target}, then the checks again"

if git cat-file -e "${head}:noon-sparkle-key.txt" 2>/dev/null; then
  refuse "noon-sparkle-key.txt is committed in ${branch}; remove it from the history before anything is pushed"
fi

[ -x scripts/verify.sh ] || refuse "no scripts/verify.sh in this tree to run the static checks"
log=$(mktemp "${TMPDIR:-/tmp}/atlas-land.XXXXXX")
trap 'rm -f "${log}"' EXIT
if ! scripts/verify.sh static >"${log}" 2>&1; then
  tail -25 "${log}" >&2
  refuse "the static checks failed (scripts/verify.sh static; the end of its output is above)"
fi
say "static checks: passed"

if [ "${head}" = "${main_commit}" ]; then
  merge_plan="${target} is already at ${branch} (${head:0:8}); nothing to fast-forward"
else
  merge_plan="fast-forward ${target} in ${main_dir}: ${main_commit:0:8} → ${head:0:8} ($(git rev-list --count "${main_commit}..${head}") commits of ${branch})"
fi
has_origin=0
if git remote get-url origin >/dev/null 2>&1; then has_origin=1; fi
play="${ATLAS_LAND_PLAY:-${HOME}/Developer/atlas-play}"

if [ "${dry_run}" = 1 ]; then
  say "dry run: nothing changed. The plan:"
  say "  ${merge_plan}"
  if [ "${has_origin}" = 1 ]; then
    say "  push ${target} to origin, and delete origin's ${branch} if it has one"
  else
    say "  no origin: nothing to push"
  fi
  if [ -d "${play}" ]; then say "  move the Play folder (${play}) to ${target} if its status is clean"; else say "  no Play folder at ${play}"; fi
  exit 0
fi

if [ "${head}" != "${main_commit}" ]; then
  git -C "${main_dir}" merge --ff-only --quiet "${branch}" ||
    refuse "the fast-forward failed (did ${target} move meanwhile?); take ${target} again and rerun"
fi
[ "$(git rev-parse "refs/heads/${target}")" = "${head}" ] ||
  refuse "${target} isn't at ${branch} after the fast-forward; look at ${main_dir}"
say "${merge_plan}: done"

if [ "${has_origin}" = 1 ]; then
  git -C "${main_dir}" push --quiet origin "${target}" ||
    refuse "landed in ${target} locally, but pushing it to origin failed (above); rerun to push"
  say "pushed ${target} to origin"
  if git ls-remote --exit-code --heads origin "${branch}" >/dev/null 2>&1; then
    git push --quiet origin --delete "${branch}" ||
      refuse "landed and pushed, but deleting origin's ${branch} failed (above)"
    say "deleted origin's ${branch}"
  fi
else
  say "no origin: nothing pushed"
fi

if [ ! -d "${play}" ]; then
  say "no Play folder at ${play}: skipped"
  exit 0
fi
play_status=$(git -C "${play}" status --porcelain 2>&1) || {
  echo "${play_status}" >&2
  echo "land: Play NOT updated: ${play} isn't a readable checkout (above)" >&2
  exit 3
}
if [ -n "${play_status}" ]; then
  echo "${play_status}" | head -10 >&2
  echo "land: Play NOT updated: ${play} has changes (above); they were left alone. Tell the user what blocks Play." >&2
  exit 3
fi
git -C "${play}" checkout --quiet --detach "${target}" || {
  echo "land: Play NOT updated: the checkout of ${target} in ${play} failed (above)" >&2
  exit 3
}
[ "$(git -C "${play}" rev-parse HEAD)" = "${head}" ] || {
  echo "land: Play NOT updated: ${play} isn't at ${target} after the checkout" >&2
  exit 3
}
say "Play (${play}) now builds ${target} at ${head:0:8}"
