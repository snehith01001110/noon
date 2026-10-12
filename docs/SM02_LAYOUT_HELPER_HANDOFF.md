# SM02 — layout helper: ELK in JavaScriptCore, embedding, measurements, decision — October 12, 2026

Result: a signed `atlas-layout` helper lays out the SM01 fixtures deterministically,
survives kill and restart without touching sessions, and is embedded and signed by
the app build. [The engine decision](LAYOUT_ENGINE_DECISION.md) keeps ELK, with the
native reference engine as the named fallback. Ticket:
[execution plan §SM02](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: session metadata reports Claude Opus 5.5, and `/effort` reported high. This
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
  byte-identical on every fixture, checked with the canonical script.

### Embedding and resources

- `scripts/build-layout-helper.sh` and a second `PBXShellScriptBuildPhase`
  ("Build and embed layout helper", output
  `$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/atlas-layout`). The script runs
  `swift build -c release --arch arm64` with Xcode's environment cleared, copies
  the binary next to the app executable, and runs
  `codesign --force --options runtime` with the selected identity and no
  entitlements.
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

**157 passed**, exit 0, with `ATLAS_RUNTIME`, `ATLAS_LAYOUT_HELPER` and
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
    no `allow-jit` entitlement is adopted. With JIT the p95 was 24.7 ms at
    471.8 MiB RSS.
  - Uncanonicalized permutations produce up to 21 distinct geometries; canonical
    permutations produce one.
  - Full tables are in the memo.
- **Packaged private Debug build:** `xcodebuild … -derivedDataPath build/SM02/DerivedData
  PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.sm02 build` exit 0 (`native-build.log`).
  - `Contents/MacOS/atlas-layout` is arm64, signed with the hardened runtime (ad hoc
    in Debug) and has no entitlements.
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
