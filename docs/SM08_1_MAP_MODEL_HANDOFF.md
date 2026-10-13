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
  - not mapped yet, with "Map Project";
  - unavailable, with a reason and Retry;
  - "Structure ready. Mapping supported connections…";
  - updating;
  - "Source structure ready. Connections for this stack aren't mapped yet.";
  - complete;
  - "Map update didn't finish. Showing the previous map.", with Retry;
  - "Files changed while mapping. Showing the previous map.", with Retry once the
    runtime stops retrying;
  - could not refresh, showing the last map, with Retry.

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
| Full Core `swift test` | 193 passed (194 after the review repairs) |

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

## Review

One light fresh review of `f702385` found two majors, both repaired. It also ran
a crash sweep: 1,734 scenes with hit tests, details and `reconcile` on every one.
1. **Some states left the user with no action.**
   - Problems:
     - After the runtime gave up on a repository that kept changing, no Retry
       was offered.
     - Idle with no map read as loading forever.
     - A read error was hidden whenever an older map was shown.
   - Repairs:
     - `.repositoryChanging(retrying:)` offers Retry once retries are exhausted.
     - `.notMapped` ("This project hasn't been mapped yet.") offers "Map
       Project".
     - `.readFailed` shows the error with the last map, plus Retry.
     - Failure reasons are written in words, not runtime codes.
2. **The geometry cache key left out the engine environment.** The helper
   client's identity has an empty environment, so ELK geometry would be reused
   after a macOS or JavaScriptCore update. Repairs:
   - `SceneLayoutEnvironment.current` computes the helper's
     `jsc=<build>;os=<version>` string.
   - A cached entry is reused only when its own view key names the current
     engine ID and version, and an expected or session-observed environment.
     Anything else is laid out again.

Minor findings also fixed:
- `forget` bumps a per-project epoch, so a layout finishing afterwards is not
  saved.
- An unknown context reconciles to the initial overview.

**Confirmation** (`a51e19d`): **PASS, no new majors.**
- Every no-progress state offers an action.
- A changed environment lays the scene out again; the same environment reuses
  cached geometry.
- The built helper's `engine_environment` (`jsc=22625.1.29.11.28;os=Version 27.0.1
  (Build 26A434)`) exactly equals `SceneLayoutEnvironment.current`, including in a
  process that hasn't loaded JavaScriptCore (the framework-path fallback).
- `forget` during an in-flight layout no longer writes the document.

New test: `cachedGeometryIsReusedOnlyOnTheSameEngineEnvironment`. The status
test covers every action rule.

After the repairs: Core 194 passed.

## Limits

- No app changes yet. Selection cases, views, the inspector's evidence excerpts
  (SM05 `evidence`) and the outline list are SM08.2.
- Packing ignores the saved node positions of the legacy map, which SM08.2
  removes with dragging.
