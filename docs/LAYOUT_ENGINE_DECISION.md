# Systems-map layout engine decision — October 12, 2026

**Decision: the map uses ELK, with the native reference engine as a per-scene
fallback.**
- **ELK:** elkjs 0.12.0 `layered`, hosted in JavaScriptCore by the separate signed
  `atlas-layout` helper, profile `elkjs-0.12.0+atlas-profile-2` (profile 1 plus
  the unconnected-card grid below, October 14).
- **Fallback:** `FallbackSceneLayout` lays out any scene ELK cannot handle validly
  with `NativeSceneLayout`, and the geometry's view key names the engine used.
- **Track record**, on two independent random generators plus the fixtures:
  - ELK lays out **every overview scene**: 60 of 60 SM01-generator scenes and 92 of
    92 mixed-generator scenes, labelled self-loops included.
  - It lays out about **81–85% of adversarial random focus scenes**: 58 of 68
    SM01-style and 249 of 308 mixed. Those scenes have dense group ports, nesting
    and cross-hierarchy edges.
  - The rest fail cleanly and fall back to native:
    - ELK 0.12 internal bugs: "Expected N hierarchical ports", and a null
      dereference tied to edges through group ports. Bounded option and edge-class
      sweeps found no fix.
    - A few refusals by the readability gates.
  - The hand-made FastAPI and synthetic focus fixtures all lay out.
- **JIT:** the helper, and only the helper, carries the `allow-jit` entitlement (below).

## Profile `atlas-profile-2`: unconnected cards as a grid

ELK's layered algorithm puts every node without edges in its first layer, so an
opened system whose children have no connections (any structure-only map) was
one tall column. In profile 2 a group's cards that no edge touches and that have
no ports are laid out by the conversion as one grid, and ELK sees the grid as a
single block in their place:
- **Order:** canonical child order, whatever order ELK is given.
- **Shape:** columns as wide as the widest card, 32 pt apart both ways, and the
  column count whose grid is nearest the 1.6 aspect ratio ELK packs the
  overview's components to.
- **Routes:** ELK routes around the block as around any node, and the existing
  checks still refuse a route through an unrelated card.
- **Corpus results:**
  - **The mixed corpus** is the one that exercises blocks: 138 of its 308
    focus scenes contain one. ELK lays out 248, against 249 before. The one
    change, seed 288 with a block of two cards, is refused for a
    cross-hierarchy elbow and falls back cleanly to native. The test now
    requires at least 248.
  - **The SM01 focus corpus** is unchanged at 58 of 68, but none of its scenes
    contains a block: their cards all carry edges or ports.
  - **An independent probe from the review** (676 focus scenes, 286 of them
    with blocks) found no overlaps, diagonals or routes through cards, and
    byte-identical output for shuffled input.

The native engine already packs unconnected components into shelves 1,600 pt
wide, so it needed no change. Cached geometry from profile 1 is not reused,
because the engine version is part of the cache key.

## Profile `atlas-profile-1`

- **ELK options:**
  - `layered`, `ORTHOGONAL`, `randomSeed=1`, `spacing.nodeNode=32`.
  - Layer spacing **40**.
  - `spacing.portPort=8`, giving the 16 pt port pitch.
  - `considerModelOrder.strategy=NODES_AND_EDGES`.
  - Center edge labels, `spacing.edgeLabel=4`.
  - `INCLUDE_CHILDREN` for focus scenes; `SEPARATE_CHILDREN` for flat overviews.
  - `json.shapeCoords=ROOT` and `json.edgeCoords=ROOT`.
- **Groups:**
  - `elk.padding=[top=56,left=24,bottom=24,right=24]` and
    `nodeSize.constraints=[MINIMUM_SIZE, PORTS]`.
  - The minimum is 48×80, or 16 pt per port plus one pitch on the port-carrying axis.
  - In ELK 0.12, the minimum of a group *with children* is applied in its rotated
    frame for `down`, so it is passed transposed there. Childless groups are not
    rotated.
- **Ports:**
  - `FIXED_SIDE`, with sides from `ValidatedScene.resolvedPortSides()`, shared
    with the native engine.
  - Group ports that no edge uses are **left out of the ELK graph and placed
    afterwards**, flush outside their side's outline as ELK places its own ports.
    - Placement uses the first gap at the 16 pt pitch, or else any non-overlapping
      gap (9 pt between centres).
    - The group's minimum reserves two pitches per deferred port, so a gap exists
      beside ELK's own evenly spread ports.
    - With these ports in the graph, ELK 0.12 crashed on 37 of 68 random focus
      scenes; without them, on 10.
- **What ELK sees:** only generated IDs, bin sizes and canonical order. Labels carry
  a fixed `"L"` text, because ELK's JSON importer drops labels without text. Label
  sizes come from bins only.
- **Route repair and readability gates.** These run in the helper and become
  `invalid-geometry` errors, which the fallback handles:
  - With `INCLUDE_CHILDREN`, ELK joins the pieces of a cross-hierarchy edge with a
    straight diagonal. Each diagonal becomes an orthogonal elbow that crosses no
    unrelated card. If no such elbow exists, the layout is refused.
  - Any segment through an unrelated card is refused.
  - ELK can strand a self-loop's label hundreds of points away. Such a label first
    moves beside its loop, to a spot clear of cards, ports and labels.
  - Any label still more than 48 pt from its own route is refused.
- **Output:** whitelisted fields only, exactly one section per edge, quantized to
  0.5 pt, translated to the 16 pt margin. The helper validates the output with
  SM01's validator, and the client validates it again.

## Why the profile is what it is

The benchmarks (SM02, October 12) are in the history of this file and in `build/SM02/`.

- **JIT.** Without it a 50-node, 150-edge overview took 2.6 s and a 100/300 one
  15 s, past the 5 s deadline; with it they take 0.3 s and 1.1 s. The cost is a
  helper heap of up to about 0.9 GiB for a dense layout, bounded by recycling the
  helper above 768 MiB and exiting after 60 s idle. The entitlement is on the
  helper only, which runs nothing but the hash-pinned bundle on generated IDs and
  bins. The tradeoff is the user's to override.
- **Overviews lay out `down`:** in `right` every label layer adds its width, and a
  labelled overview doesn't fit 1100 pt.
- **Layer spacing is 40,** not 48: at 48 that overview is 660 pt tall, over 650.
- **The canonicalizer is mandatory:** ELK is sensitive to input order (20
  permutations of a fixture gave up to 21 geometries without it, one with it).

## Fallback trigger

`FallbackSceneLayout` uses the native engine **for that scene** whenever:
- the helper is unavailable (no executable, or a bundle failing its SHA-256 check);
- the helper replies with any engine error: `layout-error` (for example ELK's
  hierarchical-port bug), `invalid-geometry` (route repair, readability gates or
  validation), `deadline` or `javascript-exception`;
- the helper crashes or is killed;
- the client rejects the returned geometry.

Invalid input is never retried; it is the caller's error. The next scene tries ELK
again; the client restarts a dead helper on demand.

SM08 must label a native layout honestly; `viewKey.engineID` is
`atlas.native-reference`.

If a new macOS or JavaScriptCore build (a changed `engine_environment`) makes the
SM02 suite fail, native becomes the default until ELK passes again.
