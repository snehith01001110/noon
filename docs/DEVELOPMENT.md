# Atlas development and verification

## Toolchains and build

Install Xcode 27 with Swift 6, and Rust 1.88 or later with Cargo, rustfmt and
Clippy. SwiftTerm's shaders need Xcode's Metal toolchain:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Open `atlas.xcodeproj`, select **atlas → My Mac** and Run. Play builds the
checked-out branch with the shared scheme's Debug configuration. On this Mac,
ignored per-user workspace settings keep Xcode's derived data under
`build/XcodePlay/`. Xcode runs `scripts/build-runtime.sh` (a locked Rust build
for the selected architectures) and `scripts/build-layout-helper.sh`, embeds
`atlas-runtime` and `atlas-layout`, and signs the app locally.

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

Play (the shared **atlas** scheme) and **Noon (Release)** start Noon without the
debugger ("Debug executable" is off). Twice, on November 8 and December 23, Noon froze under it: idle
worker threads had been suspended and never resumed, and CoreAnimation waited for
one of them. Nothing in Noon suspends threads, and Xcode's `debugserver` was the only
program found attached that can; that it did so was not observed. To debug, use
Debug → Attach to Process → Noon. Turning "Debug executable" back on edits the shared
scheme: `scripts/land.sh` refuses while the main checkout has changes, and leaves a
Play folder that has any where it is.

Debug builds use the active architecture. Release builds target arm64 and
macOS 14.0 (Debug too; the runtime takes the same minimum), keep the hardened runtime and drop injected debugging
entitlements. Release Cargo profiles disable LLVM debug stripping to avoid
[misaligned proc-macro dylibs with Xcode 27](https://github.com/rust-lang/rust/issues/157750).
Signing identities stay in local settings, never in the repository. See
[release packaging](RELEASE_PACKAGING.md) for Developer ID signing and
notarization. The built app needs neither Cargo nor a separate ISO checkout.

`Core` is Foundation-only with no third-party dependencies. SwiftTerm 1.21.0
is vendored under `Terminal/vendor/SwiftTerm` with its license, upstream
hashes and a reversible macOS conceal-rendering patch.
`scripts/check_swiftterm_vendor.py` verifies it.

### Linux and SSH hosts (SH0–SH2)

The runtime also builds for Linux, the runtime Noon puts on an SSH host.
Install zig (`brew install zig`, or `pip install ziglang`) and
`cargo install --locked cargo-zigbuild`, then `rustup target add
x86_64-unknown-linux-musl aarch64-unknown-linux-musl` (and, to lint for the
Mac from Linux, `aarch64-apple-darwin`). `scripts/build-remote-runtime.sh`
builds both static runtimes, gzipped, with `manifest.json` (build id,
SHA-256, size) and `install.sh` into `build/remote` (or, run by Xcode's
"Build Noon's host runtimes" phase, the app's `Resources/remote`). Release
requires the tools when it is signed with an identity (the Developer ID
build `scripts/release/build.sh` makes); a Debug build or an ad hoc signed
Release build (the "Noon (Release)" scheme, below) without them, or whose host
build fails, warns and writes an empty manifest, so Play still builds. The build id is
`<version>-<build number>+<commit>[-dirty.<hash>]`, so a changed runtime
always installs a new helper on a host.

## Automated checks

`scripts/verify.sh` is the full regression. It runs formatting and Clippy,
the Atlas Rust tests, every Python runtime suite, the architecture
oracles, the layout helper tests, the Core and Terminal Swift tests and the
Swift harness scripts. The Terminal tests create AppKit windows. It runs in
tiers (P0.10), `scripts/verify.sh [static|fast|runtime|app|full|linux|remote]`:

- `static` (OG4): the static checks alone (generated files, file sizes,
  wording, spacing, `cargo fmt`), a few seconds; `scripts/land.sh` runs it
  on the tree it lands.
- `fast`: the static checks (vendored SwiftTerm, notices, architecture
  vectors and oracle shapes) and the Rust crate (fmt, Clippy, tests, the
  debug build); about a minute here. The hosted gate
  (`.github/workflows/fast.yml`) runs it on pull requests and by hand (not on
  pushes: the local gate runs before every merge),
  after `cargo fetch --locked` (the notices check reads the crates'
  sources offline).
- `runtime`: every Python runtime suite against the debug runtime, listed in
  `scripts/runtime_suites.txt` and run several at a time by
  `scripts/run_suites.py` (`ATLAS_SUITE_JOBS`, default the performance
  cores, at most 8); a suite marked `alone:` measures latency or load and
  runs by itself after the others. Each suite's output is in
  `build/suites/<name>.log`, a failed one's printed whole; every suite runs
  even after a failure. `--only a,b` runs some. One after another they took
  54 minutes (RC17).
- `linux` (SH0): the runtime as a host runs it, on Linux (in a container on
  a Mac, from `scripts/linux/Dockerfile`, with Docker, Podman or Apple's
  `container`): fmt, Clippy, tests and build, the suites listed in
  `scripts/linux/suites.txt` (those in `scripts/linux/skips.txt` can't pass
  there, each with its reason), and the static host runtime. The tier runs
  as an ordinary user so its read-only folder checks exercise file permissions.
  `scripts/linux/run.sh --container` selects the same setup on a Linux machine.
  Logs are in `build/Linux/`. `fast` also checks the Linux target when
  cargo-zigbuild is installed.
- `remote` (SH1–SH2): `test_listen.py` (a runtime that outlives its
  client) and `test_remote_host.py` (the helper installed and attached
  through real OpenSSH and a disposable sshd, `scripts/ssh_fixture.py`;
  needs `build/remote` and Linux as root with `openssh-server`. On a Mac,
  run the `remote` tier in the Linux image with `--user root`).
- `app`: the layout helper, the Core and Terminal Swift tests and the
  harness scripts, including `render_screens.sh --check` (below). The
  harnesses get AtlasCore and SwiftTerm from `scripts/harness_modules.sh`,
  compiled once per source, flags and compiler into
  `build/harness-modules/` (each harness compiled AtlasCore itself, 28 times
  a run); `ATLAS_HARNESS_MODULES=off` compiles in each harness as before.

**One scale (PL17).** Spacing, padding, corner radii and text sizes under
`Atlas/Views` come from `AtlasTheme.Space` (0, 1, 2, 4, 6, 8, 12, 16, 24, 32),
`.Radius` (0 panes, 4 controls and rows, 8 cards, sheets and popovers),
`.TextSize` (10, 11, 12, 13, 15, 20) and `.Glyph` (8, a symbol smaller than text).
`scripts/check_spacing.py` (in `fast`) refuses a bare number in `.padding(`,
`spacing:`, `cornerRadius:` and `.system(size:` there, except in the theme and the
map's drawing files (`WholeMap*.swift`, `MapAgentTokens.swift`,
`MapGroupLabels.swift`, `ArchitectureMapViews.swift`, `AgentPresenceViews.swift`,
`PulseClock.swift`),
a value that depends on the map's zoom (`scale`), a computed choice (a comparison
or `?:`) and a canvas path (`Path(roundedRect:…)`);
`--rewrite` replaces each with its nearest step (ties to the smaller).

**Seeing the screens (PL0).** `bash scripts/render_screens.sh [--out DIR]
[--only a,b] [--check]` draws each screen of the window off screen and writes
`DIR/<screen>-<width>x<height>.png` (the window at its 760 × 600 minimum, 1120 × 720 and 1360 × 850
points, drawn at 2×) or `DIR/<screen>.png` (a sheet or popover, at the size it
asks for), with `DIR/report.json` (each picture's time, how much is drawn,
and the requests the made-up data didn't answer). The default `DIR` is
`build/PL0/screens`. It links the objects of a private Debug build
(`$ATLAS_PRIVATE_BUILD`, else `build/PrivateDebug`, built when missing or
older than the sources) into `scripts/render_screens.swift`, which drives the
real store and views against a stand-in runtime
(`scripts/render_screens_runtime.py`) answering from the committed, made-up
`scripts/fixtures/screens/` (two projects, six tasks in each state, a
nine-file change; the project `noon` shows this repository's committed map).
Nothing is launched, put on screen or captured from the display: each view is
drawn into a bitmap (`cacheDisplay`). `--check` fails when a screen doesn't
draw, is blank or takes over 10 s; it doesn't judge taste. Open the pictures
with the Read tool. A new screen is a `Screen` in the driver; a request the
fixture doesn't answer is listed under `unanswered` in the report. The first
set is kept in `build/PL0/before/` for comparisons.
- `full` (the default): all three in that order, exactly the steps before
  the tiers; the release checkpoint's regression. Each step's duration is
  printed and appended to `build/verify-times.txt`. A `full` run that passes
  on a clean checkout is recorded in the main checkout's
  `build/verify-passed/<tree>` with its tools (`scripts/verify_fingerprint.sh`);
  `scripts/release/verify-run.sh` reuses it for a candidate with the identical
  tree and tools, so a regression run on `main` ahead of a release is the
  release's.
- `ssh-typing` (ST9): at a release checkpoint, run on the Mac alongside
  `linux`. It builds the static Linux helper and measures off-screen terminal
  typing on a disposable Linux host. It records the report at
  `build/SSH-Typing/measure.json` and returns a failing status if a bar is
  missed. The four bar rows run by default. Select a diagnostic row with
  `--only`, and pass `--helper` to measure a specific helper from that checkpoint.
- `soak` (SK1, opt-in, never part of `full`; by hand or nightly): the release
  runtime on a synthetic project (TypeScript, Python and Go importing their
  neighbours), with stand-in agents writing, committing and switching
  branches while the app's polling runs (`scripts/soak.py`). Two profiles:
  `realistic` (20,000 files, 3 agents, 15 minutes: what the first users run,
  and the gate a release candidate must pass) and `--profile stress`
  (100,000 files, 8 agents, 30 minutes: reported in the release's issue, not
  required). It checks:
  - a new file reaching its task's overlay within 5 s, at p95 for the
    slowest task (the 3 s delta cap, the 1 s poll, the apply), and none
    still missing after 60 s;
  - the requests' latencies;
  - the runtime's and the code graph indexer's memory staying flat, the
    indexer never restarting, and the code graph never failing;
  - forecasts following the changes;
  - every overlay converging to its worktree within 60 s of the writers
    stopping.

  The report, samples and the runtime's log go to `build/Soak/<run>/`. A busy
  Mac makes latencies worse: a load average above the cores marks the report
  `inconclusive_load` (the exit status still says pass or fail; rerun on a
  quiet Mac before trusting a failure).
- `agents` (AG-R1, opt-in, never part of `full`): real Claude Code and Codex
  started through the runtime as the app starts them, on your own login (a
  few cents a run), in disposable repositories with private app data
  (`scripts/test_real_agents.py`, `ATLAS_REAL_AGENTS=1`). It answers their
  trust and update dialogs by typing, and checks:
  - the states Noon reports, and the hook and watcher activity;
  - Stop ending the agent and a command it left in the background;
  - Resume continuing the conversation into a next prompt.

  Transcripts, states and activity go to `build/Agents/<run>/`
  (`ATLAS_AGENTS_LOG`). Run it on every candidate, and after an agent update.

  Typing is kept from changing the machine:
  - Codex starts through a wrapper whose PATH begins with refusing stand-ins
    for `npm`, `bun`, `pnpm`, `yarn` and `brew` (an early version's stray
    Enter accepted Codex's "Update now"); a test fails if any was called. A
    Codex from its standalone installer updates through `curl`, which only the
    rules below stop;
  - update offers get Esc;
  - a prompt is typed only on a quiet screen with no dialog footer, and Enter
    only once the text shows;
  - permission dialogs are answered only for the test's own file or command.

  What it leaves in your agents' settings, as tasks in the app do:
  - Claude's `~/.claude.json` gains a trusted entry per task workspace;
  - Codex's `config.toml` a trusted project per test repository;
  - both keep the prompts in their history.

  **Noon's Codex hooks are the same for every runtime build from AG-R4a on**
  (the command is `"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event`, the
  program in the task's environment), so trusting them once, in Play or this
  tier, covers the other. Builds before AG-R4a, the installed Noon.app until a
  release has it, name their own path in the same hook slots: switching
  between one of them and a newer build asks to review the hooks each time.

  **The collision scenario** (AC0, the agents' coordination sprint):
  `test_two_agents_edit_one_file` starts two tasks within 5 s that change
  one function in `shared.py` two ways, waits for both to reach Review,
  records `project.coordination.read`, commits each through the Git panel's
  methods and merges A, then B. `--pairing claude-codex` (default),
  `claude-claude` or `codex-codex`. It records each task's token counts in
  `tokens.json`: Claude's from its transcript's `message.usage` only;
  Codex's from a `PostModelRequest` hook its test wrapper adds
  (`scripts/agent_token_usage.py`, numbers only; Codex asks to trust it
  once, and its trust stays in `~/.codex/config.toml` as a `hooks.state`
  entry for `post_model_request`, inert without the scenario's variables)
  and its session log's `token_count` events. It fails unless Noon saw the
  pair and forecast its conflict, A merged, and B's preflight met the
  conflict.

**Measuring what Noon adds to an agent's context** (AC0, no account, no
cost): `python3 scripts/measure_agent_channels.py` runs one Claude Code task
and one Codex task through the runtime against stand-in models on
127.0.0.1 that record every request body (`build/Agents/ac0/<run>/<agent>/requests/`).
Its `summary.json` gives the tool definitions by server, Noon's tools,
instructions and notes in characters and estimated tokens, and the system
prompt and conversation for scale. `--agent claude|codex` measures one;
`--call mcp__noon__<tool>` has the stand-in call that tool (loading it with
`ToolSearch` first when Claude Code deferred it), so print mode's denial
shows whether Claude's pre-approval holds. `--stub-server` declares
`scripts/mcp_stub_server.py` as `noon` and `--approve-noon` pre-approves it,
to see where each agent puts a server before Noon declares its own. Run it
after changing anything Noon tells an agent, and after an agent update.
`--scenario folders` (XP0) records instead what each agent reports for files
in a folder added with `--add-dir` and outside its working folders, start and
resume (`build/XP0/<run>/`).

The runtime and app tiers need Git 2.54 and Xcode 27. Run them on a Mac before
merging; GitHub's `xcode-27` runners have both, and the Release checks workflow
(`.github/workflows/runtime.yml`, by hand or as part of a release) runs every
tier there, Linux included, side by side. Those runners have three cores, so it
runs two suites at a time and a failed suite or Rust test once
more by itself (`run_suites.py --again`, `cargo_test_again.py`), naming it on the
run's page. Checks of speed and of what a display shows (`mac_step` in `verify.sh`,
`measure_load`) are left to the release Mac. Alone, each tier builds the
debug runtime first. During development, run the suites the change
affects:

| Area | Checks |
| --- | --- |
| Runtime (Rust) | `cargo test --locked --manifest-path Runtime/Cargo.toml`, then `cargo clippy … -- -D warnings` and `cargo fmt --check` |
| Runtime behavior | `python3 scripts/test_<area>.py` against a built runtime (`ATLAS_RUNTIME`, default `Runtime/target/debug/atlas-runtime`) |
| Swift model | `swift test --package-path Core` with `ATLAS_RUNTIME`, `ATLAS_LAYOUT_HELPER` and `ATLAS_LAYOUT_ELK` set as in `verify.sh`. Without them, the live bridge and helper tests are skipped. |
| Terminal | `ATLAS_RUNTIME=… swift test --package-path Terminal` |
| App views | `bash scripts/test_<harness>.sh`: these compile production view models into small executables without launching the app. |
| Map | `python3 scripts/run_architecture_oracles.py --ticket SM27` (synthetic cases; add `--corpus DIR` for the pinned real repositories) |
| Notices | `python3 scripts/generate-notices.py --check` after any dependency change |

Test notes:
- Tests use disposable Git repositories and private runtime data under
  `ATLAS_TEST_TMPDIR` (default `build/test-fixtures`).
- The upgrade cases of `test_task_context.py` and
  `test_architecture_determinism.py` open data written by the runtime of the
  last commit before SM12 (`test_runtime.pre_context_runtime`): built from
  history the first time (about 15 s, offline when the crates are fetched)
  into `build/upgrade-runtimes/` (one per platform, so macOS and the Linux
  container can share a checkout), or named by `ATLAS_PRE_CONTEXT_RUNTIME`
  (`ATLAS_PRE_SM13_RUNTIME` for the determinism case). A clone without that
  commit (a shallow one) skips them, and so does Linux, which that commit
  predates.
- ISO's own tests run separately in the ISO repository when changing that
  dependency; `verify.sh` covers Atlas's integration. Four inherited ISO stress
  tests are opt-in.
- When an agent runs inside an Atlas task, its shell inherits Atlas's Git
  observer variables, and `python3` may be the system 3.9. Run the runtime
  suites with
  `env -u GIT_TRACE2_EVENT -u GIT_TRACE2_ENV_VARS -u GIT_TRACE2_PARENT_SID -u ATLAS_SESSION_ID PATH="/opt/homebrew/bin:$PATH" python3 scripts/<suite>.py`.
- Updates (U1, Sparkle 2.11.1 by SwiftPM): `AppUpdater` starts Sparkle only
  when `AppUpdatePolicy` (AtlasCore) allows it: a Release build with the
  production bundle identifier, no `ATLAS_TEST_DATA_DIR`, and a real
  `SUPublicEDKey` in `Atlas/Info.plist`. Debug (Xcode Play), private test
  builds and the key placeholder leave Check for Updates… disabled and fetch
  nothing. The first Xcode build resolves the package from GitHub. Release
  steps: [Release packaging](RELEASE_PACKAGING.md), "Updates (Sparkle)".
- The app watches its main thread (PF2, `MainThreadWatchdog` in AtlasCore):
  a ping every 100 ms from a thread of its own, answered with a timestamp taken
  on the main thread (the clock stops while the Mac sleeps). It uses no dispatch
  queue up to the line and the start of the sample: in the freeze of December 23 a
  queue's timer was held with the worker threads, and nothing was logged
  (`scripts/test_stall_watch.sh` suspends them). An answer later than 250 ms is a
  stall in `Logs/runtime.log`: `Atlas: main thread stalled N s (in
  <activity>)` at once for 1 s or more, stalls under 1 s summed into one
  line per 10 s, and `not answering for N s so far` the moment a stall
  passes 2 s (so a freeze that never ends still leaves a line). A
  breakpoint in a Debug build counts as a stall, as does a dialog's
  `runModal()` inside async code: a run loop nested in a main-queue job
  holds every other main-queue block and main-actor job until it closes
  (OG5, `scripts/test_modal_hold.sh`), so such questions are sheets
  (`AlertSheet` in AtlasCore) and `scripts/check_modal_calls.py` (static
  tier) makes every other `runModal()` say why it is safe. The activity is the
  innermost `MainThreadActivity.run("…")` label
  (refresh, activity, inspection result, terminal output, map overlays, map
  agent tokens, save layout/presentation). Those labels are also signpost
  intervals (subsystem `dev.thenoonlight.atlas`, category `MainThread`) in
  Instruments. A stall over 2 s runs `/usr/bin/sample` on the app into
  `Logs/stall-<time>.txt` (at most one per 10 minutes, newest three kept);
  when macOS refuses the sample, the log says so.
- `scripts/measure_load.py` (PF1) drives N stand-in agents (output floods,
  redraw loops, workspace writers, typing) with the app's request pattern
  and reports latencies, CPU and memory; `verify.sh` runs it at 10 agents
  against its targets (a keystroke back from its agent p95 0.15 s and max
  1 s, snapshot and output p95 0.15 s, Changes p95 1.5 s). `--agents 20 --no-targets` reports the
  limit's load.
- Every runtime reads the login shell's environment once at start
  (`Runtime/src/login_env.rs`: `$SHELL -i -l -c`, 5 s, in a session of its
  own) and gives it to agents and the agent check. Test runtimes read yours
  too; the RG1 tests start runtimes with a private `HOME` instead. The shell
  ends with the runtime, and gets none of Terminal's variables
  (`TERM_PROGRAM`, `TERM_SESSION_ID`…); `test_runtime.Client` drops them too.
- Starting a test runtime sweeps dead `/tmp/atlas-{git,hooks,codex}-*`
  folders on the machine. Live ones are kept.

`scripts/test_resolver_corpus.py` generates 14 repository profiles plus
edge cases (cyclic, malformed, non-regular, large) and checks what the import
resolvers find against `scripts/repository_corpus.py`. It and the
`scripts/test_*_resolver.py` suites run the resolvers alone, through
`Runtime/syntax/examples/resolve_folder.rs`, with no runtime. `scripts/measure_architecture.py` measures map time and
memory on real repositories (see the [support matrix](MAP_SUPPORT_MATRIX.md)).

`scripts/measure_map_coverage.py` (AM1) reports, for each repository in
`scripts/map_corpus.json` at its pinned commit, how many files have a drawn
home on the map. It needs the release
runtime (`cargo build --locked --release --manifest-path Runtime/Cargo.toml`).

```sh
python3 scripts/measure_map_coverage.py --out build/AM1/baseline --fetch \
  --corpus build/SM17/repos --corpus ..
```

- `--corpus DIR` folders hold existing clones by name; `--fetch` fetches the
  others at their pinned commit into `build/Corpus/repos` (ignored by Git,
  about 3 GB for the whole manifest). A checkout that isn't clean at the pinned
  commit is cloned locally at it; sources are never written.
- `--only NAME` measures part of the manifest and `--exclude NAME` leaves one
  out. `--publications DIR` measures publication bodies on disk instead, such
  as the checked-in fixtures (`verify.sh` gates those at 100%).
- `--gate N` exits 1 when a repository's whole-overview share is below N%,
  when one couldn't be measured, or when nothing was. Git runs without
  optional locks, so a corpus checkout's index is never refreshed.

## Measuring speed (SP0)

The speed sprint (SP0–SP7, November 10) is judged on numbers from a Release
build that the user brings back, and on offline harnesses. Agents never launch the app.

- **The scheme.** Measure with the shared scheme **Noon (Release)** (Run in
  Release, `-O` and whole-module; GPU frame capture and Metal validation off; no
  debugger since December 25: reports saved before that ran under one, so
  compare with a new one). Pick it in Xcode's scheme menu, press Play,
  and switch back to **atlas** afterwards: the default Play scheme stays
  Debug, which is slower than what users get and is never the bar. It is
  signed ad hoc, uses the same data folder as Play, and builds without zig
  (no SSH hosts).
- **The routine.** UI_ACCEPTANCE_CHECKLIST.md, "Performance routine (SP0)":
  Help → Troubleshooting → **Record Performance** (it resets the counts, notes
  gestures and samples CPU every 5 s; an 8 ms main-thread probe runs only
  during the launch and a gesture and stops 1 s after it, so idle CPU is
  sampled with the probe off), the routine, then Help → **Save Performance
  Report…** (in a Debug build also ⌥-click About Noon). It writes
  `perf-<date>.json` and `perf-<date>.txt` (the bars table, filled) to the
  folder you choose. While recording is on, or with `ATLAS_PERF_REPORT=1`,
  quitting writes one into `Logs/` (Help → Troubleshooting → Reveal Logs), with that launch's
  timings; `Logs/` keeps the newest five. Recording survives exactly two
  relaunches (the routine's) and turns itself off at the quit after the
  second; turning it on again starts the count over. Copy the files into
  `build/SP/reports/` of the main checkout.
- **What the report holds** (`Core/Sources/AtlasCore/PerformanceLog.swift`
  and `PerformanceReport.swift`): `counters` (`body.ContentView`,
  `body.AgentTaskRow`, `body.TaskList` (SP4a), `body.SessionInspector`,
  `body.WorkspaceCanvasView`;
  `publish.AtlasStore.snapshot`, `.activity` and `.own`: the store's own
  publishes while applying a snapshot, an activity page or anything else;
  since SP4b the store forwards nothing, so each sub-model's publishes are
  its own, `publish.WorkspaceModel`, `publish.WorkbenchModel`,
  `publish.InspectionCoordinator`, `publish.SessionReviewModel`,
  `publish.FilesModel`, `publish.WorkspaceRecoveryModel` and
  `publish.ArchitectureMapController` (before SP4b they were
  `publish.AtlasStore.<origin>`, and a report from then counts them as the
  store's);
  `terminal.feed.chunks`, `terminal.feed.bytes`,
  `terminal.switch.blank_draws`), `counters_by_gesture` and
  `gesture_seconds` (`idle`, `typing`, `drag`, `zoom`, `switch`, `launch`;
  drags and zooms come from the window's mouse events, so a map pan counts
  as a drag), `latencies_ms` (`terminal.keystroke.sent`, `.output`,
  `.drawn`; `terminal.switch.drawn`), `decode_ms` (the runtime client's
  decode of each reply by method prefix), `main_thread_probe` (per gesture:
  probes over 16.7, 33, 50, 100 and 250 ms) with `hitch_activities` (the
  innermost `MainThreadActivity` label), `launch` (`window_shown_ms`,
  `first_snapshot_ms`, `terminal_drawn_ms` after the process started),
  `cpu` (app and runtime, all samples and idle ones) and `bars`. Counts
  only: no project or file name, path, task text or terminal output.
- **The harnesses** (built `-O`; `verify.sh app` runs them; they print the
  numbers and exit 1 past a bar only with `--enforce` or
  `ATLAS_ENFORCE_SPEED_BARS=1`; SP1 turned it on for the terminal path, SP2
  turns it on for the decode):
  - `scripts/measure_terminal_path.sh`: the real `TerminalPresentation`
    with a stand-in transport: a page's main-actor time in the output loop
    (1 KiB, 64 KiB, 1 MiB), a keystroke's `send` and encode, and output's
    wait for the poll loop (SP1's bars: 64 KiB page ≤ 2 ms, wake ≤ 1 ms,
    enforced in `verify.sh app`). The stand-in hands back decoded pages, as
    the runtime transport's detached task does, and holds a waited poll as
    the runtime does until output appears; the wake without the wait (an
    older runtime) is reported, not a bar.
  - `scripts/measure_client_decode.sh`: `RuntimeClient` against a stand-in
    runtime answering a ~6 MB whole-map page then a ~100-byte reply; the
    small reply's delay (SP2's bar: ≤ 5 ms).
  - `python3 scripts/measure_load.py --profile idle` (10 waiting tasks, the
    app's polling, 60 s: runtime and supervisor CPU, requests) and
    `--profile launch` (10 ended tasks: runtime start → `hello` →
    `tools.check` with the first `snapshot` right behind it, as the app asks;
    also the runtime's `startup_ms` and when the login shell was read, SP6);
    report only. Use the release runtime
    (`ATLAS_RUNTIME=Runtime/target/aarch64-apple-darwin/release/atlas-runtime`
    after a Release build) for numbers comparable with the app's.


**A task's start (PL1).** Every start is timed by phase in the runtime (the log
line `session <id>: started (<provider>) in <s> s: …` and `starts.recent`);
Save Performance Report adds the app's stamps (Return, row listed, terminal's
first frame). `python3 scripts/measure_task_start.py [--alone 10] [--together 4]
[REPO …]` starts tasks with a stand-in Claude Code on disposable clones (default:
this repository, excalidraw and cal.com from `build/SM17/repos`) and writes the
medians to `build/PL1/table.md` and `starts.json`; it fails when a start's phases
are more than 5 % off its total.
## Testing beside a running Atlas

Build with a separate bundle identifier under Noon's
(`PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.dev` on the `xcodebuild`
line). Its data then lives under that identifier, and Sparkle stays off. An
absolute `ATLAS_TEST_DATA_DIR` moves the data to that folder and skips the
legacy preferences import, but only in a build with such an identifier
(`AtlasLaunchConfiguration`). With Noon's own identifier and the variable
set, the app doesn't start its runtime and says it needs a separate test
build. Never point a second runtime at the user's data directory, and never
stop the user's sessions to test a build.

## Storage and recovery

Data lives in `~/Library/Application Support/dev.thenoonlight.atlas/`:

- `atlas.sqlite3` plus WAL/SHM: projects, drafts, sessions, the lifecycle
  journal, activity and retained terminal output (1 MiB per session).
- `runtime.lock`: the runtime's exclusive lock. Never unlink it while a
  runtime is alive.
- `workspaces/<session-uuid>`: task worktrees, kept after a task ends until
  they are cleaned up.
- `agent-identities-v1.json`, `graph-layout-v1.json`, map geometry caches and
  the per-project architecture store.

After each runtime handshake the app marks `workspaces`, `architecture-v1`
and `architecture-geometry-v1` excluded from Time Machine
(`DataFolderBackup`), creating a missing one with mode 0700. It never creates
the data folder or marks through a link. `tmutil isexcluded <folder>` shows
the result.

In each project, ISO state is `<git-common-dir>/atlas-iso` and the operation
lock is `<git-common-dir>/atlas-operation.lock`. Both are removed once no
workspace or unfinished cleanup is left. Neither age nor process exit deletes
a workspace. Use Workspace Cleanup, not `rm`.

If startup rejects storage, quit Atlas and copy the whole data directory,
including sidecars, before diagnosing. Never delete or reset a corrupt
database to get past the error. Legacy preferences remain under
`atlas.projects.v1`/`atlas.drafts.v1` as a migration backup.

Terminal output and arguments can contain sensitive text. Data stays local and
private to the user; Atlas doesn't encrypt it, has no telemetry and copies no
credentials. [Uninstalling Noon](RELEASE_USER_GUIDE.md#uninstalling-noon)
covers removal.

## Native SSH connection checks

With Docker, Podman or Apple container running, and a private Debug app
containing its Linux helpers, run:

```sh
ATLAS_REMOTE_DIR=/path/to/Noon.app/Contents/Resources/remote \
  bash scripts/test_host_connection.sh
```

This compiles a command-line Core/SwiftTerm harness, starts one disposable
Linux sshd container with throwaway keys and a private repository, and checks
installation, real host-key prompts, reconnect and task-data/input retention,
helper-death recovery and changed-key refusal. No app is launched. Only the
fixture's random container id is stopped/removed; it never uses a real host,
account, agent or project. Its helper/sshd logs stay in the printed temporary
fixture folder; the harness's output should be retained under `build/SH3/`.
The image is content-tagged from `scripts/linux/SSH.Dockerfile` and its entry
script. Core's SSH tests and AtlasTerminal's SSHAuthentication tests also run
without a container.


SH4's headless app-model probe links the actual models from a just-built,
isolated Debug derived-data folder (never Play or `build/Current`):
`ATLAS_PRIVATE_BUILD=/absolute/private/Debug bash scripts/test_store_hosts.sh`.
It creates two disposable scripted transports and private app data, disables
notifications and opens no window. It checks merged ownership, input routing,
agent names, removed-project tasks, outage/reconnect and local-only shutdown.
It links every app object but the entry point, and `verify.sh app` runs it after
the screen renders on their `build/PrivateDebug`. Rebuild after changing product
source before using the probe by hand. Runtime metadata
checks are `python3 scripts/test_host_metadata.py` and run in the runtime tier.


SH5 adds `test_host_folders.py` and `test_host_remove_data.py` to the runtime
tier. The native host harness also checks real Linux folder browsing and
installation removal. Its second fixture uses a passphrase-protected, throwaway
key; `--removal-only` runs that case alone. Only fixture fingerprints and the
known fixture passphrase are answered automatically. GUI acceptance remains in
the Hosts over SSH checklist. The app-model probe also checks the picker/add
flow, remote path guards and keeping/removing a saved connection.

SH6 extends the native host harness with a 40 s forwarding pause, sleep/wake,
a fresh controller, two-client takeover, helper death/Resume and container reboot.
Apple container's kernel has no netem qdisc; `SSHNetworkProxy` pauses both local
forwarding directions without discarding or reordering bytes, with bounded buffers.
It changes no host network setting. The helper/agent/keys remain disposable.
`test_store_hosts.sh` additionally injects lifecycle notifications and records fake
notification delivery across an actual store reconnect; no system alerts are sent.

The native harness also calls `test_host_idle.py`, using a Linux Debug helper so
its idle timeout can be shortened to two seconds. Build for the fixture's CPU
(first Apple-container fixture here is aarch64):

```sh
cargo zigbuild --manifest-path Runtime/Cargo.toml --target aarch64-unknown-linux-musl --bin atlas-runtime
ATLAS_REMOTE_DIR=/path/to/private/Noon.app/Contents/Resources/remote bash scripts/test_host_connection.sh
# Or only its idle/restart case; ATLAS_IDLE_FIXTURE_BINARY overrides auto-discovery:
python3 scripts/test_host_idle.py
```

The full Release helper still uses its fixed 15-minute idle timeout; no production
setting is altered. Visual, real-agent and hands-on SSH acceptance remains pending.

## SSH latency and app-model load

SH7's measurement uses real OpenSSH, bundled Linux helpers and throwaway hosts:

```sh
ATLAS_REMOTE_DIR=/path/to/private/Noon.app/Contents/Resources/remote \
ATLAS_PRIVATE_BUILD=/path/to/private/Debug \
  python3 scripts/measure_remote_latency.py --json /path/to/evidence/remote.json
```

`--netem 40 --netem 100` means target 80/200 ms RTT. The private TCP relay uses
bounded timestamped pipelines, TCP_NODELAY and no idle socket timeout. Calibration
uses independent `hello` round trips to correct macOS timer overshoot; actual RTT,
all calibration rounds and unchanged timing bars are reported. No system network
configuration changes. `test_ssh_network_proxy.py` checks idle preservation,
byte ordering, paused forwarding and pipelining rather than a delay per chunk.

The default run compares compression off/on, 200 input-to-output characters,
20,000-file browsing, publication records and every `project.map.files` page
from a 100,000-file map (stable revision/publication, exact count), and
per-second snapshots. It then starts three hosts with seven shell stand-ins each
writing once a second. `measure_remote_store.sh` links the private build's actual
store/connection/inspection models; it polls all terminal outputs with `wait_ms`,
refreshes Changes through their owning queues and measures process CPU (an upper
bound on main-thread CPU), main-actor scheduling and descriptors. It verifies that
closing the app models leaves every host task running. Pass requires completed
fresh Changes reads for every task, advancing output/snapshots/activity, ready
connections and no observed output/connection/inspection error; attempts alone
cannot pass. `ATLAS_SH7_DISABLE_INSPECTIONS=1` is a private negative control that
must fail the load verdict. It launches no app/window
and sends no real alert; compositing/visual and real-agent acceptance remain pending.
`--skip-load` runs latency only; `--load-only --count 3 --seconds 30` runs app load.
Keep heavy builds and other performance harnesses out of the measurement interval.

### A hook that times out on a host

Claude Code and Codex stop a hook after 2 s ("hook … timed out"). Noon ends its own work
sooner (`hook_limit.rs`), but the agent's limit also counts the shell and the loading of
Noon's program from the host's disk. To see whether that is the delay, on the host:

```sh
df -T ~/.noon
time ~/.noon/runtime/<version>/atlas-runtime version
```

Over half a second means the program loads too slowly for the limit, which would have to
be raised. For Codex that changes the trusted definition, so it asks for trust again.

## Typing over SSH against the sprint's bars (ST1)

`scripts/measure_ssh_typing.sh` measures what the SSH typing sprint (#163) promises:
the echo of a key typed in a task's terminal on a computer reached over SSH. It
builds the app's own client and terminals (`RuntimeClient` over the real `ssh`
master and channel, `TerminalRegistry`, `TerminalPresentation`, SwiftTerm) into a
harness with one off-screen window, and runs each row of a table against a
private Linux container of its own behind `SSHNetworkProxy`, which now also limits
a connection's bytes a second and stalls it (`test_ssh_network_proxy.py`).

```sh
# The Linux helpers it installs: the shipped build, and one with debug assertions
# for the slow-disk row (the test-only commit delay needs them).
cargo zigbuild --locked --profile remote --manifest-path Runtime/Cargo.toml --target aarch64-unknown-linux-musl
CARGO_TARGET_DIR=Runtime/target/assert CARGO_PROFILE_REMOTE_DEV_DEBUG_ASSERTIONS=true \
  cargo zigbuild --locked --profile remote-dev --manifest-path Runtime/Cargo.toml --target aarch64-unknown-linux-musl
scripts/measure_ssh_typing.sh --json build/ST1/run.json       # about 40 minutes
scripts/measure_ssh_typing.sh --only 80ms-5mbit --keys 80     # one row, shorter
scripts/measure_ssh_typing.sh --agree build/ST1/run-1.json build/ST1/run-2.json
```

- **The host:** twenty running tasks, the most a helper runs (`MAX_RUNNING`): four
  stand-in agents redrawing (two at 20 KiB/s, two at 100 KiB/s, each rewriting a
  file once a second), fifteen shells at a prompt, and the task typed in. No real
  agent, account or key.
- **The Mac side** does what the app does on a host connection: the shown
  terminal first, then every other running task's terminal opened one after the
  other (a terminal keeps reading its task's output once opened, shown or not),
  the snapshot a second after the last one, the heartbeat and `ssh -O check`
  each second, activity, and Changes for sixteen tasks every 3 s, two at a time.
  The map's, the repository's, the Explorer's and the coordination reads are left out.
- **Each row prints** the echo of 240 keys at 8 a second (from when the key was
  due until its bytes are in the emulator) beside plain `ssh -tt` typing the same
  keys over the same link; the app's own `PerformanceLog` timers; a pane resized
  until the agent's redraw at the new size is in; a terminal reopened (the fresh
  emulator a resumed task gets) until its newest screen is in; a history scrolled
  three lines a frame, each frame drawn into a bitmap; the Mac's main thread; the
  channel's bytes a second by request kind (counted between the client and
  `ssh`, and on the wire by the relay); and the helper's `runtime.health`.
- **The rows:** the sprint's four links are the bars (80 ms; 80 ms and 5 Mbit/s;
  200 ms and 5 Mbit/s; 80 ms and 1 Mbit/s). On 80 ms and 5 Mbit/s there are also,
  for reference: 100 archived tasks, a helper whose commits take 20 ms longer,
  300 ms of nothing every 5 s, `Compression=yes` (at 1 Mbit/s too), Noon 0.4.3's
  helper, and 3,000 more processes of the account.
- **A bar is missed** when the echo's p95 or max is over the link's, when p95 is
  more than 60 ms over plain ssh's, when a key never echoes, or when the client
  gives the connection up (its heartbeat unanswered for 5 s) as the app's would.
  Exit 1 then, for the four bar rows only; 2 when a row couldn't be measured.
- **What it can't show:** the relay ends TCP on both sides, so a real link's loss
  recovery and congestion control aren't there, and more bytes wait ahead of an
  open-ended sender than on a real link (the `ssh beside a download` line is that
  wait). The main thread's figures are the terminals' alone: no store, no SwiftUI.
- `--host ALIAS` measures a computer of your own as your `ssh` reaches it: a
  helper of its own in a new folder of the account's home, beside Noon's and its
  tasks, stopped and removed at the end. Agents don't run it on the user's hosts.

It launches no app, shows no window and sends no alert. Keep builds and other
measurements out of its run.

## SSH helper upgrades and packaging probes

SH8's `test_host_update.sh` compiles the native Core/OpenSSH fixture, never launches
Noon, and uses the previous published musl helper, current components and a
synthetic newer helper. Set `ATLAS_PREVIOUS_REMOTE_DIR`, `ATLAS_REMOTE_DIR` and
`ATLAS_NEWER_REMOTE_DIR` to their resource folders. The test retains a running
old task through upload/reconnect, stops that fixture task, observes idle-only
update with preserved history/workspace, then proves an older app leaves a newer
idle helper running. `test_host_installer_retention.py` checks a spaced HOME:
running old binary and newest alternate remain; an unused older folder is removed.

For the synthetic fixture only (never distribute these components), the existing
builder accepts `MARKETING_VERSION=99.0.0 CURRENT_PROJECT_VERSION=999
CONFIGURATION=Debug CODE_SIGN_IDENTITY=-`. Its normal output-directory argument
keeps fixture resources separate. Production-profile Linux components can also
be built/tested in isolation without building or publishing a Noon candidate.

`test_remote_resource_checks.py` supplies negative oracles for tampered/oversized
metadata, wrong architecture, dynamic interpreter, unstripped symbols, missing/
linked resources and installer drift. `check_remote_resources.py` is read-only;
`test_remote_host.py --container-smoke` executes the supplied bundle only inside
its disposable Linux host. The release wrappers call these checks on built and
extracted resources. Full candidate regression/upload/notarization still needs
an explicit release instruction. Keep per-worktree runtime package test artifacts
fresh: Cargo integration binaries can embed a removed worktree's absolute path;
if reusing dependency caches, clean the `atlas-runtime` package before its first
build/test in the new worktree.
