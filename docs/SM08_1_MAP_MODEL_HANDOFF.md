# SM08.1 — Map presentation model — October 13, 2026

Result: AtlasCore holds the presentation model the redesigned map renders. It
covers:
- honest states;
- scene navigation;
- laid-out geometry cached by view key, with the layout helper falling back to
  native layout;
- project packing and hit testing;
- Find, and inspector details for entities and edges.

It is pure and unit-tested. SM08.2 builds the native views on it. The app is not
changed yet.

Ticket: [execution plan §SM08](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md), split here into
SM08.1 (model) and SM08.2 (views), each with its own light review.

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**`Core/Sources/AtlasCore/ArchitectureMap.swift`:**
- **`ArchitectureMapStatus`:** the states table of plan §3.4, from the read
  (job state, tier being analyzed, reason), the shown publication and any read
  error:
  - loading;
  - unavailable, with a reason and Retry;
  - "Structure ready. Mapping supported connections…";
  - updating;
  - "Source structure ready. Connections for this stack aren't mapped yet.";
  - complete;
  - "Map update didn't finish. Showing the previous map.", with Retry;
  - "Files changed while mapping. Showing the previous map.".

  Stale-proof and unresolved-destination copy are inspector-level
  (`unresolvedText`, and stale evidence in SM08.2).
- **`ArchitectureMapNavigation`:** the overview, then the focus scenes entered
  from it.
  - Back and Home.
  - A lens change keeps the path, while a context change returns to that
    context's overview.
  - `reconcile` drops scenes whose entity disappeared, and an unknown context.
  - It is presentation state only; scenes stay a pure function of the request.
- **`ArchitectureSceneLayouts`:** an actor that lays scenes out off the main
  actor through any `SceneLayoutEngine`; the app uses
  `FallbackSceneLayout.embedded`. Geometry is cached by view key (input digest
  plus engine identity) and revalidated against its input before reuse.
  - **Persisted:** only the primary engine's geometry, in the versioned document
    `architecture-geometry-v1/<project>.json`, never `graph-layout-v1.json`. It
    keeps the 64 most recent entries.
  - **Session only:** a native fallback layout is kept for the session, so a
    recovered helper is used again.
  - **Safety:** damaged documents are ignored, non-UUID project IDs never become
    file names, and `forget` removes a project.
- **`ArchitectureLaidOutScene`:** a scene plus validated geometry, with
  `fallback` set when the native engine was used. SM08 labels fallback layouts.
- **`ArchitectureMapPacking`:** project blocks stack vertically in the given
  order with the existing project gap, as `compactProjects` stacks groups.
  Each project keeps its own scene coordinates.
- **`ArchitectureSceneHitTesting`:** cards and ports first, then edge labels and
  routes within a tolerance, then focus groups.
- **`ArchitectureFind`:** entities by name, and relations by label or endpoint
  names. Case-insensitive; exact matches first, then prefixes, then substrings,
  with ties by title and ID. Bounded.
- **Inspector details** (`ArchitectureProjection.details`):
  - **Entity:** "what it is" (basis, context, owned paths, unresolved text),
    "contains" (bounded, with a total) and "connects" (each relation's text and
    conditions in words). Proof items carry path, lines and claim.
  - **Edge:** the family's meaning from plan §3.1, every member relation, and
    their proof.

## Checks

| Check | Result |
| --- | --- |
| New tests (`ArchitectureMapTests.swift`, 6) | Pass |
| Full Core `swift test` | 193 passed |

The tests cover:
- the states table, including messages and Retry;
- navigation enter, back, lens, context and reconcile;
- the layout cache:
  - one layout per view key, reused by a new session from the document;
  - a damaged document is ignored;
  - fallback geometry is never persisted;
  - path-safe file names;
- packing offsets, and hit tests on native FastAPI geometry (card centre, a
  route segment, empty space);
- Find ranking;
- details for the FastAPI backend (basis, children, the `DATABASE_URL`
  connection, proof) and the aggregated playwright→backend edge (two members
  with their labels), plus the scripted-build unresolved text.

## Limits

- No app changes yet. Selection cases, views, the inspector's evidence excerpts
  (SM05 `evidence`) and the outline list are SM08.2.
- Packing ignores the saved node positions of the legacy map, which SM08.2
  removes with dragging.
