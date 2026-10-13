# SM01 — scene-layout contract, fixtures and validator — October 12, 2026

Result: AtlasCore defines `SceneLayoutInput v1` / `SceneGeometry v1`, the
`SceneLayoutEngine` protocol, the version 1 size/label bin table, a validator,
canonical JSON plus digest, the fixture set, and a `NativeSceneLayout` reference
engine. This is pure Swift, with no helper, ELK, UI or projection. Ticket contract:
[execution plan §SM01](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: session metadata reports Claude Opus 5.5. The user's `/effort` output
reported high effort. This matches the plan's Claude Opus 5.5 / high tag. A
fresh independent Opus 5.5 / high review follows before integration.

## Source

- `Core/Sources/AtlasCore/SceneLayout.swift` holds the following:
  - Limits and enums.
  - `SceneBinTable` v1:
    - Cards: `S` 220×88, with `S-datastore` and `S-external` variants at the same size.
    - `M1`–`M4`: 280×(112 + 28·rows).
    - `M4+`: `M4` plus the 24 pt "+N more" footer.
    - Port node: `P` 160×40.
    - Ports: 8×8.
    - Group header 32, group padding 24.
    - Labels: `L80`/`L120`/`L160` × 18.
  - `SceneTypography` (13/11/12 pt; edge labels 12 pt).
  - Input and geometry types.
  - Canonicalization and canonical JSON (fixed key order, UTF-8 byte-order sort,
    `0.5` numbers printed exactly).
  - `sha256:` digest.
  - Strict decoders:
    - The byte cap is checked before parsing.
    - Array counts are checked before any element is decoded.
    - Unknown fields are rejected, and so are duplicate keys, including escaped
      spellings of the same key.
    - Missing fields, wrong types and unknown enum values produce specific errors
      that include the field path.
- `Core/Sources/AtlasCore/SceneValidator.swift`, input rules:
  - Count limits: nodes ≤ 2,000, edges ≤ 5,000, ports ≤ 10,000 (≤ 64 per node)
    and listed children ≤ 2,000.
  - IDs must be non-empty, at most 4,096 bytes and free of control characters.
  - IDs are unique across nodes, ports and edges. Uniqueness uses Swift String
    equality, so byte-distinct but canonically equivalent IDs are also rejected.
  - Kind/bin compatibility. Overview scenes are flat. Only groups have children,
    and a child has one parent.
  - Cards and port nodes carry at most `portCapacity` ports per side, at a 16 pt
    pitch (added after the repair review).
  - Cycle detection, and depth ≤ 2.
  - Edge endpoints and port ownership.
- `Core/Sources/AtlasCore/SceneValidator.swift`, geometry rules:
  - The view key matches the input digest and options.
  - Numbers are finite and on the 0.5 grid.
  - Each frame matches its bin size.
  - Everything lies inside the 16 pt boundary margin and within the 1,000,000 pt extent.
  - Ports sit on their owner's boundary band, on the declared side.
  - Groups contain their children. Siblings never overlap, and no two leaves overlap.
  - Edges have 1–8 sections of 2–256 points. Endpoints lie on the source and target
    frame or port.
  - A label exists exactly when the edge has a label bin, matches that bin's size
    and does not overlap any card or port node.
  - Canonical output is ≤ 4 MiB.
- `Core/Sources/AtlasCore/NativeSceneLayout.swift` is the reference engine:
  - It extends `GraphLayoutEngine`'s Kosaraju rank and shelf packing to bins,
    groups and ports.
  - Labelled containers get 176 pt channels.
  - Labels are placed at channel midpoints and step away from collisions.
    Unplaceable labels go to a lane below the scene.
  - Ancestor-port edges are routed inside the group.
  - `down` scenes are laid out transposed.
  - The engine validates its own output before returning it.
- `Core/Tests/AtlasCoreTests/Fixtures/SceneLayout/` contains the fixtures:
  - `fastapi-overview`: six default-context services and the SM03 oracle relations.
  - `fastapi-backend-focus`: app, api_router, frontend assets and
    settings/engine, plus boundary ports to proxy, db and mailpit.
  - `synthetic-30-overview`: cycles, a self-loop, shared edges and a disconnected pair.
  - `synthetic-12-focus`: a depth-2 nesting, an empty group, cross-hierarchy and
    labelled ancestor edges, and ports with and without sides.
  - 15 hostile files.
  - Group geometry, single-section routes, outline endpoints and port checks were
    added after review; see Review.
  - The 10,000-node, 1 MiB and 5 MiB cases are generated in tests rather than stored.
  - `Core/Package.swift` copies `Fixtures` as test resources.
- `Core/Tests/AtlasCoreTests/SceneLayoutTests.swift` (15 tests).
- `scripts/test_scene_canonical.{sh,swift}`: builds AtlasCore with `swiftc`. Two
  separate processes, with different permutation seeds and independent Swift hash
  seeds, must write byte-identical canonical input and geometry. The script is
  added to `scripts/verify.sh`.

Deliberate choices beyond the plan text:
- Explicit sizes are not accepted: cards and port nodes must name a bin, and
  groups are sized by their content. This holds the "bins are the only sizes"
  review focus.
- `NaN`/`Infinity` cannot occur in layout input, which has no coordinates. These
  hostile cases therefore target geometry: JSON `NaN` and `1e999` are malformed,
  and in-memory non-finite values are rejected.
- The "1 MiB label" case is tested three ways: in the `label_bin` field, as an
  unknown `label` text field, and as an ID. Each is rejected with a clipped
  diagnostic.

## Verification

Evidence is under `build/SM01/`.

- Before review: `swift test --package-path Core --filter SceneLayoutTests`, 15 tests, exit 0.
- Full Core run, exit 0: 144 tests, 143 passed plus 1 pre-existing archive-gated skip
  (15 of them new), log
  `build/SM01/core-swift-test.log`:
  `ATLAS_TEST_TMPDIR=$PWD/build/test-fixtures ATLAS_RUNTIME=$PWD/Runtime/target/debug/atlas-runtime swift test --package-path Core`.
  The existing `legacyRuntimeGroupingDoesNotImplyDeclaredRoleSupport` skipped
  because its archive environment variable was unset. That is pre-existing and
  unrelated.
- `bash scripts/test_scene_canonical.sh`, exit 0: 8 files identical across processes.
- Negative control: temporarily replaced edge sorting with Set-order iteration.
  The script then failed (exit 1). The source was restored and the check re-passed.
- Native reference extents: `fastapi-overview` 1104×376,
  `fastapi-backend-focus` 1944×480, `synthetic-12-focus` 2328×698,
  `synthetic-30-overview` 1768×3984. The 1100×650 fit is SM02's ELK gate, not a
  native requirement. In `synthetic-12-focus`, one ancestor-edge label
  (`e02-inside`) uses the fallback lane.

Not performed / not in scope: ELK helper, signing, the layout memo (SM02),
projection from facts (SM07), UI and app launch.

## Build

`xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug
-derivedDataPath build/SM01/DerivedData PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.sm01 build`
exited 0 (`build/SM01/native-build.log`). Then
`codesign --verify --deep --strict --all-architectures` passed on
`build/SM01/DerivedData/Build/Products/Debug/Atlas.app` (exit 0). App executable SHA256:
`9e5444d2acaff7aff093cdb2d31fe92a77cee5a9fda04ec457962abcd3961062`. The app was not launched.

## Review

The fresh independent review ran as an Opus 5.5 / high workflow with no
implementation context, over frozen `f8f4a4a`:
- 5 reviewers (contract, hostile input, determinism, geometry/ELK compatibility, engine).
- 2 adversarial verifiers per finding.
- 1 completeness critic.
- 48 agents in total. Each probed its own `git archive` export; the shared checkout
  was not touched.

Result: no blockers. Fourteen findings were confirmed and seven refuted, and the
critic added two minor findings. Every confirmed finding was repaired; none was waived:

- **Byte-exact identity** (three overlapping findings): references (children,
  edge endpoints, ports) and geometry node/port/edge IDs must repeat the input bytes
  exactly. Swift String lookup treats canonically equivalent spellings as equal, so
  this is checked separately. `ValidatedScene.node(_:)` and `portOwner(_:)` are
  byte-exact.
- **Deterministic unknown-field diagnostics:** the byte-order first unknown key is
  reported. Before the fix, the reported key varied by process.
- **UTF-8 only:** NUL bytes and invalid UTF-8 are rejected before decoding. The
  check runs in the shared decoder, so it covers input and geometry. UTF-16/32 input
  previously bypassed the duplicate-key scan.
- **Input size:** `validate(input)` enforces the 4 MiB cap on the canonical bytes
  and derives the digest from those same bytes. Previously an input that passed
  validation could still be rejected by the decoder.
- **Edge endpoints and sections:**
  - An end without a port must lie on the node outline (within 1 pt), not inside
    it. Before the fix, an end could sit on a child card.
  - v1 allows exactly one section per edge; neither engine emits more.
- **Group geometry is now part of the contract:**
  - Children keep `groupPadding` on all sides and `groupHeader` above them,
    with 0.5 pt of slack.
  - `minimumGroupSize` (48×80) is the size of an empty group.
  - SM02 must pass ELK padding to match: top 56, other sides 24.
- **Output size:** total points are bounded before any per-point work, and
  canonical serialization stops once it passes 4 MiB. Before the fix, a 205 MB
  string was built before being rejected.
- **Engine grid scaling:** `SceneGrid` stores large rectangles in 8,192 pt coarse
  cells. Before the fix, a 2,000-card nested group cost about 0.5 GB RSS; the same
  shape now runs in 0.37 s in the debug suite.
- **Ports (critic):** a port may not cover another card or another node's port,
  and may not leave its owner's group. Labels may not cover ports. The native
  engine inflates its obstacles by half a port. Ports of the same node may still
  touch, because more ports can be declared than fit on a small bin's side.
- **`cardBin` (critic):** any hidden child selects `M4+`.
- **Version fields (nit):** no change. JSON numbers equal to 1 (`1.0`, `1e0`) are the
  same value, and every other value is rejected.

Six regression tests cover the repairs; the suite is now 21 tests. Repaired checks:
- `swift test --filter SceneLayoutTests`: 21 passed.
- Full Core run: **150 tests (149 passed, 1 pre-existing skip)**, exit 0 (`build/SM01/core-swift-test-repair.log`),
  with the same unrelated skip as before.
- `scripts/test_scene_canonical.sh`: exit 0.
- Native Debug rebuild exit 0 (`build/SM01/native-build-repair.log`); strict
  codesign verify exit 0; app executable SHA256
  `5a88bdac7df94af900723903f91a3c53e65d0e69979df91ef30a3e70ee742a9e`.

### Repair review

A focused fresh review ran over `f8f4a4a..1b79e68`: two reviewers (repair
correctness; regressions and ELK compatibility, including a 400-scene elkjs 0.12
fuzz in Node), each finding checked by two adversarial verifiers. 14 agents in
total. No blockers and no refuted findings. All findings were addressed in
the next commit:

- **Input serialization cap (minor):** `validate(input)` serializes through a capped
  writer that stops just past 4 MiB. Before the fix, a validated in-process
  scene at the count and ID limits could build about 300 MB before being rejected.
  The regression test uses a smaller input (2,000 nodes with escaped-quote IDs,
  about 16 MB canonical). Its exact `4 MiB + 1` size assertion is what separates
  the fixed code from the old.
- **Many ports on one small side (minor, unhandled ELK case):**
  - Ports now have a 16 pt pitch and a per-side capacity for each bin
    (`SceneBinTable.portCapacity`; S carries 5 per short side and 13 per long side).
  - Input validation caps declared ports per side, and caps the total at the
    sum of capacities.
  - The native engine spills unsided ports to free sides, and groups grow to fit
    their ports.
  - Port overlap is now forbidden, including between ports of the same node; the
    earlier relaxation is removed.
- **Port-vs-port rule untested (minor):** added a case with two cards 10 pt apart
  whose band-legal ports overlap only each other.
- **Native port inflation untested (minor):** added
  `referenceEngineKeepsLabelsClearOfDensePorts`.
  - It runs 60 scenes with ports filled to capacity, plus 8 seeds pinned from a
    3,000-seed sweep, in which 43 seeds failed with the inflation removed.
  - Mutation check: with the inflation removed, the test fails (`Label of e13
    overlaps n5`); with it restored, the test passes.
- **Unreachable group-port containment check (nit):** removed. The 9 pt port band
  lies inside the 23.5 pt padding, which the comment records.
- **SM02 contract (nit):** the SM02 section of the plan now lists the geometry
  obligations: ELK padding 56/24, minimum group size, port pitch and capacity,
  one section per edge, outline endpoints and absolute coordinates.

The reviewer's ELK fuzz found that all 17 geometries it rejected came from scenes
with too many ports on one side. The capacity rule now rejects those scenes at input.

Final checks on the integrated source:
- `SceneLayoutTests`: 22 passed.
- Full Core run: **151 tests (150 passed, 1 pre-existing skip)**, exit 0 (`build/SM01/core-swift-test-repair2.log`).
  The same unrelated archive-gated skip applies.
- `scripts/test_scene_canonical.sh`: exit 0.
- Native Debug build exit 0 (`build/SM01/native-build-repair2.log`); strict
  codesign verify exit 0; app executable SHA256
  `5c653790e58541667ef24a8f5d263fb626268f20dd79090ebc0ac4cc41790315`.
- The app was not launched.

### Final delta review

A fresh no-context Opus 5.5 reviewer checked `1b79e68..3dbe1f9`. Verdict: **PASS**,
with no blocker or major defect. It checked the following with probes:
- 22/22 tests on an exported tree.
- A 400-seed capacity fuzz in both directions and both profiles.
- elkjs 0.12 with padding 56/24, `FIXED_SIDE` and the 16 pt capacity (no
  port overlap; every port within the band).
- Mutations disabling group growth and label inflation; both are caught.

Its one minor and two nit findings were addressed in the next commit:
- Added a same-node port-overlap case. A mutation restoring the old exemption now
  fails the test.
- Reworded `portPitch` and the SM02 line: capacity is computed at a 16 pt pitch,
  and ports must not overlap.
- Corrected the serialization-cap sentence above.

After these changes `SceneLayoutTests` passes 22/22 and
`scripts/test_scene_canonical.sh` exits 0. The only source change since the
151-test run and native build is a doc comment, so those results still stand.
