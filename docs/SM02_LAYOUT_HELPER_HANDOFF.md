# SM02 — layout helper: ELK in JavaScriptCore, embedding, measurements, decision — October 12, 2026

Result: a signed `atlas-layout` helper lays out the SM01 fixtures deterministically,
survives kill and restart without touching sessions, and is embedded and signed by
the app build. [The engine decision](LAYOUT_ENGINE_DECISION.md) keeps ELK, with the
native reference engine as the named fallback. Ticket:
[execution plan §SM02](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: session metadata reports Claude Opus 5.5, and `/effort` reported high. The user
reselected Opus 5.5 mid-ticket. This
matches the plan's Opus 5.5 / high tag. A fresh independent review follows before
integration.

## Source

### Helper package `Helpers/AtlasLayout`

SwiftPM, macOS 14, depends on `../../Core`.

- `ELKHost`:
  - Checks the bundle's SHA-256 against `LayoutHelperProtocol.bundleSHA256`
    *before* evaluating it.
  - Creates a JavaScriptCore context that exposes only `global`, a `console`
    bounded to 8 KiB per request on stderr, and `setTimeout`/`clearTimeout` backed by
    a FIFO queue. It deliberately leaves out `self`: with `self` defined, the bundle
    takes the web-worker path and fails.
  - Pumps timers until the layout promise settles. Exceptions, stalls and passed
    deadlines become coded errors.
- `ELKGraph`:
  - Builds the ELK graph from generated IDs and bins only. Edges sit in their
    shared placement container. Port sides come from the shared assignment.
    Options are in the decision memo.
  - Reads back only whitelisted fields, accepts exactly one section per edge, and
    quantizes and translates the result.
  - Validates with SM01's validator.
- `HelperServer`:
  - Reads two-line NDJSON requests and lays out on a worker thread.
  - Refuses a second in-flight request with `busy`.
  - Its **native watchdog thread** answers `deadline` and `_exit(75)`s when a
    layout overruns. JavaScript, even `for (;;) {}`, cannot block it.
  - Test hooks (`js-hang`, `process-hang`, `crash`) are honored only with
    `ATLAS_LAYOUT_TEST_HOOKS=1`.
- `atlas-layout --elk <path>` is the entry point; `atlas-layout-bench` is the
  measurement tool.

### AtlasCore additions

- `LayoutHelperProtocol` holds the wire headers with strict decoding, the engine ID
  and version, and the bundle hash.
- `LayoutHelperClient` (`SceneLayoutEngine`):
  - Finds the helper through `Bundle.main.url(forAuxiliaryExecutable:)` and
    `Resources/elk`, or the `ATLAS_LAYOUT_HELPER` / `ATLAS_LAYOUT_ELK` overrides.
  - Spawns it with `posix_spawn`: the PID is owned and reaped only with `waitpid`
    on that PID; only fds 0–2 are passed; signals start at their defaults;
    `F_SETNOSIGPIPE` is set on the write end.
  - Runs one request at a time on a serial queue, starts the helper lazily, and
    uses poll-based I/O against a deadline.
  - Deadlines are 5 s by default and 15 s for ≥ 500 nodes, plus a 0.5 s reply
    margin. The client caps the status line at 4 KiB and the geometry at 4 MiB.
  - On overrun or a protocol break it sends SIGTERM, then SIGKILL after 1 s, and
    restarts on the next request.
  - It re-validates every geometry against the request's input digest and checks
    the engine ID and version.
  - Exit diagnostics include the exit status and the stderr tail; the client waits
    up to 0.5 s for stderr to reach EOF.
- `ScenePlanning.swift`: `edgePlacements()` and `resolvedPortSides()` are now shared
  by both engines. The native engine was refactored onto them, and its output is
  byte-identical on every fixture. This was checked by comparing the canonical
  script's per-fixture outputs, written to separate directories before and after
  the refactor, with `diff -r`.

### Embedding and resources

- `scripts/build-layout-helper.sh` and a second `PBXShellScriptBuildPhase`
  ("Build and embed layout helper", output
  `$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/atlas-layout`). The script runs
  `swift build -c release --arch arm64` with Xcode's environment cleared, copies
  the binary next to the app executable, strips its build-machine rpaths, and runs
  `codesign --force --options runtime --entitlements
  Helpers/AtlasLayout/atlas-layout.entitlements` with the selected identity. The
  entitlement is `allow-jit` only; it was adopted after review (see below).
- `Atlas/Resources/elk/` holds `elk.bundled.js` (elkjs 0.12.0, unmodified,
  SHA-256 `1222e44f…07b3`) and `LICENSE.md` (EPL-2.0, from the npm package).
  `NOTICE.md` records the EPL-2.0 OR GPL-3.0-or-later license, the tarball URL and
  sha512 integrity, and the source repositories. The research fetch verified the
  tarball's npm sha512 before extracting the file. The folder is added to the
  target as a folder reference.
- `docs/RELEASE_PACKAGING.md` adds the verification steps for the third executable
  and the notice files.
- `scripts/verify.sh` builds and tests the helper and passes its paths to the Core
  suite.

### Deviations

These are recorded with reasons in the decision memo:
- Overview scenes lay out `down`, and the FastAPI overview fixture now does too.
- Layer spacing is 40, not 48.
- Fixture label bins are now matched to measured text.
- Labels carry a placeholder text.
- The plan's `../Core` path is `../../Core` from `Helpers/AtlasLayout`.

SM01 tests were made direction-agnostic: one mutation case had used a width equal to
the new honest bin.

## Verification

These are the pre-review results for `dbc859c`. The "Review and repairs" section
below supersedes them where they differ: JIT was adopted after review, and the
current counts are 16 helper tests and 161 Core tests (160 passed, 1 pre-existing skip).

Evidence is under `build/SM02/`.

### Helper suite

`swift test --package-path Helpers/AtlasLayout`: 9 tests, exit 0
(`helper-swift-test.log`). They cover:
- The bundle is refused when tampered with or missing.
- Only the shims exist in the JavaScript sandbox.
- JavaScript failures become structured errors.
- All fixtures lay out validly in both directions.
- The FastAPI overview is 595.5 × 628, within 1100 × 650.
- Focus scenes keep nested ports, labels, and self, cyclic and shared edges.
- Twenty permutations per fixture, and repeats on two host instances, are
  byte-identical.
- Output fields are whitelisted and section counts checked.
- No input ID reaches the ELK graph.

### Full Core suite

**157 tests: 156 passed and 1 pre-existing skip**, exit 0, with `ATLAS_RUNTIME`, `ATLAS_LAYOUT_HELPER` and
`ATLAS_LAYOUT_ELK` set. The archive-gated `legacyRuntimeGroupingDoesNotImplyDeclaredRoleSupport`
skip is pre-existing.

The new client tests:
- Layout runs in two separate helper processes give byte-identical results, and so
  do 20 permutations per fixture.
- Invalid input is rejected without spawning a helper. A missing executable is
  reported. A tampered bundle exits 66 with a SHA-256 diagnostic.
- **Containment:**
  - A JavaScript `for(;;)` gets a `deadline` reply within 3 s, and the helper exits.
  - A helper ignoring SIGTERM is SIGKILLed by the client within 4 s.
  - A crash reports `exit 70`.
  - An external SIGKILL mid-layout reports `signal 9`.
  - The next request restarts the helper with byte-identical output each time.
- Concurrent requests are serialized, and the raw protocol refuses a second
  in-flight request with `busy`.
- Strict protocol lines, and `Configuration.embedded` resolution.
- **Two live sessions** (`layoutHelperFailuresLeaveTwoLiveSessionsWorking`):
  - The real runtime owns two private PTY sessions. During and after each of the
    `js-hang`, `process-hang` and `crash` hooks and an external SIGKILL, both
    sessions accept resize and input and echo replies.
  - Afterwards stopping one leaves the other working, and the fixture repository
    is unchanged.

### Stability

The full Core suite was run 15 times in total:
- Run 1 failed once in the existing SM00 test
  `inspectionTimeoutPreservesTwoLiveSessionsAndRestartedHistory` ("Runtime
  disconnected"). That failure did not recur in the later 14 runs, nor in 3
  isolated runs.
- A plausible cause in the new tests was fixed:
  - The live test's SIGKILL used a 600 ms-deadline helper, which can exit, be
    reaped and have its PID reused under load.
  - SIGKILL tests now use 10–15 s deadlines, and every test kill first checks with
    `proc_pidpath` that the PID still runs the helper.
  - The client also stops treating a child it can no longer reap (`ECHILD`) as
    alive. Before, its reap loop could spin forever.
- Root cause not proven.
- One later run exposed a real diagnostics race: the exit was reported before the
  stderr tail drained. It was fixed with the bounded EOF wait. Six consecutive full
  runs then passed.

### Other checks

- `scripts/test_scene_canonical.sh`: exit 0. Native output is byte-identical before
  and after the shared-planning refactor.
- **Measurements, JIT and comparison** (`atlas-layout-bench`, 30 warm runs):
  - Cold start p50 83 ms; peak RSS 64.6 MiB.
  - The 30-system scene's p95 is 215.6 ms without JIT, under the 250 ms rule, so
    no `allow-jit` entitlement was adopted at first. With JIT the p95 was 24.7 ms
    at 471.8 MiB RSS. This was **reversed after review**; see below.
  - Uncanonicalized permutations produce up to 21 distinct geometries; canonical
    permutations produce one.
  - Full tables are in the memo.
- **Packaged private Debug build:** `xcodebuild … -derivedDataPath build/SM02/DerivedData
  PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.sm02 build` exit 0 (`native-build.log`).
  - `Contents/MacOS/atlas-layout` is arm64 and signed with the hardened runtime (ad
    hoc in Debug). Before review it had no entitlements; it now carries `allow-jit`
    only.
  - `Contents/Resources/elk/` contains `elk.bundled.js` (SHA-256 matches), `LICENSE.md`
    and `NOTICE.md`.
  - `codesign --verify --deep --strict --all-architectures`: exit 0.
  - The containment and live-session tests also passed against the **embedded**
    helper and runtime (`embedded-helper-tests.log`).
  - App executable SHA-256 `4d4bc6b8…7728`; helper `cada60f9…7c99`.
  - The app was not launched.

Not performed / not in scope:
- Developer ID signing and notarization of the helper. That is the release
  candidate's job; the packaging doc covers it.
- Projection and UI (SM07/SM08).
- Using the fallback engine (SM08).

## Review and repairs

A fresh no-context Opus 5.5 / high review workflow ran over frozen `dbc859c`:
- 5 reviewers (contract, lifecycle, security/packaging, ELK conversion, build).
- 2 adversarial verifiers per finding and a completeness critic.
- 52 agents in total. Each probed its own `git archive` export.

Confirmed findings:
- **Major:** ELK throws on valid focus scenes, 37 of 68 random/dense SM01 focus
  scenes, with readable messages "Expected N hierarchical ports" and a null
  dereference.
- **Major (critic):** ELK emits diagonal cross-hierarchy route segments, some
  through unrelated cards. The validator accepted them, and the memo claimed ELK
  never routes through a card.
- **Minor:**
  - groups squeezed their ports in `down`;
  - the JIT gate was measured only on a sparse `right` scene;
  - a helper dying while idle failed the next layout;
  - observers blocked during a layout;
  - the watchdog fired up to ~7% late;
  - ELK messages were lost;
  - self-loop labels could be stranded far from their loop;
  - latency rises steeply with density (100/300 took 13.6 s without JIT);
  - the packaging checklist omitted the helper's Developer ID, team and timestamp
    checks.
- **Nits:**
  - fds stayed inheritable before spawn, and a partial `pipe()` failure leaked;
  - deadlines used the wall clock;
  - the console bound counted characters, not bytes;
  - the NOTICE copyright line;
  - absolute toolchain rpaths in the helper;
  - wording in the memo and handoff.

Four candidate findings were refuted (process group, env overrides, two build-env
items).

Repairs (bounded investigation, two option sweeps, and new diagnoses from the readable
ELK messages):
- **Focus robustness:**
  - The ELK error text is now surfaced: `ELK internal error: <class>: <message>`.
  - Edge-class bisection showed the trigger is *unconnected* group ports beside
    cross-hierarchy edges. Option changes (model order off, FIXED_ORDER, edges at
    the root, `mergeHierarchyEdges` off) did not help. FREE ports avoided the crash
    but violated declared sides.
  - Unconnected group ports are now placed after layout. Failures went from 37/68
    to 10/68; the remaining 10 are ELK's hierarchical-port bug and go to the
    fallback.
- **Route repair and gates:**
  - Diagonals become elbows that cross no card, or the layout is refused.
  - Any segment through an unrelated card is refused.
  - Any label more than 48 pt from its route is refused.
  - Refusals use the `invalid-geometry` code; `invalid-scene` now means input only.
- **Group ports:**
  - `spacing.portPort=8`.
  - The group minimum is derived from its port counts.
  - ELK 0.12 applies a compound group's minimum in its rotated frame for `down`,
    so it is passed transposed there; childless groups are not rotated.
  - 36 ports now lay out in both directions.
- **`FallbackSceneLayout`** (AtlasCore) uses ELK and falls back to native per
  scene. It never retries invalid input. It reports reasons through `onFallback`,
  and `viewKey.engineID` names the engine used.
- **JIT adopted:**
  - The fixture's p95 was 215.6 ms, but realistic densities exceed the rule badly:
    0.5 s at 30/60, 13.6 s at 100/300.
  - The latency curve and reasons are in the memo.
  - `allow-jit` is on the helper only.
  - An idle helper exits after 60 s, which bounds its several-hundred-MiB heap.
- **Client:**
  - An exited idle helper is replaced before use, and the write is retried once
    on a fresh helper.
  - `helperProcessID` and `lastReply` read a lock-guarded mirror and never wait.
  - Pipes get close-on-exec immediately, and are all closed on a partial failure.
  - Deadlines use the monotonic `DispatchTime`.
  - The reply margin is 1 s.
- **Helper:**
  - The watchdog is a strict, zero-leeway timer, cancelled on finish.
  - Console output is bounded in bytes per argument.
- **Build:** the phase strips non-system rpaths and signs with the entitlement.
- **Docs:**
  - The packaging checklist requires the helper's Developer ID authority, team,
    hardened runtime, secure timestamp, exact entitlement and rpaths.
  - NOTICE quotes the bundle's own copyright lines ("Kiel University and others",
    2017 and 2021).
  - The memo was rewritten (corpus results, curve, corrected readability claims,
    deviation wording, per-scene fallback trigger), and the SM07 note was added.

### Post-repair checks (evidence under `build/SM02/`)

- **Helper suite** (`swift test --package-path Helpers/AtlasLayout`): **13 passed**
  (about 2 min, mostly the corpus test). New tests:
  - the SM01 random/dense corpora: overviews 60/60; focus 58/68, with every
    failure a structured ELK error;
  - deferred group ports beside cross-hierarchy edges, in both directions;
  - 36-port groups in both directions;
  - `synthetic-12-focus` in `down` has only orthogonal segments, none through cards.
- **Full Core suite**, with the helper signed exactly like production (hardened
  runtime plus `allow-jit`): **161 tests: 160 passed and 1 pre-existing skip**, exit 0, three consecutive runs
  (`core-repair-{1,2,3}.log`). New tests:
  - idle-death restart and idle shutdown;
  - the watchdog answers `deadline` within 3.4 s of a 3 s deadline;
  - observers never wait;
  - the fallback for engine failures, never for invalid input, and with no helper;
  - the fallback prefers the helper when it succeeds.
- **Private Debug app rebuilt** (`native-build.log`, exit 0):
  - `codesign --verify --deep --strict --all-architectures`: exit 0.
  - `atlas-layout` has the hardened runtime, exactly `allow-jit` as its
    entitlement, and only the `/usr/lib/swift` and `@loader_path` rpaths.
  - `atlas-runtime` has no entitlements.
  - The ELK bundle hash matches.
  - The 10 `LayoutHelperClientTests` passed against the **embedded** helper and
    runtime (`embedded-helper-tests.log`).
  - App executable SHA-256 `ac56e912…f33b`; helper `01566e79…c9e1`.
  - The app was not launched.
- **Benchmarks:**
  - `bench-embedded.json` (embedded JIT helper, 30 runs). The curve files were
    regenerated in the second repair round; see below.
  - FastAPI overview: 595.5 × 628, p95 8.4 ms.
  - 30-system overview p95: 23.3 ms (`right`), 21.3 ms (`down`).

## Second repair round

A fresh focused review of `dbc859c..45b4143` ran with 3 reviewers. The robustness
reviewer used its own 3,000-seed generator; the evidence reviewer re-ran the
curves. Each finding had 2 verifiers; 23 agents in total, with no refuted findings.

Confirmed findings:
- **Major:**
  - Deferred group ports failed with "no room" whenever ELK had already spread
    connected ports along the same side: 5.3% of the reviewer's focus scenes.
  - JIT memory was understated: 1.1–1.35 GiB when one helper reruns dense scenes.
- **Minor:**
  - Close-on-exec on the child pipe ends broke the helper when the host's fd 0 was
    closed (a regression from round one).
  - The memo overstated the track record. Overviews with labelled self-loops were
    refused, and ELK's null dereference still occurred.
  - `curve-nojit.json` was missing and its generator was not committed.
  - The rpath `awk` truncated paths containing spaces.
  - Compound groups in `down` inflate on their non-port axis.
- **Nits:**
  - An idle helper dying just before a request still failed that request.
  - The post-repair helper log was missing.
  - Deferred ports were offset differently from ELK's.

Repairs:
- **Deferred ports:**
  - The group minimum reserves two pitches per deferred port.
  - Placement falls back to any non-overlapping gap (9 pt between centres).
  - Ports sit flush outside the outline, as ELK places its own.
  - `deferredPortsFitBesideConnectedPortsOnTheSameSide` covers 2/1, 4/2 and 6/3
    childless, and 24/12 compound, on every side in both directions, and checks
    one offset per side.
- **Self-loop labels:** an outlying label moves beside its loop before the
  48 pt gate.
  `labelledSelfLoopsInOverviewsStayBesideTheirLoop` covers this, and both
  overview corpora now lay out fully.
- **Bounded third attempt on ELK's null dereference:**
  - An edge-class bisection showed removing edges through group ports fixes all
    34 cases.
  - Removing only their labels fixes none, and no option or edge-class change
    avoids it.
  - Recorded as an ELK 0.12 bug that falls back to native. The rule allows two
    attempts without progress, so the investigation stopped there.
- **Second independent corpus:** `elkHandlesAnIndependentMixedCorpusOrFailsCleanly`
  (SplitMix generator, 400 seeds, 1–6 nested groups, mixed port connectivity,
  self-loops):
  - Overviews 92/92; focus 249/308.
  - Focus failures: 34 null dereference, 18 hierarchical ports, 7 readability
    refusals.
  - Every accepted layout is orthogonal and card-free.
- **Client:**
  - Pipe ends move to fd ≥ 3 with `F_DUPFD_CLOEXEC`, so every dup2 onto 0–2 is
    real. Regression: `scripts/test_layout_helper_fd.sh` runs the client with
    fd 0 closed; added to `verify.sh`.
  - A reused helper that closes before any output is retried once on a fresh
    helper; layout has no side effects.
  - A helper is recycled after any reply whose peak RSS exceeds 768 MiB
    (`recycleResidentBytes`).
- **Build:** rpaths are parsed whole, so spaced paths work. Verified by deleting a
  real rpath, adding `/Applications/Xcode 27.app/...`, and running the script's
  loop.
- **Evidence:**
  - The `atlas-layout-bench curve` mode is committed and records latency and peak
    RSS per scene in a fresh helper.
  - `curve-jit.json` and `curve-nojit.json` were regenerated with copies signed
    like production.
  - The memo's memory and latency tables, track record, `down` quirk and the
    user-overridable JIT tradeoff were rewritten from them.

### Final checks (evidence under `build/SM02/`)

- **Helper suite:** **16 passed**, exit 0 (`helper-repair-test.log`; SM01-style
  focus 58/68 and mixed corpus as above).
- **Full Core suite:** with the helper signed like production, **161 tests (160 passed, 1
  pre-existing skip)** three times in a row (`core-repair2-{1,2,3}.log`). This includes the recycle check.
- **Other scripts:** `scripts/test_layout_helper_fd.sh` exit 0 (`closed-stdin.log`);
  `scripts/test_scene_canonical.sh` exit 0.
- **Private Debug app rebuilt:**
  - `native-build.log` exit 0; strict deep codesign exit 0.
  - `atlas-layout` has the hardened runtime, exactly `allow-jit`, and only the
    `/usr/lib/swift` and `@loader_path` rpaths.
  - The 10 embedded `LayoutHelperClientTests` passed (`embedded-helper-tests.log`).
  - App SHA-256 `021de397…ab08`; helper `798c9db7…da4f`.
  - The app was not launched.
- **Embedded bench** (`bench-embedded.json`):
  - FastAPI overview 595.5 × 628, p95 8.3 ms.
  - 30-system overview p95 27.7 ms (`right`), 20.8 ms (`down`).
  - Cold start p50 81 ms; peak RSS 505 MiB.

## Third repair round

A fresh delta review of `45b4143..e04b3f4` ran with 2 reviewers (code, evidence), 2
verifiers per finding, 20 agents in total. Every finding was confirmed (7 minor
or nit); there were no blockers or majors.

Repairs:
- **Reused-helper retry:**
  - The retry used a lifetime flag, so it could never fire for a reused helper.
  - It now uses per-exchange state (`receivedOutputThisExchange` and
    `completedExchanges`). Requests carrying a test hook are never retried,
    because they break the helper on purpose.
  - Test: SIGSTOP the reused helper, start a layout, SIGKILL the helper, and
    expect success on a new PID.
  - Mutation check: with the retry disabled, the test fails with "closed its
    output (signal 9)".
- **Recycling after failures:** every `serve` reply, including engine errors, now
  carries `max_rss_bytes`. A test-only `engine-failure` hook, gated like the other
  hooks, proves a failed reply recycles the helper.
- **Self-loop label relocation:**
  - Candidate spots now also avoid every other edge's route and try shifted
    positions; otherwise the scene is refused and falls back.
  - `strandedSelfLoopLabelsMoveBesideTheirLoopOrAreRefused` uses the review's
    stranded scenes and compares with raw ELK output.
  - Result: 3 stranded labels relocated clear of cards, ports and routes; 1 scene
    refused. The previous test never triggered relocation.
- **Evidence:**
  - `bench-nojit.json` was re-measured from current source, with a copy signed
    like production minus the entitlement. The 30-system fixture's p95 is
    228.6 ms (`right`) and 231.6 ms (`down`).
  - The speedup is now stated per size: 3–6× at 30–100 nodes, about 6–14× warm on the
    fixtures (p50; 3–11× at p95), 9–15× dense.
  - MiB to GiB conversions use 1024.
  - "N passed" now excludes the pre-existing skip, in the SM01 and SM02 handoffs,
    the worktable and the log.
  - The curve copies are noted to have kept toolchain rpaths (same code).

### Final checks (`build/SM02/`)

- **Helper suite:** 16 passed (`helper-final-test.log`); corpora as before.
- **Full Core suite:** three consecutive runs, each 161 tests: 160 passed and 1
  pre-existing skip (`core-final-{1,2,3}.log`).
- **Other scripts:** `scripts/test_layout_helper_fd.sh` and
  `scripts/test_scene_canonical.sh` exit 0.
- **Private Debug app rebuilt:**
  - exit 0; strict deep codesign exit 0;
  - helper entitlements exactly `allow-jit`; rpaths `/usr/lib/swift` and
    `@loader_path` only;
  - 10 embedded client tests passed (`embedded-helper-tests.log`);
  - app SHA-256 `f7db577e…6a3e`; helper `4eae00a0…20ba`;
  - not launched.

## Confirmation review and integration

A fresh no-context reviewer checked `6730146` (and the docs commit `1e2eb3a`).
Verdict: **PASS**, with no blocker, major or minor defects.
- Mutation check: with the retry disabled, the retry test fails.
- A 332-scene relocation sweep: 7 labels relocated, all clear of routes, labels,
  cards and ports; 1 scene refused.

Its four nits were fixed before integration:
- The warm speedup is now "about 6–14× at p50 (3–11× at p95)".
- The reused-heap figure is "1.1–1.35 GiB" throughout.
- The retry comment now covers a crash on this input: retried once, then reported.
- Relocated labels may no longer straddle a group outline. The stranded-label test
  adds the reviewer's `corpusRandomScene(171, focus: true)` case: 4 relocated,
  1 refused.

Final checks on the integrated source:
- Helper suite: 16 passed (`helper-final-test.log`).
- Private Debug app rebuilt: exit 0; strict deep codesign exit 0; helper
  entitlement exactly `allow-jit`. App SHA-256 `c0f508bc…cece5`, helper
  `1846653f…debeb`.
- **Full Core suite against the embedded helper and embedded runtime:** 161 tests,
  160 passed and 1 pre-existing skip (`core-final-embedded.log`).
- The app was not launched.

Model: Claude Opus 5.5 / high (session metadata; the user reselected Opus 5.5
mid-ticket). Matches the plan tag. All reviews ran in fresh no-context Opus
subagents.
