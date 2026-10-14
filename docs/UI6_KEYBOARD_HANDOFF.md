# UI6 — keyboard, readability and consistency: handoff

**Result:** text size can be changed and is remembered; map navigation works
from the menu bar; sheets look like the app; colors come from the theme;
duplicate controls are gone.

## What changed

- **Text size:** View → Bigger Text (⌘+), Smaller Text (⌘−) and Default Text
  Size.
  - It changes every terminal at once, open or reopened, and the diff (one
    point smaller), from 10 to 24 pt.
  - It is remembered (`atlas.terminalFontSize.v1`; the default is 13).
  - `TerminalRegistry.fontSize` applies it to every presentation, including
    new ones.
- **Map from the menu bar:** View → Back (⌘[) and Fit Map.
  - They work wherever focus is. Before, ⌘[ and F worked only when the canvas
    had focus.
  - The canvas carries them out through request counters on the store.
  - Back is disabled when the current map can't go back.
- **One Find:** "Quick Open… ⌘P" did exactly what "Find in Workspace… ⌘F"
  does, so it is removed.
- **Sheets:** `atlasSheet()` gives Workspace Cleanup, the draft launch sheet
  and Find the app's background, text, tint and dark appearance. A sheet is
  its own window and doesn't inherit the forced appearance. New Task already
  had it.
- **Colors:**
  - Secondary text uses `AtlasTheme.muted`, and accent uses
    `AtlasTheme.accent`, everywhere in the views.
  - The diff's removed lines use the new `AtlasTheme.danger` instead of
    `systemRed`.
- **The task inspector:**
  - The footer's "Open workspace" link is removed; the folder button and the
    actions menu's "Open Workspace" remain.
  - "Stop session" is now "Stop Task".

**Deliberately not done:** binding Escape to close the task inspector. The
terminal needs Escape (Claude Code uses it to interrupt), and an inspector
shortcut would compete with it.

## Checks

- The private Debug build succeeds.
- Core 222; Terminal 25.

## User checks (pending)

- ⌘+ / ⌘= and ⌘− with a terminal and a diff open, the size kept after a
  relaunch, and no stray cursor in an agent terminal after a change.
- Back (⌘[) while typing in the composer; Fit Map.
- The sheets' look.
- The task inspector's footer.

## Review

One light fresh review of `70d6034` found 2 majors, both in text size. They
are repaired at the stack's tip.

1. **A size change resized hidden running terminals' grids without their
   PTY.** SwiftTerm's font change resizes the grid at once, and a hidden host
   never resizes the PTY, so a background agent drew at the old width.
   - **Now:** the presentation keeps the requested size. It applies it at once
     only when visible or no longer running; a hidden running terminal applies
     it in the host's next layout, so the grid and PTY change together.
   - After the change it re-runs SwiftTerm's frame sizing, which accounts for
     the scroller.
   - **New test** `aTextSizeChangeWaitsForAHiddenRunningTerminalToBeShown`:
     a hidden terminal's grid and PTY don't change, and once shown again there
     is exactly one resize, to the smaller grid.
2. **⌘= (how most people press ⌘+) did nothing.**
   - **Now:** the menu binds ⌘=, and the app delegate's key monitor maps ⌘+ as
     typed (⌘⇧=, or the keypad +) to Bigger Text.

**Minor findings, also fixed:**
- Back and Fit Map are disabled while the map is hidden (details focused).
- The README no longer lists ⌘P.

**Kept:** SwiftTerm's resize does a soft reset of terminal modes, which may
show a stray cursor in an agent's terminal after a size change. This is
added to the user check.

**After:** Terminal 26; the private Debug build succeeds.

**Confirmation:** **PASS**. Terminal tests 19/19 in the reviewer's run, including the new hidden-terminal test.

**Integrated:** merge `MERGE_UI_STACK`.
