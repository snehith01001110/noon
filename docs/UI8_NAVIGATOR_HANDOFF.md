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
- **Kept:**
  - "Workspace-only changes".
  - The legacy graph still serves New Task's target areas when the map isn't
    loaded, and that link's area inspector.
  - The legacy area inspector's relationship evidence is no longer reachable
    from the navigator. The map inspector's evidence replaces it.

## Checks

- The private Debug build succeeds.

## User checks (pending)

- Expand a project: its systems are listed.
- Select one: the canvas focuses it and the inspector shows it.
- A project still mapping shows its status.
- Attach and remove a Swift compiler export from the map's ⓘ popover. The
  file panel may close the popover; confirm the result is applied.

## Review

One light fresh review of `b81575a` found 2 majors, repaired at the stack's
tip.

1. **The Swift compiler-evidence Attach/Remove control had become
   unreachable.** It lived only in the area inspector, which the old
   navigator rows opened.
   - **Now:** it is in the map's coverage popover (ⓘ), next to the coverage it
     affects. PROTOCOL says so.
2. **From a focus scene, a system picked in the navigator (or Find) stayed off
   the canvas.** The reveal only entered scenes. The probe left 18 of 30, 126
   of 156 and 40 of 42 focus pairs undrawn.
   - **Now:** when the entity is a card of the home overview and the canvas is
     in a focus scene, `reveal` returns to the overview (and the canvas fits).

**Minor findings, also fixed:**
- The navigator's status line shows only when the runtime can map, so there
  is no endless "Mapping this project…".
- Removed projects' cached rows are dropped.

**After:** the private Debug build succeeds; Core 222.

**Confirmation:** **PASS**. The probe was re-run over both lenses, every
overview card's focus scene and one level of child focus, on five dumps: no
pick of an overview system stays off the canvas (51, 459, 267, 51 and 754
pairs now return to the overview).

**Integrated:** merge `MERGE_UI_STACK`.
