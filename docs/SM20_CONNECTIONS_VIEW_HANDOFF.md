# SM20 — one connections view, the lens a filter with counts

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM20 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM19.
Model check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 /
xhigh, a match.

## The defect

The map opened on Interactions, which is empty for every one of the user's
projects and for Atlas. So the first impression was "no arrows" even when the
Dependencies lens had them one click away. Each lens is empty for some real
repository (Online Boutique has no dependencies, cal.com and excalidraw no
interactions), so neither lens can be dropped.

## The change

- **Core** (`ArchitectureLens`, `ArchitectureConnectionCounts`):
  - **The new `.all` lens** draws both families, and every request now
    defaults to it.
  - **`connectionCounts(_:)`:** the distinct relations each family set draws
    in the request's view, whatever its filter. It is computed once with the
    view's layout, off the main actor, and kept per project by the controller.
  - **`isDependency`:** marks imports, references, builds, packaging and
    ordering edges.
- **Header:** the control reads **All · Interactions (n) · Dependencies (n)**.
  Registration arrows (`registers`, `serves`) count as interactions.
  - **Compact width (below 570 pt):** one small Connections menu with the three
    filters and their counts.
  - **Help:** the tooltip gives both counts.
  - **Empty filter:** choosing a filter with no connections keeps it enabled,
    and the status line says "No interactions mapped in this view." (or
    dependencies, or connections for All). This shows only when no other
    status is showing.
- **Canvas:** dependency arrows are lighter (38% instead of 55%), thinner
  (0.9 pt instead of 1.2 pt) and have smaller heads, so the two families read
  apart in one view. Dashed still means configured; labels are unchanged.
  The outline, Find and the inspector keep the family names.
- **Docs:** the user's [map guide](MAP_GUIDE.md) and the
  [UI checklist](UI_ACCEPTANCE_CHECKLIST.md).

## Layout of the All view

Every scene was measured with the app's signed helper (JIT), in the scripts'
`measure_architecture_layout` harness. That is each overview per context and
lens, plus up to 40 focus scenes per publication, for:
- the oracle corpus's full publications;
- cal.com and Kubernetes (SM17's clones);
- Atlas.

No All scene needed the native fallback. The slowest All overview is
cal.com's, at 0.50 s for 128 cards and 283 arrows; Dependencies alone takes
0.45 s for the same scene. The ticket's "fall back to the lens with more edges"
therefore doesn't arise on any measured repository. If ELK ever fails, the
existing basic-layout fallback (labelled) still applies.

| Repository | Whole repository: interactions / dependencies | First view |
| --- | --- | --- |
| FastAPI template | 12 / 4 | 7 / 4 (default Compose context) |
| Online Boutique | 36 / 0 | 20 / 0 |
| Atlas (oracle pin) | 1 / 5 | 1 / 5 |
| excalidraw | 0 / 132 | 0 / 0 (one context) |
| cal.com | 0 / 364 | 0 / 4 |
| tigermonkey | 0 / 0 overview | 0 / 6 inside (SM19) |
| paloma-data, pixel-pane | 0 / 0 | 0 / 0 (SM22, SM23) |

Counts are what the view draws: relations inside one card aren't drawn, so
they aren't counted (excalidraw's whole-repository 132 are its imports
between packages).

## Checks

- **Core:** 232 with the embedded runtime and the release helper. New tests:
  - All draws exactly the union of the two filters' edges, on five
    publications and their focus scenes;
  - the counts equal the distinct relations each filter draws, and don't
    depend on the filter;
  - dependency edges are marked.

  Two FastAPI tests that check the interaction oracle now ask for that filter
  explicitly.
- **Projection and harness:** the projection cross-process check (1,326
  identical files, now with All scenes) and the map harness.
- **App:** the private Debug build (`build/SM20/DerivedData`) succeeds. It was
  not launched.
- **Logs:** `build/SM20/` in the main checkout, including the layout report
  `layout-report.json`.
- **Unaffected:** no Rust change, so the runtime suites from SM19 stand.

## Review

A light fresh review (`build/SM20/review.md`) found two majors, both repaired:
- **Registration arrows drawn but not counted.**
  - **The defect:** FastAPI's uv workspace opens on `app` with its 6
    `registers` arrows, yet read "Interactions (0) · Dependencies (0)" and "No
    connections mapped in this view." Under Dependencies, the registrations
    stayed drawn.
  - **The repair:**
    - `registers` and `serves` count as interactions, and are drawn only under
      All and Interactions.
    - The empty-view line also requires the laid-out scene to have no arrows.
  - **The test:** it now walks every context's overview and every focus
    scene. For each, every count equals the distinct relations the filter
    draws, and a zero count means nothing is drawn.
- **The wider control at narrow widths.**
  - **The defect:** with counts, the control is about 90 pt wider, which
    could bring back UI13's narrow-header overflow.
  - **The repair:** below 570 pt (was 480), the header shows a small
    Connections menu instead: one icon, narrower than the old two-icon
    control. It lists the three filters with their counts. VoiceOver reads
    "Connections: …" with the chosen filter.
- **Checks after the repairs:** Core 233; the projection check (1,326 files);
  the map harness; the Debug build.

The rest checked sound: no stale counts, about 6 ms extra projection per
relayout on cal.com, no leftover two-lens assumptions, and dropping the lens
fallback is supported by the measurements.

## Not done

- **User acceptance:** the UI is the user's to accept (pending):
  - the 30-second comprehension check on the FastAPI template and one
    personal project;
  - the control at compact width;
  - the lighter arrows.
