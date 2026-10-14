# UI15 — keyboard and VoiceOver on the essential flows

A second fresh UI audit (October 14) looked at keyboard-only and VoiceOver
use. Its four majors and one minor are fixed here.

## Result

- **The map outline no longer changes the map while you move through it.**
  - Arrowing onto a system's part, or onto a connection row, used to open that
    system. That rebuilt the outline around it (the other systems vanished)
    and added a Back step for each arrow press.
  - Selections made in the outline now show details only
    (`ArchitectureMapController.quietSelection`, consumed by the canvas's
    selection handler).
  - **Return or double-click** (the List's primary action), or **Show on
    Map** in its context menu, opens a card that has parts. For a part that
    isn't drawn, it opens the nearest drawn system containing it. Rows have
    a VoiceOver hint.
- **Clicking a card gives the map keyboard input.** A card click asks the
  canvas surface to become first responder (`mapKeyFocusRequest`), so
  Return, the arrows, + / − and F act on the map. Return no longer goes to
  the field focused before the click (for example, starting the composer's
  task).
- **View → Open Selected System** opens the selected card. It is enabled
  only for a drawn card with parts, and has no shortcut, since ⌘↓ belongs to
  text fields. Return on a leaf card does nothing, as its tooltip says.
- **Tab leaves the instructions box.** In the composer and New Task, Tab and
  Shift-Tab move to the next or previous control (`insertTab` /
  `insertBacktab`); Option-Tab still types a tab.
- **The merge confirmation:**
  - Return confirms (Merge is the default action).
  - A stopped task's sheet says "Only these commits merge. The task keeps
    its workspace." It no longer says the task keeps running.

## Checks

- The private Debug build succeeds.
- `scripts/test_architecture_map.sh`: PASS (outline, navigation, reveal).
- No Core change.

## User-owned checks (pending)

- **Outline (with VoiceOver on):** arrow through the outline, including into
  an expanded system. The map and the list stay put. Return opens the
  selected system, and Back returns.
- **Return after a click:** click a card, then press Return. It opens, and
  nothing is typed or started in the composer.
- **Tab:** in New Task, Tab from the instructions moves focus. Full Keyboard
  Access may be needed to reach pickers and buttons.
- **Merge:** Return confirms the merge, and a stopped task's sheet wording is
  as above.

## Review

One light fresh review of `c699f98` found 3 majors. They were repaired on
the stack's tip (above UI16).

1. **Connection rows couldn't hold the outline's highlight.** A "→ db" row
   selects db, so the list jumped to db's own row, and the next arrow press
   continued from there.
   - **Now:** the panel remembers the row the user moved to (`outlineRow`)
     and keeps it highlighted while its target is the selection. Echoes that
     repeat the current selection return early.
2. **A quietly selected item couldn't be revealed by selecting it again.**
   Reveal ran only when the selection value changed, so a preview row, Find
   or the navigator picking the same item did nothing.
   - **Now:** `WorkspaceModel.selectionRevision` counts every `select` call,
     and the canvas reveals on that.
3. **Only a click on a card's body gave the map keyboard input.**
   - **Now:** also the canvas's `enter` (chevron, "+N more", double-click,
     Open), preview rows, ports and Show Details.

**Also:** `quietSelection` now sits above `reveal`'s doc comment.

**After:**
- The private Debug build succeeds.
- The graph-shell, layout-workspace, inspection-coordinator,
  session-inspector and map-controller harnesses pass.

**Confirmation** (`d36f2b6`): **PASS**. All three repairs hold, and the
fit is right in either handler order.

Its minor is left as is: clicking the already-selected outline row no longer
re-shows a hidden inspector.

**Integrated:** merge `MERGE_UI15_16`.
