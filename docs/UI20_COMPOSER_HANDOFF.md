# UI20 — typing in the composer redraws only the composer

This is the responsiveness audit's last open item (#10, minor).
- **Before:** the New Task box's text was the window root's `@State`, so
  every keystroke re-ran the whole `ContentView` body: both navigator lists,
  the toolbar, the canvas host and the menu commands.
- **Now:** the composer is its own view (`QuickTaskComposer`).

## Result

- **Where the text lives:** an `@Observable` `ComposerText`. `ContentView`
  holds it in `@State` but never reads it in its body, so with Observation
  only the composer, which reads it, redraws on a keystroke.
- **A half-typed prompt is kept** when the Tasks list is hidden or the
  navigator shows Projects. The composer exists only on the Tasks tab, so
  plain view state would have been lost there.
- **Clearing after New Task:** when New Task (More Options…) starts a task
  with the composer's text, the composer is cleared, as before. The window
  does this inside its `startedTask` action, which doesn't observe the text,
  so it also works while the composer isn't shown.
- **Unchanged:**
  - Return and Send;
  - the agent menu, More Options… and Rescan;
  - the project picker (it still writes the window's project choice);
  - the clear after a successful start.

## Checks

- The private Debug build succeeds.
- No harness compiles `ContentView`. Behavior is unchanged except where the
  composer's text is stored.

## User-owned checks (pending)

- Type in the composer, switch to Projects and back: the text is still
  there.
- Send with Return: the task starts and the box clears.
- More Options… → Run: the box clears.

## Review

REVIEW_PENDING
