@AGENTS.md
@docs/DECISIONS.md

The two sections below are the maintainer's, for sessions on their Mac:
they apply only where `~/Developer/atlas-play` exists. Contributors: see
[CONTRIBUTING.md](CONTRIBUTING.md).

## Xcode Play always runs the latest app

The user launches Atlas by pressing Play (⌘R) in Xcode on
`~/Developer/atlas-play/atlas.xcodeproj` (user decision, October 14).
That folder is a Git worktree detached at local `main`. It exists only to be
built; Xcode builds it into `~/Developer/atlas-play/build/XcodePlay`.

- **After every change you integrate into local `main`,** update the Play folder
  so that pressing Play builds it. `scripts/land.sh` does this when it lands a
  task (exit 3 when Play couldn't be updated, 4 when the push failed; a line
  says why); after a merge made any
  other way, do it by hand: check that
  `git -C ~/Developer/atlas-play status` is clean, run
  `git -C ~/Developer/atlas-play checkout --detach main`, and confirm
  its HEAD equals `main`. Do the same before ending any chat in which `main`
  moved.
- **If the Play folder has changes,** don't discard, stash or overwrite them.
  Tell the user what blocks the update.
- **Don't edit, test or build in the Play folder, and don't launch the app.**
  The user presses Play. Your usual private Debug build confirms that Play will
  compile.
- **In your final message,** say whether Play now builds the latest `main`, or
  what still blocks it.
- `~/Documents/atlas` is an ordinary working checkout and may be on
  any branch, so never rely on it for Play.

## Other folders

The user keeps `~/Documents` uncluttered (October 29): its only Atlas folder
is this checkout, and the only standing worktree is `~/Developer/atlas-play`
(above). A session running as a Noon task works in that task's workspace
(AGENTS.md, "Work where Noon can see you"). Other checkouts (a release
candidate's source, a regression or review, work started outside Noon) are
temporary worktrees in `~/Developer`, removed when done (AGENTS.md, "Work
where Noon can see you"), a release's or a regression's with
their logs kept in this checkout's `build/<Task>/`. Logs of the former
`atlas-rc3` and `atlas-rg6` worktrees are in `build/FromWorktrees/`.
