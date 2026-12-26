#!/bin/bash
# OG4: lands the task branch checked out where this runs into `main`, the way AGENTS.md
# says a task lands. Run it in the task's workspace once its checks and its fresh
# review passed:
#
#   scripts/land.sh            # land: fast-forward, push, update the Play folder
#   scripts/land.sh --dry-run  # the same checks; prints the plan and changes nothing
#   scripts/land.sh --keep     # land, and keep a worktree of ~/Developer (below)
#
# It refuses, with the reason and exit 1, when the workspace is on `main`, isn't on a
# branch, is the Play folder or has uncommitted changes; when its branch doesn't contain `main`, or
# `origin`'s `main` (fetched first; take it first: a conflict needs judgement, so it
# never merges for you); when the main checkout (the repository's first worktree) isn't
# clean and on `main`; when the static checks (`scripts/verify.sh static`, of the tree
# being landed) fail; or when any commit it would push touches the Sparkle key. Then it
# fast-forwards `main` in the main checkout to the very commit it checked, pushes it to
# `origin`, deletes the task branch's copy on `origin` when that copy is contained in
# what landed (one holding other commits stays, and is named), and moves the Play folder
# (CLAUDE.md; `ATLAS_LAND_PLAY`, default ~/Developer/atlas-play) to `main` when its
# status is clean. A Play folder with changes is never stashed or overwritten.
#
# Last, a worktree directly in ~/Developer (`ATLAS_LAND_OUTSIDE`: work done outside Noon,
# which no cleanup of Noon's sees) is removed with its branch, build output and logs, once
# all of that worked. It stays, with the reason, when it is locked, was changed meanwhile or
# holds an ignored file that isn't build output. Noon's own workspaces are Noon's to free.
#
# Exit status: 0 landed, pushed and Play updated; 1 refused, nothing changed; 3 landed
# and pushed, Play not updated (the line says why); 4 landed locally, the push failed
# (Play updated if it could be). Running it again finishes what is left. It doesn't
# replace the affected suites, the private Debug build or the fresh review, and it makes
# no release.
set -euo pipefail

target=main
dry_run=0
keep=0
for argument in "$@"; do
  case "${argument}" in
    --dry-run) dry_run=1 ;;
    --keep) keep=1 ;;
    -h | --help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: scripts/land.sh [--dry-run] [--keep]" >&2; exit 2 ;;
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
  git status --short | sed -n '1,10p' >&2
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
  git -C "${main_dir}" status --short | sed -n '1,10p' >&2
  refuse "the main checkout (${main_dir}) has changes (above); they aren't yours to move"
fi

head=$(git rev-parse HEAD)
main_commit=$(git rev-parse "refs/heads/${target}")
git merge-base --is-ancestor "${main_commit}" "${head}" ||
  refuse "${branch} doesn't contain ${target} ($(git rev-list --count "${head}..${main_commit}") commits behind); take ${target} first: git merge ${target}, then the checks again"

has_origin=0
if git remote get-url origin >/dev/null 2>&1; then has_origin=1; fi
if [ "${has_origin}" = 1 ]; then
  # What the push will be compared with: origin's main as it is now.
  git fetch --quiet origin "+refs/heads/${target}:refs/remotes/origin/${target}" ||
    refuse "couldn't fetch origin's ${target} (above); landing needs to know it"
  origin_commit=$(git rev-parse "refs/remotes/origin/${target}")
  git merge-base --is-ancestor "${origin_commit}" "${head}" ||
    refuse "origin's ${target} has commits ${branch} doesn't ($(git rev-list --count "${head}..${origin_commit}")); take them into ${target} in ${main_dir} (git pull --ff-only, or a merge if it diverged), then git merge ${target} here and the checks again"
fi

# Every commit the push would carry, not only the tip (a key added and removed again):
# those origin's main lacks (with no origin, those main lacks).
pushed_from="${main_commit}"
if [ "${has_origin}" = 1 ]; then pushed_from="${origin_commit}"; fi
# --full-history: a merged-in side whose commits add and remove it is looked at too.
if [ -n "$(git rev-list --full-history -n 1 "${head}" --not "${pushed_from}" -- ':(glob)**/noon-sparkle-key.txt')" ]; then
  refuse "a commit of ${branch} not yet in ${target} adds or changes noon-sparkle-key.txt; remove it from the branch's history before anything is pushed"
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
play="${ATLAS_LAND_PLAY:-${HOME}/Developer/atlas-play}"
[ ! -d "${play}" ] || [ "$(cd "${play}" && pwd -P)" != "$(pwd -P)" ] ||
  refuse "this is the Play folder, which is only built; move the branch to a worktree of its own"
outside=0
parent=$(cd "${ATLAS_LAND_OUTSIDE:-${HOME}/Developer}" 2>/dev/null && pwd -P || true)
if [ "${keep}" = 0 ] && [ -n "${parent}" ] && [ "$(dirname "$(pwd -P)")" = "${parent}" ]; then outside=1; fi

if [ "${dry_run}" = 1 ]; then
  say "dry run: nothing changed. The plan:"
  say "  ${merge_plan}"
  if [ "${has_origin}" = 1 ]; then
    say "  push ${target} to origin, and delete origin's ${branch} if what lands contains it"
  else
    say "  no origin: nothing to push"
  fi
  if [ -d "${play}" ]; then say "  move the Play folder (${play}) to ${target} if its status is clean"; else say "  no Play folder at ${play}"; fi
  if [ "${outside}" = 1 ]; then say "  remove this worktree (${here}) and ${branch}, build output and logs included"; fi
  exit 0
fi

if [ "${head}" != "${main_commit}" ]; then
  # The very commit checked above: one committed meanwhile isn't landed unchecked.
  [ "$(git -C "${main_dir}" symbolic-ref --quiet --short HEAD || true)" = "${target}" ] ||
    refuse "the main checkout left ${target} meanwhile; nothing was changed"
  # The reflog names the task's branch (OG1 reads it), not only the commit.
  GIT_REFLOG_ACTION="merge ${branch}" git -C "${main_dir}" merge --ff-only --quiet "${head}" ||
    refuse "the fast-forward failed (did ${target} move meanwhile?); take ${target} again and rerun"
fi
[ "$(git rev-parse "refs/heads/${target}")" = "${head}" ] ||
  refuse "${target} isn't at ${branch} after the fast-forward; look at ${main_dir}"
say "${merge_plan}: done"

pushed=1
if [ "${has_origin}" = 1 ]; then
  if git -C "${main_dir}" push --quiet origin "${target}"; then
    say "pushed ${target} to origin"
    # Origin's copy of the task branch goes only when what landed contains it.
    set +e
    remote=$(git ls-remote --exit-code --heads origin "refs/heads/${branch}")
    listed=$?
    set -e
    remote=${remote%%[[:space:]]*}
    if [ "${listed}" = 0 ] && [ -n "${remote}" ]; then
      if git merge-base --is-ancestor "${remote}" "${head}" 2>/dev/null; then
        if git push --quiet --force-with-lease="refs/heads/${branch}:${remote}" origin --delete "${branch}"; then
          say "deleted origin's ${branch}"
        else
          say "origin's ${branch} wasn't deleted (above); delete it by hand once you've looked"
        fi
      else
        say "origin's ${branch} has commits that didn't land (${remote:0:8}); it was kept: look at it"
      fi
    elif [ "${listed}" != 2 ]; then
      say "couldn't ask origin for ${branch} (above); its copy, if any, was kept"
    fi
  else
    pushed=0
    echo "land: landed in ${target} locally, but pushing it to origin failed (above); rerun to push" >&2
  fi
else
  say "no origin: nothing pushed"
fi
# 4 when the push failed, whatever Play's outcome; else Play's.
finish() {
  if [ "${pushed}" = 0 ]; then exit 4; fi
  if [ "$1" = 0 ] && [ "${has_origin}" = 1 ] && [ "${outside}" = 1 ]; then remove_outside; fi
  exit "$1"
}

# The worktree of a session outside Noon goes once its work is on origin's main.
remove_outside() {
  local other
  if [ "$(git rev-parse HEAD)" != "${head}" ] || [ -n "$(git status --porcelain)" ]; then
    say "kept ${here}: it changed while it landed; run this again"
    return
  fi
  while read -r other; do
    case "$(cd "${other}" 2>/dev/null && pwd -P)/" in
      "$(pwd -P)/"?*) say "kept ${here}: another worktree is inside it (${other})"; return ;;
    esac
  done < <(git worktree list --porcelain | sed -n 's/^worktree //p')
  # Ignored files go with it: only what a build makes again.
  other=$(git status --porcelain --ignored=matching | sed -n 's/^!! //p' |
    grep -vE '(^|/)(build|target|\.build|\.swiftpm|DerivedData|node_modules|__pycache__|xcuserdata|\.DS_Store|[^/]*\.xcframework)/?"?$' || true)
  if [ -n "${other}" ]; then
    sed -n '1,10p' <<<"${other}"
    say "kept ${here}: it holds ignored files that aren't build output (above); look at them, then: git worktree remove"
    return
  fi
  cd "${main_dir}"
  # Git refuses a locked worktree, and one with changes or untracked files.
  if git worktree remove "${here}"; then
    say "removed the worktree ${here}; go on in ${main_dir}"
    git branch --quiet -d "${branch}" || say "${branch} was kept (above)"
  else
    say "kept ${here} (above)"
  fi
}

if [ ! -d "${play}" ]; then
  say "no Play folder at ${play}: skipped"
  finish 0
fi
play_status=$(git -C "${play}" status --porcelain 2>&1) || {
  echo "${play_status}" >&2
  echo "land: Play NOT updated: ${play} isn't a readable checkout (above)" >&2
  finish 3
}
if [ -n "${play_status}" ]; then
  echo "${play_status}" | sed -n '1,10p' >&2
  echo "land: Play NOT updated: ${play} has changes (above); they were left alone. Tell the user what blocks Play." >&2
  finish 3
fi
git -C "${play}" checkout --quiet --detach "${target}" || {
  echo "land: Play NOT updated: the checkout of ${target} in ${play} failed (above)" >&2
  finish 3
}
now=$(git rev-parse "refs/heads/${target}")
[ "$(git -C "${play}" rev-parse HEAD)" = "${now}" ] || {
  echo "land: Play NOT updated: ${play} isn't at ${target} after the checkout" >&2
  finish 3
}
say "Play (${play}) now builds ${target} at ${now:0:8}"
finish 0
