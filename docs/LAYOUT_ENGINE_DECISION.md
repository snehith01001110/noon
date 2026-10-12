# Systems-map layout engine decision — October 12, 2026

**Decision: ELK stays the layout engine for Checkpoint A.** It is elkjs 0.12.0's
`layered` algorithm, hosted in JavaScriptCore by the separate `atlas-layout` helper,
profile `elkjs-0.12.0+atlas-profile-1`. ELK met every SM02 Pass item. The native
reference engine (`NativeSceneLayout`, SM01) stays as the test baseline and as the
fallback named below. Evidence: [SM02 handoff](SM02_LAYOUT_HELPER_HANDOFF.md); raw
measurements in `build/SM02/bench-nojit.json` and `bench-jit.json`.

## Profile `atlas-profile-1`

- **ELK options:**
  - `layered`, `ORTHOGONAL`, `randomSeed=1`, `spacing.nodeNode=32`.
  - Layer spacing **40**.
  - `considerModelOrder.strategy=NODES_AND_EDGES`.
  - Center edge labels, `spacing.edgeLabel=4`.
  - `INCLUDE_CHILDREN` for focus scenes; `SEPARATE_CHILDREN` for flat overviews.
  - `json.shapeCoords=ROOT` and `json.edgeCoords=ROOT`: every coordinate comes back
    absolute, so no container offsets are reassembled.
- **Groups:** `elk.padding=[top=56,left=24,bottom=24,right=24]`,
  `nodeSize.constraints=[MINIMUM_SIZE, PORTS]`, minimum 48×80, matching SM01's group
  contract.
- **Ports:** `FIXED_SIDE`. Sides come from `ValidatedScene.resolvedPortSides()`, the
  same assignment the native engine uses.
- **What ELK sees:** only generated IDs (`n3`, `p3.1`, `e7`, `l7`), bin sizes and
  canonical order. Labels carry a fixed `"L"` placeholder text, because ELK's JSON
  importer silently drops labels without text, which left every label at (0, 0).
  Label sizes come from the bins only.
- **Output:** whitelisted fields only; `$H` and other engine fields are ignored. It
  is quantized to 0.5 pt and translated to the 16 pt margin. The helper validates it
  with SM01's validator, and the client validates it again. Exactly one section per
  edge is accepted.

## Measurements

Apple Silicon, macOS 27.0.1. Latencies are client round trips (IPC plus client
validation), 30 warm runs per scene. The helper is signed with the hardened runtime.

| Scene | Direction | Nodes/edges | p50 ms (no JIT) | p95 ms (no JIT) | p50 ms (JIT) | p95 ms (JIT) |
| --- | --- | --- | --- | --- | --- | --- |
| fastapi-overview | down | 6/5 | 17.2 | 19.7 | 3.2 | 8.6 |
| fastapi-backend-focus | right | 8/9 | 21.9 | 25.1 | 3.2 | 6.7 |
| synthetic-30-overview | right | 30/45 | 210.2 | **215.6** | 18.7 | 24.7 |
| synthetic-12-focus | right | 12/16 | 67.0 | 69.8 | 7.8 | 10.8 |

- **Cold start:** spawn, bundle hash check, ELK load and first layout take p50
  83 ms, max 99 ms (5 cold starts). The first run on an uncached bundle took
  about 270 ms.
- **Peak helper RSS:** 64.6 MiB without JIT; **471.8 MiB** with JIT.

**JIT: not adopted.** The rule was to adopt `com.apple.security.cs.allow-jit` only if
the 30-system scene's p95 without it exceeds 250 ms. It is 215.6 ms. JIT is about 10×
faster, but it costs about 7× the memory, and it would be the project's first
entitlement. The helper therefore ships with **no entitlements**. Revisit the rule if
production overviews grow well past 30 systems. The latency cap is the 5 s (≥ 500
nodes: 15 s) deadline.

## Determinism

- **Canonical input:** 20 random permutations of every fixture through the
  canonicalizer gave **one** geometry per fixture, byte-identical across repeats,
  across separate host instances and across separate helper processes.
- **Uncanonicalized input:** feeding the same permutations to ELK *without*
  canonicalizing gave 4, 7, 21 and 16 distinct geometries for the four fixtures.
  **ELK is sensitive to input order.** This is the evidence the research lacked;
  the canonicalizer is mandatory.

## ELK compared with the native reference

| Scene | Engine | Extent | Fits 1100×650 | Crossings | Segments through cards | Label collisions | Labels > 16 pt from route | Time ms |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| fastapi-overview | ELK | 595.5 × 628 | **yes** | 0 | 0 | 0 | 0 | 17.2 |
| fastapi-overview | native | 564 × 784 | no | 0 | 0 | 0 | 0 | 0.1 |
| fastapi-backend-focus | ELK | 1796 × 468 | no | 0 | 0 | 0 | 0 | 21.9 |
| fastapi-backend-focus | native | 1944 × 480 | no | 0 | 0 | 0 | 0 | 0.1 |
| synthetic-30-overview | ELK | 4082 × 1939.5 | no | 22 | 0 | 0 | 0 | 210.2 |
| synthetic-30-overview | native | 1768 × 3984 | no | 3 | 2 | 0 | 18 | 0.3 |
| synthetic-12-focus | ELK | 2712 × 742 | no | 1 | 0 | 0 | 0 | 67.0 |
| synthetic-12-focus | native | 2328 × 698 | no | 25 | 10 | 0 | 2 | 0.1 |

Both engines pass the validator: no overlaps and no label on a card or port.
- **Native readability:** the native engine routes straight through other cards (up
  to 10 segments) and sends labels to a fallback lane far from their edges (18 of 37
  in the 30-system scene). Its low crossing count there comes from overlapping
  collinear channels, not clarity.
- **ELK readability:** ELK never routes through a card and keeps every label on its
  edge.
- **Extent:** only the FastAPI overview is required to fit 1100×650. The larger
  scenes open on an entry viewport with an outline (§3.4).

## Deviations from the SM02 text, with reasons

1. **Overviews lay out `down`; the FastAPI overview fixture is now `down`.**
   - In `right`, every label layer adds the label's *width* to the scene width. The
     FastAPI overview is three layers of 220/280/220 pt cards with an L160 and an
     L120 label layer between them. It cannot fit 1100 pt wide at a readable layer
     spacing: 1224 at 48, 1192 at 40, 1108 even at 16.
   - In `down`, labels add only their 18 pt height. The scene is 595.5 × 628.
   - The plan never fixed a direction. SM07's projection should choose `down` for
     overviews. An adaptive rule (try `right`, fall back to `down` when it does not
     fit) is possible later.
2. **Layer spacing 40 instead of 48.** At 48 the `down` overview is 660 tall, 10 pt
   over the 650 limit. 40 gives 628.
3. **Fixture label bins now match measured 12 pt SF text** (4 pt inset):
   - L80: "routes /api" (59.8 pt) and "routes /".
   - L120: `DATABASE_URL` (90.8 pt) and `SMTP_HOST` (72.6 pt).
   - L160: `PLAYWRIGHT_BASE_URL` (144.7 pt).
4. The helper takes requests as two NDJSON lines (header plus canonical JSON). It
   answers with a status line, followed by the canonical geometry line on success.
   Payloads stay unescaped, and the 4 MiB caps apply to the exact bytes the
   validator checks.

## Fallback trigger

The native reference engine replaces ELK for a scene in these cases. SM08 must label
that layout honestly:
- The helper is unavailable: no executable, or a bundle that fails its SHA-256 check.
- The helper reports an error or deadline for that scene, or its geometry fails
  client validation, twice in a row.
- A new macOS or JavaScriptCore build changes `engine_environment` and the SM02
  suite (`Helpers/AtlasLayout` tests plus the `LayoutHelperClient` tests) then
  fails. In that case native becomes the default until ELK passes again.

The native engine is valid but less readable (see the table). It is a fallback, not
an alternative default.
