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

- ⌘+ and ⌘− with a terminal and a diff open; the size kept after a relaunch.
- Back (⌘[) while typing in the composer; Fit Map.
- The sheets' look.
- The task inspector's footer.

## Review

REVIEW_PENDING
