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
- **JIT:** the helper carries the `allow-jit` entitlement, and only the helper.
  - A first measurement on a sparse fixture suggested it was unnecessary. The
    review's density sweep overturned that.
  - Its memory cost is real (below). It is bounded by recycling the helper above
    768 MiB and by an idle shutdown after 60 s.

Evidence: the [SM02 handoff](SM02_LAYOUT_HELPER_HANDOFF.md). Raw numbers are in
`build/SM02/`:
- `bench-embedded.json`: the embedded production helper, fixtures.
- `bench-nojit.json`: an otherwise identical helper without JIT.
- `curve-jit.json` and `curve-nojit.json`: latency and peak RSS by size, from the
  committed `atlas-layout-bench curve` mode. The copies had the same code and
  signing as production, with and without the entitlement, but still carried the
  toolchain rpaths the build phase strips.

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

## Measurements

Embedded production helper (hardened runtime, `allow-jit`), Apple Silicon, macOS
27.0.1. Latencies are client round trips, 30 warm runs per scene.

| Scene | Direction | Nodes/edges | p50 ms | p95 ms | p50 ms without JIT | p95 ms without JIT |
| --- | --- | --- | --- | --- | --- | --- |
| fastapi-overview | down | 6/5 | 3.1 | 8.3 | 19.1 | 22.8 |
| fastapi-backend-focus | right | 8/9 | 3.3 | 6.6 | 23.1 | 25.9 |
| synthetic-30-overview | right | 30/45 | 18.0 | 27.7 | 224.6 | 228.6 |
| synthetic-30-overview | down | 30/45 | 15.8 | 20.8 | 226.9 | 231.6 |
| synthetic-12-focus | right | 12/16 | 7.5 | 12.3 | 71.2 | 75.8 |

- **Cold start:** spawn, bundle hash check, ELK load and first layout: p50 81 ms,
  max 81 ms (5 runs).
- **Peak helper RSS:** 505 MiB with JIT for the fixtures (after the permutation
  runs), 65 MiB without.
- **Source of the columns:** both columns come from current source. The no-JIT
  copy is signed like production (hardened runtime, rpaths stripped) but without
  the entitlement. The pre-review run had measured 215.6 ms p95 for the 30-system
  scene.
- **Latency and peak RSS by size.** Random labelled overview scenes from the
  committed `curve` mode. Each run uses a fresh helper, so cold start (about
  80–120 ms) is included. Medians are of 6 runs (3 seeds × 2 directions).

| Nodes/edges | Time with JIT | Peak RSS with JIT | Time without JIT | Peak RSS without JIT |
| --- | --- | --- | --- | --- |
| 30/45 | 0.13 s | 129–160 MiB | 0.39 s | 60–61 MiB |
| 30/60 | 0.14 s | 161–184 MiB | 0.48 s | 61–62 MiB |
| 50/150 | 0.30 s | 286–314 MiB | 2.6 s | 70–76 MiB |
| 100/150 | 0.21 s | 214–221 MiB | 1.2 s | 65–67 MiB |
| 100/300 | 1.1 s | 350–417 MiB | 15.4 s | 85–100 MiB |
| 200/300 | 0.42 s | 306–308 MiB | 4.3 s | 78–86 MiB |
| 200/600 | 5.3 s | 728–887 MiB | over 60 s (deadline) | — |

Repeated dense layouts in one helper grow its heap further: the review measured
1.1–1.35 GiB after repeated 100/300 and 200/600 scenes.

**JIT: adopted.**
- The plan's rule was to adopt `com.apple.security.cs.allow-jit` if the 30-system
  scene's p95 without it exceeds 250 ms.
  - The sparse fixture measures 228.6 ms in `right` and 231.6 ms in `down`. An
    independent review rerun once reached 252.9 ms in `down`.
  - That is at the threshold, not clearly over it.
- Realistic density, however, is 0.4–0.5 s at 30 systems without JIT, 2.6 s at
  50/150 and 15 s at 100/300. That is past the 5 s deadline, so map refreshes
  would mostly have fallen back to native. With JIT the fixture's p95 is about
  21–28 ms, and scenes up to 100/300 lay out in about 1 s.
- **Cost: helper memory.** Peak RSS per layout is 350–417 MiB (0.34–0.41 GiB) at
  100/300 and 728–887 MiB (0.71–0.87 GiB) at 200/600. A reused heap grows to about
  1.1–1.35 GiB (reviewer measurements). It is
  bounded three ways:
  1. The client **recycles** the helper after any reply, success or engine error,
     whose peak RSS exceeds 768 MiB.
  2. An idle helper exits after 60 s.
  3. The helper restarts in about 80 ms.
- The entitlement is on the helper only, which runs nothing but the hash-pinned
  bundle on generated IDs and bins. This is the project's first `.entitlements`
  file: `Helpers/AtlasLayout/atlas-layout.entitlements`.
- **Expected fallback range:** dense scenes from about 200 nodes/600 edges exceed
  the 5 s deadline even with JIT. Scenes with ≥ 500 nodes get 15 s. Past that, the
  native engine lays the scene out.
- **The tradeoff is the user's to override:** a transient helper heap of up to
  about 0.87 GiB per dense layout, in exchange for faster maps. The measured
  speedup is about 3–6× at 30–100 nodes (cold start included), about 6–14× warm on the
  fixtures at p50 (3–11× at p95), and 9–15× on dense 50/150–100/300 scenes.

## Determinism

- **Canonical input:** 20 random permutations of every fixture through the
  canonicalizer gave **one** geometry per fixture, byte-identical across repeats,
  across host instances and across helper processes.
- **Uncanonicalized input:** fed to ELK directly, the permutations gave 4, 7, 21,
  16 and 21 distinct geometries. **ELK is sensitive to input order**, so the
  canonicalizer is mandatory.

## ELK compared with the native reference (fixtures)

| Scene | Engine | Extent | Fits 1100×650 | Crossings | Segments through cards | Labels > 16 pt from route |
| --- | --- | --- | --- | --- | --- | --- |
| fastapi-overview (down) | ELK | 595.5 × 628 | **yes** | 0 | 0 | 0 |
| fastapi-overview (down) | native | 564 × 784 | no | 0 | 0 | 0 |
| fastapi-backend-focus | ELK | 1796 × 468 | no | 0 | 0 | 0 |
| fastapi-backend-focus | native | 1944 × 480 | no | 0 | 0 | 0 |
| synthetic-30-overview (right) | ELK | 4082 × 1939.5 | no | 22 | 0 | 0 |
| synthetic-30-overview (right) | native | 1768 × 3984 | no | 3 | 2 | 18 |
| synthetic-30-overview (down) | ELK | 4163.5 × 2836 | no | 22 | 0 | 0 |
| synthetic-30-overview (down) | native | 5832 × 1532 | no | 3 | 2 | 19 |
| synthetic-12-focus | ELK | 2712 × 742 | no | 1 | 0 | 0 |
| synthetic-12-focus | native | 2328 × 698 | no | 25 | 10 | 2 |

Both engines pass the validator, and neither has label collisions.
- **Native:** it routes straight through other cards and strands labels in its
  fallback lane. Its low crossing count comes from overlapping collinear channels.
- **ELK:** after the route repair and gates, an accepted ELK layout has orthogonal
  routes only, crosses no card and keeps every label within 48 pt of its route.
  Earlier ELK output that violated this (diagonals through cards, far-off self-loop
  labels) is now refused and laid out natively.
- **Overview corpora:** 60 SM01-style and 92 mixed overview scenes, in both
  directions, were all accepted.
- **Known `down` quirk:** a compound group with many connected ports also grows on
  its non-port axis. For example, 24 north ports with one S child gives 400×168 in
  `right` but 400×392 in `down`. ELK applies the PORTS constraint and the minimum in
  different frames; the transposed minimum is still required for validity. The
  layout is valid and only roomier. It is recorded for SM08.

## Deviations from the SM02 text, with reasons

1. **Overviews lay out `down`.** The SM02 option list named `RIGHT`.
   - In `right`, every label layer adds the label's *width* to the scene width. The
     labelled FastAPI overview cannot fit 1100 pt wide at a readable spacing: 1224
     at layer spacing 48, 1192 at 40, 1108 even at 16.
   - In `down`, labels add only their 18 pt height, and the scene is 595.5 × 628.
   - SM07's projection should choose `down` for overviews. Focus scenes remain free
     to use either direction.
2. **Layer spacing 40 instead of 48.** At 48 the `down` overview is 660 tall, over
   the 650 limit.
3. **Fixture label bins now match measured 12 pt SF text** (4 pt inset):
   - L80: "routes /api" (59.8 pt) and "routes /".
   - L120: `DATABASE_URL` (90.8 pt) and `SMTP_HOST` (72.6 pt).
   - L160: `PLAYWRIGHT_BASE_URL` (144.7 pt).
4. **JIT adopted:** a deliberate reading of the rule above, against realistic scene
   densities.
5. **Helper protocol:** two NDJSON lines per request (header plus canonical JSON);
   the reply is a status line, plus the canonical geometry on success.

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
