# UI8 — one map model in the navigator: handoff

**Result:** expanding a project in the navigator lists its systems from the
systems map, the same cards the canvas's overview draws, instead of the
legacy area list. Selecting one focuses the project on the canvas and
selects that system, so its inspector opens, exactly as Find does.

- **`ArchitectureMapController.overviewSystems(_:)`:** the overview scene's
  cards, in the project's current context and lens, cached per publication,
  context and lens. The navigator doesn't rebuild a scene on every render.
- **Rows:** the kind's symbol, the title, and the card's basis as help text,
  with a selected state for VoiceOver.
- **The project's status line** under its name comes from the map's own
  status ("Mapping this project…", "This project hasn’t been mapped yet.",
  failures) rather than the legacy graph's.
- **Kept:** "Workspace-only changes". The legacy graph still serves New
  Task's target areas, when the map isn't loaded, and the area inspector.

## Checks

- The private Debug build succeeds.

## User checks (pending)

- Expand a project: its systems are listed.
- Select one: the canvas focuses it and the inspector shows it.
- A project still mapping shows its status.

## Review

REVIEW_PENDING
