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

REVIEW_PENDING
