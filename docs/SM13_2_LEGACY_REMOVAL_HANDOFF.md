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

- **Views:** `GraphAreaEditor` (area editing, file assignment, grouping reset
  and the role picker), with its "Edit Areas…" entry in the area inspector and
  an unused sheet in `ContentView`. Also the dead `CodeMapView` and
  `LiveCodeMapView`. The editor's other control, attaching or removing Swift
  compiler evidence, moved to the area inspector (see Kept).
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
- **Swift compiler evidence (G10-C).** Attaching an export (Attach export…) and
  removing one (Remove) moved from the area editor to the inspector's "Analysis
  coverage" section. They use the same bounded regular-file read, gated by the
  runtime's `project_graph_configuration` capability.
- **Graph methods.** `project.graph.configuration` and `project.graph.configure`
  are marked **deprecated for areas and roles** in PROTOCOL. The runtime still
  serves them, and advertises their capabilities, for one more release. The app
  uses only their `swift_semantic` edit.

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

One light fresh review of `dcf0306` found two majors and no data issues.

It confirmed:
- `graph-layout-v1.json` placements are kept exactly, through saves, resets,
  failed loads and project removal, and focus and viewports restore;
- replies from older runtimes still decode;
- no removed symbol is referenced anywhere, and the Xcode project has no
  dangling IDs;
- the determinism test is not vacuous: each run takes a new generation, 24
  layout inputs are compared, and the upgrade test runs against the preserved
  runtime.

1. **Compiler evidence.** The removed editor also held the only control for
   attaching or removing Swift compiler evidence (G10-C), and neither the
   handoff nor PROTOCOL said so.
   - Repair: the control moved to the area inspector's coverage section, behind
     a new `supportsCompilerEvidenceImport()`.
   - PROTOCOL now deprecates the configuration methods for areas and roles only.
2. **Docs.** `README.md` and `REPOSITORY_INDEXING_COVERAGE.md` still advertised
   editable areas. Both are reworded.

Minors:
- The determinism docstring's scope is corrected.
- `restoreAreaMembershipAfterEditing` stays: it is harmless, and its harness
  still exercises it.
- In the upgrade test, workspaces keep their absolute paths into the old data,
  as real upgrades do. Only the database copy is new.

After the repairs:
- Core 206.
- The Debug build succeeds.

**Confirmation** (`9d8da8d`): **PASS, no majors.** One minor remains: the
compiler-evidence control loads per project, not per runtime connection. After
a runtime restart, a stale revision produces one error before it reloads.
Reopening the inspector clears it.
