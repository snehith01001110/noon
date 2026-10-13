# SM13.2 — legacy removal, upgrade safety and determinism: handoff

**Result:** the legacy area editor, the declared-roles UI, regrouping, node
dragging and the dead map views are gone. Their data stays on disk, unread. A
preserved-copy upgrade and a cache wipe lose nothing. The same repository
content always publishes the same map, and a comment-only edit refreshes proof
without moving the diagram.

The user confirmed the removal on October 13, at SM13's start.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's
Opus 5.5 / high+ tag.

## Removed

- **Views:** `GraphAreaEditor` (area editing, file assignment and the role
  picker), with its "Edit Areas…" entry in the area inspector and an unused
  sheet in `ContentView`. Also the dead `CodeMapView` and `LiveCodeMapView`.
- **Declared roles:** the inspector's role display and role-based navigator
  icons. In Core, `GraphDeclaredRole`, `GraphRoleDeclaration`,
  `GraphArea.declaredRole`, `GraphConfiguration`, and the client's
  `supportsGraphConfiguration`/`supportsGraphDeclaredRoles` negotiation. Graph
  areas still decode when they carry `declared_role`, valid or not; it is
  ignored.
- **Regrouping:** `InspectionCoordinator.regroupGraph`.
- **Dragging and the old canvas layout:** `WorkspaceModel.moveNode`, `arrange`,
  `compactProjects`, `graphLayout`, `connectionRoutes`, and the layout rebuild
  on every graph. Also `WorkspaceCanvasModel` (routes, headers and hit testing
  for the retired canvas; nothing draws it since SM08.2). The area inspector
  loses only its "no clear route" note.
- **Searches confirm no remaining references** to any of these in `Atlas/`,
  `Core/` or `scripts/`.

## Kept

- **`graph-layout-v1.json`:** focus and per-scope viewports are still read and
  written. Area placements are kept exactly as loaded: never read, changed or
  pruned, including through Reset Layout. Reset replaces them only when the file
  failed to load.
- **The `graph_configuration` rows and declared roles** stay in the database.
- **The area navigator and inspector** (browsing source groups, files and
  relationships) are unchanged.
- **Graph methods.** `project.graph.configuration` and `project.graph.configure`
  are marked **deprecated** in PROTOCOL. The runtime still serves them, and
  advertises their capabilities, for one more release.

## Also changed

- The toolbar's "Refresh maps" now refreshes the systems maps too, like the
  project menu's "Refresh map".
- **Release docs:**
  - The checklist's dragging and "Arrange → Tidy projects" steps now say:
    dragging pans, systems never move, projects re-pack after removal, and the
    map refreshes after an edit.
  - The user guide and release status describe the systems map replacing the
    area map.

## Upgrade safety and determinism

`scripts/test_architecture_determinism.py` uses private runtimes and a
disposable fixture with Compose, two Dockerfiles, FastAPI and npm.

- **Same content, same map.** These runs publish identical `publication_id`s for
  both tiers: cold, warm, after an extraction-cache wipe, after a runtime
  restart, relocated (a clone at another path, as another project), and a
  repository with a different commit history to the same content.
  - The repository entity is named after the project's folder, so relocation
    keeps the folder name. A probe confirmed that a renamed folder changes only
    that entity's name, and no absolute path appears in a publication.
- **A comment-only edit moves proof, not the diagram.** Comments inserted at the
  top of `main.py`, `api.py` and `compose.yml` shift every citation, so the
  `publication_id` changes but the `semantic_revision` does not. The SM07
  projection harness then shows the layout input of every projected scene
  byte-identical: the overview and each card's focus, per context and lens.
  Layout is a pure function of that input (SM01/SM02), so geometry is unchanged.
- **Upgrade from an older runtime.**
  - **Old data:** the preserved pre-SM12 runtime (`build/SM12/atlas-runtime-pre-sm12`,
    from `24e1a53`) creates a project, a scoped draft and a scoped Shell session
    (workspace and baseline), and maps the project.
  - **New runtime on a copy of that data:** projects and drafts are identical.
    The session keeps its ID, baseline, branch, workspace, state, scope and exit
    code. The workspace is checked out at the baseline. The restored map has the
    same publication IDs, and a refresh reproduces them exactly.
  - **After an extraction-cache wipe:** the same IDs, with everything still
    kept.
  - **The preserved original:** its database is byte-identical afterwards.

## Checks

- **Core:** 206 (two declared-role tests replaced by one "not read" test).
- **App-model harnesses:** `test_layout_workspace` (rewritten around retained
  placements), `test_graph_shell` (the canvas fixtures removed with the canvas
  model, with the detail, rename, filter, evidence and refresh fixtures kept),
  `test_inspection_coordinator` and `test_session_inspector`.
- **Live suites:** the new `test_architecture_determinism` (3 tests).
- **Debug build:** succeeds; not launched.
- **`verify.sh`:** now includes the refresh, determinism and task-context
  suites, with the synthetic oracle facts through SM11. Result: **exit 0**, with no failures (`build/SM13/verify-sm13-2.log`). That run includes fmt, clippy, every Rust and live Python suite, the oracles, the layout helper, Core 206 against the embedded runtime and helper, every app-model harness and the Terminal suite.

## Limits

- **Folder names:** relocating a repository under a different folder name changes
  the repository entity's name, and with it the publication. This is by design:
  the project's name is an input.
- **Retired placements** stay in `graph-layout-v1.json` until a later release
  drops them.
- **User acceptance** (map behavior without dragging, Reset Layout, the
  inspector without "Edit Areas…") is pending.

## Review

REVIEW_PENDING
