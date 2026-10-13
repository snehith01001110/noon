# SM08.2 — Native map views — October 13, 2026

Result: the map canvas now shows each project's systems map instead of the legacy
area graph. That covers:
- the overview and focus scenes, laid out by the layout helper with native
  fallback;
- cards with previews, markers and "+N more", ports, focus groups, and labelled
  dashed and solid edges;
- breadcrumbs and Back, the lens and context pickers, and honest status with
  actions;
- an architecture inspector with source evidence, an accessible outline, and Find
  over systems and connections.

Node dragging, the area editor entry points and area arranging are gone from the
map. A private Debug build succeeds and is signed. Nothing was launched; UI
acceptance belongs to the user.

Ticket: [execution plan §SM08](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md), part 2 of 2;
SM08.1 is the model.

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**AtlasCore:**
- **Selection:** `WorkspaceSelection` gains `.entity(projectID:entityID:)` and
  `.mapEdge(projectID:edgeID:)`. A map edge is a scene edge ID, or one relation's
  ID from Find. They reconcile like the other map selections, and `mapProjectID`
  reports their project.
- **Projection API:** `ArchitectureProjection.entities`, `ancestors(of:request:)`,
  `summary(_:from:)` and `proofItems(_:)` are now public for the app.

**`Atlas/Models/ArchitectureMapController.swift` (new):** the map per project,
presentation only (no session, provider or scope access).
- **Navigation:** `enter`, `back`, `home`, `setLens` and `setContext`, with
  paths reconciled when a new publication arrives.
- **Layout:** each change projects and lays out the current scene off the main
  actor; only the latest request per project is applied.
  - A failed or pending layout keeps the previous scene on screen and reports
    the error.
  - The app's engine is `FallbackSceneLayout.embedded()`, and geometry is cached
    under the data directory (SM08.1).
- **Canvas:** `blocks(order:collapsed:)` packs projects in sidebar order.
  Collapsed or not-yet-laid-out projects keep a header-only block, so their
  status and actions stay visible.
- **Hits and Find:** `hit` and `selection(for:)` turn hits into selections, and
  `find` searches across projects.
- **`reveal`:** selecting a part that isn't drawn enters the focus scene of its
  nearest drawn ancestor.
- **`retain`:** forgets removed projects, including their cached geometry.

**`AtlasStore`:**
- Owns the controller and configures it with the data directory.
- Feeds it publications from the coordinator, and retains the project list.
- Maps a never-mapped project once automatically (status "not mapped", idle,
  no error); every other start stays an explicit Map/Retry.

**`InspectionCoordinator`:**
- Every project's architecture is read in the background loop: every 3 s while
  a job is active, every 60 s otherwise. A read fetches a publication only when
  it changed, and the focused project is still read first.
- `architectureEvidence(…)` gives the inspector its excerpts.

**`WorkspaceCanvasView` (rewritten):**
- **Drawing:**
  - Project blocks, focus groups with their ports, and edges from the geometry
    sections, with arrowheads at the receiver.
  - Configured and routed edges are dashed, code-proven ones solid.
  - Labels sit in their label frames, and a selection highlights.
  - Cards and ports are native views scaled with the viewport. Only visible ones
    are built.
- **Input:**
  - Click selects (card, port, edge or group), and a blank click deselects.
  - Double-click, the card's chevron, or Return on the selected card enters its
    focus. ⌘[ goes back.
  - Dragging anywhere pans, cards included; cards never move. Scroll, pinch,
    keyboard and Fit behave as before.
- **Kept:** viewport persistence per scope, automatic fitting (now also on scene
  changes), the agent-card lane beside the projects, and the empty and
  unavailable states.
- **Removed:** area nodes, drag-to-move, "Edit Areas…", "Arrange", "Tidy
  projects" and the relationship-category filter on the map.

**`ArchitectureMapViews.swift` (new):**
- **`ArchitectureCardView`:** kind glyph, title, basis line, ingress markers,
  clickable preview rows, "+N more", a chevron, a context menu, and accessibility
  labels.
- **`ArchitecturePortView`:** an external system in a focus scene.
- **`ArchitectureMapHeader`:**
  - The project name (focus and overview), breadcrumbs, and Back.
  - The "Native layout" label when the fallback engine was used.
  - An Interactions/Dependencies lens picker, and a context menu ("Whole
    repository" plus each context, with the default marked).
  - Coverage, and the status message with its action (Map Project or Retry).
- **`ArchitectureCoverageView`:** what each adapter declared, and its notes.
- **`ArchitectureOutlinePanel`:**
  - The current scene of every shown project as an `OutlineGroup`, with each
    entity's children and connections.
  - Selection is shared with the canvas, and selecting an item reveals it.
- **`ArchitectureInspector`:**
  - **Entity:** what it is (basis, context, owned paths, unresolved text),
    contains, and connects (with conditions in words).
  - **Evidence:** "Show source" fetches redacted excerpts, and a stale file
    offers "Refresh map".
  - **Edge:** the family's meaning and every member connection.
  - **Single relation:** from Find.

**`ContentView`:**
- The inspector routes the new selections.
- Find lists systems and connections (with sessions), and focuses the
  project.
- The sidebar's "Edit areas…" is hidden. "Refresh map" refreshes the systems map
  and the legacy graph, which task scoping still uses until SM12.

**`atlas.xcodeproj`:** registers the two new files.

## Checks

| Check | Result |
| --- | --- |
| Full Core `swift test` | 195 passed (196 after the repairs) |
| `scripts/test_architecture_map.sh` (new, in `verify.sh`) | PASS |
| `scripts/test_inspection_coordinator.sh` | PASS. The SM05 assertion that only the focused project is read is updated: every project is read, the focused one first |
| `test_graph_shell`, `test_layout_workspace`, `test_session_inspector`, `test_workspace_recovery` | PASS |
| Private Debug build (`build/SM08/DerivedData`, log `build/SM08/native-build.log`) | `BUILD SUCCEEDED`; `codesign --verify --deep --strict` OK. Not launched |

The new controller test covers, with real FastAPI and Atlas publications:
- the six-card initial overview in its default context;
- enter, Back and lens;
- packing order with collapsed and unmapped projects as header-only;
- a card hit becoming its entity's selection, and empty space hitting nothing;
- Find across projects, including relation labels;
- `reveal` entering backend for frontend-build;
- a failing engine keeping the previous scene and reporting the error, which a
  later layout clears;
- navigation surviving an unchanged publication, and a removed project being
  forgotten.

Sessions: the map controller has no access to sessions, providers or task scope,
so navigation cannot stop or interrupt them. Live-session continuity under real
navigation is part of the user's acceptance pass.

## Review

One light fresh review of `d458755` found no blockers and no crash,
session-safety or ownership defects. It found three majors, all repaired:
1. **The outline couldn't be scrolled.** It was an overlay inside the canvas's
   scroll and pinch monitor. It is now laid out beside the canvas, outside the
   gesture surface.
2. **Automatic fitting after navigation was cancelled or fitted the old scene.**
   - Cause: the selection change from entering cleared auto-fit, and header
     actions fitted the stale scene at once.
   - Repair: navigation (enter, Back, breadcrumbs, context, and `reveal` when it
     enters) sets a pending fit. The selection handler keeps it, the next scene
     to arrive is fitted, and any user pan or zoom cancels it.
3. **Main-actor work grew with publication size on every store change.** At
   41k entities the review measured the outline at 162 ms and Find at 145 ms per
   evaluation. Repairs:
   - Outline rows and their selection targets are built off the main actor with
     each layout (`ArchitectureMapController.outlineRows`), from the scene just
     computed.
   - Find runs once per query.
   - The inspector's content is computed once per publication, request, scene
     and selection, off the main actor.
   - Edge members carry their source and target names, so no scan of every
     relation is needed.
   - Laid-out scenes carry node-frame and node→entity maps for the canvas.

Minor findings also fixed:
- `retain` bumps the layout token, so a removed project's in-flight layout is
  dropped.
- Edges touching the selected entity highlight from either end.
- New Task pre-fills the project for map selections (`TaskCreationContext`).

New tests:
- the controller test checks outline rows and targets;
- Core `mapSelectionsPrefillNewTasks`.

**Confirmation** (`44e22be`): **PASS, no new majors.** The reviewer traced the
chevron, header Back and Find→reveal sequences, and each now fits the scene that
arrives. The probe rerun at 41k entities:
- the outline takes 78 ms and inspector details 13 ms, both off the main actor;
- Find takes 144 ms per keystroke for a broad query and 42 ms for a narrow one,
  now once per keystroke;
- fixture-sized publications (29–170 entities) take negligible time.

One minor was applied afterwards: the inspector's task checks for cancellation
before assigning, so a slower stale result can't replace a newer one.

These remain minor:
- `fitPending` can stay armed when navigation produces no new scene, until the
  user pans or presses Fit.
- Find results don't refresh while the sheet is open.
- Find's broad-query cost at the protocol's size limits belongs to SM17.

After the repairs:
- Core 196.
- The controller and coordinator suites pass.
- The Debug build succeeds, and `codesign --verify --deep --strict` is OK.

## User acceptance (pending)

These are recorded as pending until the user performs them:
- readable text at 1:1, click targets, trackpad and mouse behavior, framing;
- deselection, Escape, input ownership;
- outline keyboard and VoiceOver access;
- the 1120×720 minimum window;
- two live sessions surviving map navigation.

## Limits

- Zoom-into with hysteresis is not implemented. Disclosure is by chevron,
  double-click and Return.
- Agent cards still sit in a lane beside the projects; SM09 anchors them to the
  owning entity.
- The legacy graph inspector, area task scoping and the area editor code remain
  until SM12/SM13; the map no longer opens them.
- Very large scenes rely on SM07's caps (500 cards) and visibility culling. No
  performance trace was run (SM17).
