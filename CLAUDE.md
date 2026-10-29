@AGENTS.md
@docs/WORKTABLE.md

## Xcode Play always runs the latest app

The user launches Atlas by pressing Play (⌘R) in Xcode on
`/Users/nayak/Developer/atlas-play/atlas.xcodeproj` (user decision, October 14).
That folder is a Git worktree detached at local `main`. It exists only to be
built; Xcode builds it into `/Users/nayak/Developer/atlas-play/build/XcodePlay`.

- **After every change you integrate into local `main`,** update the Play folder
  so that pressing Play builds it. Check that
  `git -C /Users/nayak/Developer/atlas-play status` is clean, run
  `git -C /Users/nayak/Developer/atlas-play checkout --detach main`, and confirm
  its HEAD equals `main`. Do the same before ending any chat in which `main`
  moved.
- **If the Play folder has changes,** don't discard, stash or overwrite them.
  Tell the user what blocks the update.
- **Don't edit, test or build in the Play folder, and don't launch the app.**
  The user presses Play. Your usual private Debug build confirms that Play will
  compile.
- **In your final message,** say whether Play now builds the latest `main`, or
  what still blocks it.
- `/Users/nayak/Documents/atlas` is an ordinary working checkout and may be on
  any branch, so never rely on it for Play.

## Other folders

The user keeps `~/Documents` uncluttered (October 29): its only Atlas folder
is this checkout. Extra worktrees go in `~/Developer`, never `~/Documents`:
`atlas-play` (above), `atlas-rc3` (the source of release candidates) and
`atlas-rg6` (regressions and reviews), all detached at `main` when idle.
Old design mockups and research notes are in `~/Developer/atlas-archive`.
