# Systems-map layout engine decision — October 12, 2026

**Decision: the map uses ELK, with the native reference engine as a per-scene
fallback.**
- **ELK:** elkjs 0.12.0 `layered`, hosted in JavaScriptCore by the separate signed
  `atlas-layout` helper, profile `elkjs-0.12.0+atlas-profile-1`.
- **Fallback:** `FallbackSceneLayout` lays out any scene ELK cannot handle validly
  with `NativeSceneLayout`, and the geometry's view key names the engine used.
- **Track record:**
  - ELK lays out every overview scene tested.
  - It lays out 58 of 68 adversarial random focus scenes.
  - The other 10 hit an ELK 0.12 bug ("Expected N hierarchical ports"). The helper
    reports those as structured errors, and they fall back to native.
- **JIT:** the helper carries the `allow-jit` entitlement, and only the helper. A
  first measurement suggested it was unnecessary; the review's density sweep
  overturned that.

Evidence: the [SM02 handoff](SM02_LAYOUT_HELPER_HANDOFF.md). Raw numbers are in
`build/SM02/`:
- `bench-embedded.json`: the embedded production helper.
- `bench-nojit.json`: an otherwise identical helper without JIT.
- `curve-embedded.json`, `curve-nojit.json`, `curve-jit.json`: latency by size.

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
    afterwards**, on their side's outline at the pitch. With them, ELK 0.12
    crashed on 37 of 68 random focus scenes ("Expected N hierarchical ports" or a
    null dereference); without them, on 10.
- **What ELK sees:** only generated IDs, bin sizes and canonical order. Labels carry
  a fixed `"L"` text, because ELK's JSON importer drops labels without text. Label
  sizes come from bins only.
- **Route repair and readability gates.** These run in the helper and become
  `invalid-geometry` errors, which the fallback handles:
  - With `INCLUDE_CHILDREN`, ELK joins the pieces of a cross-hierarchy edge with a
    straight diagonal. Each diagonal becomes an orthogonal elbow that crosses no
    unrelated card. If no such elbow exists, the layout is refused.
  - Any segment through an unrelated card is refused.
  - Any label more than 48 pt from its own route is refused. ELK can strand
    self-loop labels hundreds of points away.
- **Output:** whitelisted fields only, exactly one section per edge, quantized to
  0.5 pt, translated to the 16 pt margin. The helper validates the output with
  SM01's validator, and the client validates it again.

## Measurements

Embedded production helper (hardened runtime, `allow-jit`), Apple Silicon, macOS
27.0.1. Latencies are client round trips, 30 warm runs per scene.

| Scene | Direction | Nodes/edges | p50 ms | p95 ms | p50 ms without JIT | p95 ms without JIT |
| --- | --- | --- | --- | --- | --- | --- |
| fastapi-overview | down | 6/5 | 3.2 | 8.4 | 17.2 | 19.7 |
| fastapi-backend-focus | right | 8/9 | 3.2 | 6.5 | 21.9 | 25.1 |
| synthetic-30-overview | right | 30/45 | 18.2 | 23.3 | 210.2 | 215.6 |
| synthetic-30-overview | down | 30/45 | 15.9 | 21.3 | — | — |
| synthetic-12-focus | right | 12/16 | 7.4 | 11.2 | 67.0 | 69.8 |

- **Cold start:** spawn, bundle hash check, ELK load and first layout: p50 81 ms,
  max 107 ms.
- **Peak helper RSS:** 502 MiB with JIT (after permutation runs), 65 MiB without.
- **Latency by size**, random labelled overview scenes, median of 3:

| Nodes/edges | With JIT | Without JIT |
| --- | --- | --- |
| 30/60 | 0.04 s | 0.5 s |
| 50/150 | 0.15 s | 2.4 s |
| 100/150 | 0.08 s | 1.1 s |
| 100/300 | 0.76 s | 13.6 s |
| 200/300 | 0.24 s | 4.1 s |
| 200/600 | 4.4 s | over 60 s |

**JIT: adopted.**
- The plan's rule was to adopt `com.apple.security.cs.allow-jit` if the 30-system
  scene's p95 without it exceeds 250 ms. The sparse fixture measured 215.6 ms.
  Realistic density, however, takes 0.4–0.6 s at 30 systems and 13.6 s at 100/300.
  The latter exceeds the 5 s deadline, so map refreshes would mostly have fallen
  back to native.
- With JIT, the fixture's p95 is 23 ms, and everything up to 100/300 lays out in
  under 1 s.
- **Cost:** a helper heap of several hundred MiB. It is bounded:
  - The client shuts an idle helper down after 60 s.
  - The helper restarts in about 80 ms.
  - The entitlement is on the helper only, which runs nothing but the hash-pinned
    bundle on generated IDs and bins.
- This is the project's first `.entitlements` file:
  `Helpers/AtlasLayout/atlas-layout.entitlements`.
- **Expected fallback range:** dense scenes beyond about 200 nodes/600 edges
  approach the 5 s deadline, and ≥ 500 nodes get 15 s. Past that, the native
  engine lays the scene out.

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
- **Overview corpus:** 60 random and dense overview scenes, in both directions,
  were all accepted.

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
