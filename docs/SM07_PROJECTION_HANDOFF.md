# SM07 — Projection model — October 13, 2026

Result: pure AtlasCore code (`ArchitectureProjection.swift`) turns a publication into
deterministic overview and focus scenes for the SM01 layout contract, an outline
that enumerates everything in scope, and an ownership index.
- The FastAPI default-context overview has exactly six cards and the oracle's six
  interaction edges.
- Every scene of five publications is valid layout input.
- 176 projected scenes are byte-identical across processes.

Ticket: [execution plan §SM07](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**`Core/Sources/AtlasCore/ArchitectureProjection.swift`:**
- **`ArchitectureSceneRequest`:**
  - Fields: a focus (nil for the overview), a context filter, and a lens:
    - `interaction`: routes, configured endpoints, calls, reads/writes,
      publish/receive and launches.
    - `dependency`: references, imports, builds, packages and starts-after.
  - `initialOverview` picks the one default context when there is exactly one.
- **Scope:** PROTOCOL "Context scope", as amended at SM07: with no context the
  scene is the whole repository (see Review).
- **Overview:**
  - **Cards:** one per top-level system (application, library, datastore,
    channel, external endpoint with no system above it). With none, the
    repository stands alone; a context with none is an empty scene.
  - **Previews:** up to four immediate children. They rank by registration or
    entry role first, then boundary interaction, then name and ID. The bin comes
    from the preview count, and hidden children give "+N more" (`M4+`). They are
    listed in `hidden`.
  - **Bins and markers:** a datastore or external endpoint without previews uses
    `S-datastore`/`S-external`. Ingress entities are markers on their card, not
    cards.
  - **Basis:** the kind and basis line, from the technology label, `detail` or
    adapter.
  - **Repeated names:** they get their context, parent or path, then an ID
    suffix.
  - **Layout:** direction `down` ([decision](LAYOUT_ENGINE_DECISION.md)).
- **Edges:**
  - **Aggregation:** relations of the lens between two cards aggregate by
    direction, family, protocol and exact conditions. Opposite directions,
    types and exclusive conditions are never merged.
  - **Members:** each edge lists all its member relation IDs.
  - **Accounting:** a relation inside one card, or reaching outside the scene, is
    counted in `internalRelations`.
  - **Labels:** text per family, for example the configured variable names or
    "routes <rule>". Several distinct labels are joined, with "+N" beyond two.
  - **Label bins:** from CoreText's width of 12 pt system text plus a 4 pt inset
    on each side. That inset is what puts `SMTP_HOST` (72.6 pt) in L120, as the
    decision's measured bins require.
  - **Style:** routes and configured endpoints are dashed; the rest are solid.
- **Focus:**
  - **Shape:** the focused entity is a group of its children's cards, as in the
    SM01 `fastapi-backend-focus` fixture.
  - **External entities:** each is a port node, mapped to its overview card,
    with a group port. The port is `west` when only incoming, else `east`.
  - **Crossing edges:** an outer labelled edge through the group port, plus an
    unlabelled enter or leave edge to the inner card.
  - **Registration:** `registers`/`serves` are drawn inside only.
  - **Other:** ingress markers sit on the group, breadcrumbs come from the
    ancestors, and direction is `right`.
- **Limits:** 500 cards, 32 boundary ports and 2,000 edges. The rest are listed
  in `omittedCards`/`omittedPorts`/`omittedEdges`, never dropped silently. Cards
  rank by degree when capped.
- **IDs:**
  - Card node IDs are entity IDs, so they trace directly.
  - Port and edge IDs are `port:`/`edge:` plus 24 hex characters of a
    length-framed SHA-256.
  - The layout input holds only these IDs and bins.
- **`ArchitectureScene.canonicalJSON()`:** the canonical bytes of the whole
  scene: request, cards, previews, markers, ports, edges with members and
  conditions, omissions and the input digest. No project UUID is included.
- **`ArchitectureOutline`:**
  - Each card's (or the focus's) full subtree with its incoming and outgoing
    relations and labels.
  - Then `unplaced`: everything else in scope, as the top of the remaining
    forest, so nothing hidden is unreachable.
- **`ArchitectureOwnershipIndex`:** path to owner by walking the path's prefixes
  over a precomputed map, the SM03 follow-up. It gives the same answer as
  `owner(of:)`.

**Fixtures (`Core/Tests/AtlasCoreTests/Fixtures/Architecture`):**
- `fastapi-default.full.json`, from the new
  `scripts/architecture_projection_fixtures.py`. It builds a valid publication
  from the oracle's expected facts with the SM03 Python reference, standing in
  for SM10/SM11 output until those adapters land.
- `atlas`, `ripgrep`, `taxonomy` and `excalidraw` structure publications. These
  are real runtime output from the SM06.3 branch, dumped by the oracle runner.

**`scripts/test_architecture_projection.{sh,swift}`:** projects every scene of
every fixture in two processes and diffs the bytes. `verify.sh` runs it and
`architecture_projection_fixtures.py --check`.

## Checks

| Check | Result |
| --- | --- |
| New tests (`ArchitectureProjectionTests.swift`, 9) | Pass |
| Full Core `swift test` | 182 passed |
| Cross-process check | 352 files (176 scenes) identical |
| Swift validator on the five fixtures | All valid |
| Fixture `--check` | Up to date |

The tests cover:
- **FastAPI overview:**
  - the six cards, `db` as `S-datastore`, proxy ports as markers, and backend's
    preview;
  - exactly the six oracle edges; playwright→backend aggregates two members
    with the label "PLAYWRIGHT_BASE_URL, VITE_API_URL", dashed;
  - members plus internal relations equal every lens relation in scope;
  - the dependency lens shows the four starts-after edges.
- **Backend focus:** ports proxy/playwright (west) and db/mailpit (east). Every
  edge at the group uses a port, and the group carries the `8000:8000` marker.
- **`app` focus:** six registration edges, with the private router keeping its
  `environment_equals` condition.
- **Determinism:** the same publication under another project UUID and
  generation gives identical bytes for every scene.
- **Validity:** every scene of all five publications (each context and lens, and
  every card's focus) passes `SceneValidator`, every card names an entity, and
  titles are unique.
- **Atlas overview:**
  - the Swift and Rust systems, with the Cargo binary as a preview of its
    package;
  - dependency edges atlas → AtlasCore and AtlasTerminal, AtlasTerminal → Core
    and SwiftTerm, and atlas-runtime → iso-code.
- **Outline:** it contains every in-scope entity exactly once, per context.
- **Ownership:** the index matches `owner(of:)` on every owned path, deeper
  files, sibling prefixes and unknown paths.
- **Scale:** 1,200 libraries cap at 500 cards with 700 listed, the input is
  valid, and the outline still holds all 1,201 entities.

## Review

One light fresh review of `dd0f84c` found no blockers and three majors, all
repaired. It confirmed:
- determinism, with no Dictionary or Set order in the output;
- the force unwraps are safe;
- scene limits and cycle safety;
- the FastAPI condition;
- ownership parity.

1. **Nested focus drew a sibling as the focus's own container.**
   - Cause: far ends mapped to their overview card. When that card was the
     focus's ancestor, it showed as an outside port.
   - Repair: a far end is shown as the child of its lowest common ancestor with
     the focus, falling back to its overview card.
2. **Out-of-scope relation ends vanished from the overview but showed in focus
   scenes.**
   - Repair: one rule for both. Such lens relations are not drawn and are listed
     in `externalRelations`, which is part of the canonical bytes. The outline
     lists every relation touching an in-scope entity.
3. **Scope and selection did not follow PROTOCOL's frozen rules.**
   - Repairs:
     - Scope now follows PROTOCOL: unhomed entities without occurrences are in
       every scene, and entities occurring only elsewhere are out.
     - Parents go through out-of-scope containers.
     - A focus with no context takes its home context, like SM05 `children`.
     - `ingress` is a system kind, so a parentless ingress gets a card; one under
       a system stays a marker.
     - The repository fallback applies in every context.
     - Previews rank `registers`/`serves`/`builds` targets of the system first,
       then boundary children (any family), then by ID, never by name.
   - **One deliberate deviation, recorded in [PROTOCOL.md](PROTOCOL.md):** with no
     context the scene is the whole repository.
     - The SM03 fallback, "the default context of the scene's deployment kind",
       was never defined.
     - Literally, it would leave a repository-wide overview with only unhomed,
       non-occurring entities, dropping every workspace member and Xcode target.
     - SM05 `children` follows the same amended rule, with a new Rust test
       (`no_scene_context_is_the_whole_repository`).

**Confirmation round 1** (`4b5e367`):
- **Confirmed fixed:** M1–M3 and the performance minors. Release timings:
  0.70 s for the wide case, down from 2.07 s; 0.24 s for the deep chain, down
  from 4.0 s. PROTOCOL and SM05 `children` agree.
- **One new major:** focus scenes built "inside" from in-scope children only,
  while the overview walks through out-of-scope containers.
  - A service bound to a package that occurs only in another context lost its
    relation in the focus scene.
  - Another valid shape gave a duplicate card/port ID.
- **Repair:**
  - "Inside" follows each member's scene-parent chain through out-of-scope
    containers, to the visible child on that path or to the focus.
  - Ports are never emitted for anything inside.
  - New test: `focusReachesDescendantsUnderOutOfScopeContainers`.

**Confirmation round 2** (`6e5baa3`): **PASS, no majors.**
- Both repros now give valid, consistent scenes.
- No probe produces invalid layout input.
- Release timings for the wide case: overview 0.70 s, focus 0.06 s, outline
  0.77 s. The deep case takes 0.24–0.27 s.

Minor findings also addressed:
- Label bins are measured only for the edges kept, with one font per scene.
- System ancestry is memoized.
- Entity IDs over 256 bytes get `scene-node:` hashed node IDs, so the layout input
  stays under 4 MiB.
- Derived IDs use prefixes that cannot be adapter names (`scene-edge:`,
  `scene-port:`).

New tests:
- nested focus siblings;
- out-of-scope ends listed in both scenes and the outline;
- the scope and selection rules (home context for focus, ingress card versus
  marker, PROTOCOL preview rank, repository fallback);
- long IDs.

After the repairs:
- Projection tests: 14.
- Full Core: 186 passed.
- Rust: 208 passed; clippy clean. The protocol suite passes.
- Cross-process: 392 files identical.

## Limits

- **Measurement:** label bins come from CoreText, which is deterministic per macOS
  build. The view key already includes the build.
- **Previews:** the "registration or entry role" ranking uses registers and
  serves participation and the application kind. Richer roles arrive with SM11.
- **Sizes:** focus scenes cap children at 500 cards. Layout cost at that size is
  SM08's concern, since the helper falls back to native.
- **No UI:** the app does not use the projection yet (SM08).
