# UI13 — map polish: handoff

From the fresh end-to-end UI audit (findings 4, 9, 10 and 11).

- **The retired inspector is no longer reachable from the navigator:** the
  "Workspace-only changes" link opened the legacy area inspector, with its old
  graph vocabulary. The map header already counts a task's files outside the
  view ("Outside this view"), and each task's Changes tab lists them.
- **The header fits:** the context menu stays between 80 and 170 pt and
  truncates a long name (a Compose context can be named like "compose.yml +
  compose.override.yml"). The breadcrumbs truncate before the controls
  overflow.
- **The camera follows navigation:**
  - changing the lens refits, as changing the context already did;
  - the inspector's "Open …" refits through the canvas.
- **Back with nothing selected:** in All Projects, Back (⌘[ and View → Back)
  falls back to the one project that can go back, matching the header's Back
  chevron.
- **The map inspector** has the same expand and close buttons as the task
  inspector, and Escape closes it. Unlike the task inspector, it has no
  terminal that needs Escape.

## Checks

The private Debug build succeeds.

## User checks (pending)

- The header at 1120 × 720 with both side panes open.
- The lens switch and "Open …" from the inspector.
- Back with nothing selected.
- The inspector's close button and Escape.

## Review

One light fresh review of `b302d39` found 2 majors, repaired at the stack's
tip.

1. **The inspector's "Open …" fitted the old scene and then blocked the
   new one's fit.** Layout is asynchronous, and the plain fit request disarmed
   auto-fit.
   - **Now:** a separate `mapNavigatedRequest` maps to the canvas's
     `navigated()`, which arms a fit for the next scene, as the canvas's own
     navigation does.
2. **In a narrow header the context menu shrank to a bare arrow,** about
   8–15 pt at 360–450 pt headers.
   - **Now:** it has a minimum width of 80 pt (max 170), so its name stays
     readable and clickable; the breadcrumbs truncate instead.
   - The ineffective middle truncation was dropped.

**Confirmed fine:**
- The link removal: each task's Changes tab lists everything, and the header
  counts files outside the view.
- The Back fallback is consistent in both places.
- The inspector's restructure and its Escape scope. Escape works when focus
  is inside the inspector; clicking a card leaves focus on the canvas.

**After:** the private Debug build succeeds.

**Confirmation round 1** (`8a9c116`): both repairs work. The inspector's Open
fits the entered scene, and the menu measures 85–103 pt with its name shown.
One gap remained: at the 360 pt minimum header (1120 × 720 with both panes)
the project name vanished, and ⓘ ran past the canvas, because the
segmented lens picker alone takes about 190 pt.

**Now:**
- the header's width is clamped to the canvas's remaining width (minimum
  280 pt);
- below 480 pt the lens control shows icons only (Interactions ⇄,
  Dependencies 📦), about 70 pt, keeping its tooltip and accessibility names.

**Confirmation round 2** (`7626d2e`): the layout fits at 360, 352, 300 and
280 pt. Everything fits, and ⓘ stays inside the header. One gap remained:
VoiceOver read the icon-only lens segments by their symbol names ("Left and
right arrows", "Box").

**Now:**
- the icons are `NSImage(systemSymbolName:accessibilityDescription:)` with
  "Interactions" and "Dependencies"; the reviewer's probe confirmed VoiceOver
  reads those;
- the compact choice follows the canvas width, not the pan offset, so dragging
  doesn't flip it.

**Confirmation round 3** (`4a29fae`): **PASS**. VoiceOver announces
"Interactions" and "Dependencies", and the compact choice doesn't follow
panning.

**Integrated:** merge `MERGE_UI_AUDIT`.
