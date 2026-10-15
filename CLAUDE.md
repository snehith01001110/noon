@AGENTS.md
@docs/WORKTABLE.md

## Xcode Play always runs the latest app

The user launches Atlas by pressing Play (⌘R) in Xcode on
`/Users/nayak/Documents/atlas-play/atlas.xcodeproj` (user decision, October 14).
That folder is a Git worktree detached at local `main`. It exists only to be
built; Xcode builds it into `/Users/nayak/Documents/atlas-play/build/XcodePlay`.

- **After every change you integrate into local `main`,** update the Play folder
  so that pressing Play builds it. Check that
  `git -C /Users/nayak/Documents/atlas-play status` is clean, run
  `git -C /Users/nayak/Documents/atlas-play checkout --detach main`, and confirm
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
