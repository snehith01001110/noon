# Atlas development and verification

## Toolchains and build

Open `atlas.xcodeproj`, select `atlas → My Mac`, and Run. Play builds and runs the source on the currently checked-out Git branch with the shared scheme’s Debug configuration; it does not select the separately reviewed `build/Current` bundle. Check [the worktable](WORKTABLE.md) for the accepted branch and any paused task branch before switching. On this checkout, ignored per-user workspace settings keep Xcode’s derived data under `build/XcodePlay/`; no global Xcode setting is changed. Xcode invokes `scripts/build-runtime.sh`, builds a locked Rust dependency graph for the selected architectures, embeds the helper, and signs the app locally. SwiftTerm is pinned to 1.18.0; this release supplies the renderer without a package build plugin. The Foundation-only `Core` package has no third-party dependencies.

Install Rust with Cargo, rustfmt, and Clippy (Rust 1.88+). For universal builds install both targets:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
```

Release Cargo profiles explicitly disable LLVM debug stripping to avoid [misaligned proc-macro dylibs with Xcode 27](https://github.com/rust-lang/rust/issues/157750).

Xcode's Metal toolchain is needed for SwiftTerm's shaders. If missing:

```sh
xcodebuild -downloadComponent MetalToolchain
```

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

Debug builds use the active architecture. Public Release builds target Apple Silicon and macOS 27.0 or later; the tested host is 27.0.1, and future compatibility still needs validation. Release disables injected debugging entitlements. Signing identity/team remain command-line or local settings, not committed credentials. See [release packaging](RELEASE_PACKAGING.md) for the Developer ID build and remaining notarization steps. The app bundle does not depend on the source ISO checkout or Cargo at runtime.

## Automated checks

The current release policy assigns UI testing to the user. The legacy
`scripts/verify.sh` includes AppKit windows and presentation tests, so agents
should not run it wholesale under that policy. The completed backend-only
release gate, exact commands/evidence, archive coverage and exclusions are
recorded in [the R5 handoff](R5_CANDIDATE_HANDOFF.md). Do not repeat that gate
when shipping source is unchanged; after a repair, run checks relevant to the
changed behavior and follow its review requirements.

`bash scripts/test_layout_workspace.sh` compiles the production workspace model
into a disposable executable without launching the app.
`swift test --package-path Core` alone skips real bridge/archive coverage unless
the runtime and required historical archive variables are supplied. Four
inherited ISO stress tests remain opt-in. The hosted foundation workflow has
not been run from this local checkout.

Coverage includes actual TTY input/output and resize, explicit exit status, argument literalness, idempotent launch, canonical repository identities, parallel workspace isolation, process-tree stop with TERM ignored, runtime SIGKILL, parent EOF, noisy output/retention, corrupt ISO/SQLite state, state-write failure, schema upgrade/rejection, migration rollback, and exclusive runtime ownership.

Tests include occupied workspace preservation and cancellation during a deliberately stalled Git checkout. They also verify that terminal session records cannot transition back to running and that Swift framing preserves split multibyte UTF-8. App compilation is separate from the headless tests. Debug and universal Release builds were checked locally, including signatures and the bundled Release runtime suite. Historical native shell acceptance verified keyboard input, rendered output, workspace isolation, quit choices, and retained state after relaunch; it does not establish acceptance of the current release candidate. Intel binaries cross-compile; this Mac has no Rosetta, so the Intel slice was not executed.

## Repository coverage corpus

`scripts/verify.sh` runs `scripts/test_repository_coverage.py` alongside the existing focused adapter fixtures. It generates disposable Git repositories and separate runtime data for 14 repository profiles, plus flat/cyclic/deep, malformed, resource-only, nonregular, incremental and bounded-large variants. Expected membership, evidence and forbidden connections are declared in `scripts/repository_corpus.py`; runtime output never rewrites them. No provider, repository program, dependency installation or personal repo is required.

After building the runtime, run it separately with:

```sh
python3 scripts/test_repository_coverage.py --report-dir build/RepositoryCoverageEvidence
```

Set `ATLAS_RUNTIME` to a separately built runtime when needed. The JSON report records the runtime/source hashes, exact expectations and observations, known gaps, failures and sampled measurements; the Markdown report gives a feature support matrix. Unsupported profiles can pass inventory assertions without claiming relationship support. Timing observations and a single RSS sample do not establish release performance budgets. See [Repository indexing coverage](REPOSITORY_INDEXING_COVERAGE.md) for scope and future acceptance.

## Native smoke workflow (user-owned)

Agents must not execute this UI workflow under the current release policy.
Use [morning release checks](MORNING_RELEASE_CHECKLIST.md) for current acceptance.

1. Add a disposable Git repository with an initial commit.
2. Create a Shell draft and select Run. Use `/bin/zsh` with `[]` arguments.
3. Type `pwd`, `printf 'Atlas PTY works\n'`, and `touch atlas-smoke.txt`. Confirm the cwd is the session workspace and the file is absent from the source checkout.
4. Resize, switch views, and reopen the session. Output and keyboard input should still work.
5. Close the window and reopen it through the menu bar; verify the same session remains running.
6. Quit with active work and choose Keep Atlas Running, then use Stop Sessions and Quit. Relaunch and confirm retained session/workspace state.
7. Run a command that exits nonzero and inspect/acknowledge its global attention entry.

The payments project remains a labeled demo. Real projects now show live maps and changes. Verify committed, uncommitted, and untracked edits in Changes and that an edit made while the view is open appears after refresh. Verify source/package cards and session badges in Code map.

Claude observer tests use a fake executable that invokes the generated hook commands. They cover literal initial prompts, working/question/approval/finished events, acknowledgement, unrelated concurrent tool completion, and mismatched session rejection without using a paid agent. Installed Claude Code 2.1.287 exposes the required CLI flags; its plugin validator accepts the generated observer. Actual paid conversation behavior still needs a user-run acceptance task.

Build a separate debug bundle identifier to test alongside active Atlas sessions; its Application Support directory follows that identifier. Debug builds also accept an absolute `ATLAS_TEST_DATA_DIR` and skip legacy preferences import in that mode. Never point a second runtime at the active user's data directory. Release builds ignore this environment override.

## Storage and recovery

The default location is `~/Library/Application Support/dev.thenoonlight.atlas/`:

- `atlas.sqlite3` plus WAL/SHM: projects, drafts, sessions, lifecycle journal, retained terminal bytes.
- `runtime.lock`: persistent lock inode; never unlink it while a runtime is alive.
- `workspaces/<session-uuid>`: locked Git checkouts, retained after exit and failures.

Per-repository ISO state is `<git-common-dir>/atlas-iso`. Atlas operation locks are `<git-common-dir>/atlas-operation.lock`. Neither age nor process exit deletes a workspace. Do not manually delete a workspace directory without inspecting its Git changes and registry entry.

If startup rejects storage, stop Atlas and preserve the entire data directory, including sidecars, before diagnosis. Do not delete/reset a corrupt database to bypass the error. Legacy preferences remain under `atlas.projects.v1`/`atlas.drafts.v1` as a migration backup. A missing legacy repository must be restored or its backed-up record deliberately corrected; Atlas surfaces that failure.

Raw terminal output and arguments can contain sensitive text. Data is local and private to the user, not encrypted by Atlas. There is no telemetry or credential-store copying.

## Remaining validation

Additional provider/version tests, real Claude acceptance, long-duration beta use, deliberate daemonization behavior, notarization, and independent Intel hardware execution remain future work. Generic terminal launches reuse existing installations but have not been claimed as exhaustive compatibility certification for every agent version.

## Review milestone validation (2026-10-02)

- Full verification: 261 automated checks (218 ISO, 2 runtime units, 34 runtime integration tests, 7 Swift tests); four inherited ISO stress cases remain opt-in.
- Separate Debug application identity used for native UI verification alongside the active user session: folder map, changed-file badge navigation, selectable tracked/untracked previews, live diff refresh, draft-to-session transition, shell terminal input, and workspace selection.
- A read-only inspection using copied project/session metadata confirmed tigermonkey's retained edits are discoverable and its real source inventory maps successfully. The original application/runtime and checkout were not restarted or modified by this check.
- Universal Release app/helper built and signatures verified. Both arm64 and x86_64 slices are present; only arm64 executes on this Mac. The bundled Release helper passed the runtime integration suite.
- Installed Claude Code 2.1.287 passed offline observer-plugin validation with one optional author-metadata warning. No paid agent task was launched for verification.

The new candidate is at `build/Review/Build/Products/Release/Atlas.app`. Restart the original app only after its active conversations can be stopped; workspaces persist, but generic conversations do not automatically resume. Existing sessions gain map and diff review after restart. Claude observation applies to new observed launches.

## Graph workspace G01/G02 implementation validation (2026-10-02)

- G01 workspace identity/selection fixtures: eight new tests, including same-named project areas/tasks, global lookup/dock, deleted identities, independent detail/viewport state, acknowledgement, and draft links.
- G02 terminal fixtures: seven presentation tests and two isolated real PTY tests. Cover retained emulator/cursor/scroll/selection, accepted input during detach, terminal-query replies, alternate screen, visible resize ownership, runtime-client identities, bounded ended cache, and trimmed history. A noisy shell A and interactive shell B both remain usable; the fixture checks B's response within two seconds while A's output advances.
- Full `./scripts/verify.sh`: 278 checks passed (218 ISO, two runtime units, 34 runtime integration, 15 Core, nine Terminal). Four inherited ISO stress checks remain opt-in.
- Native Debug build: `build/GraphWorkspace/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.graphfixture`. Test data was isolated in `/private/var/folders/gw/hz66jds52jv5tnn8747s8_800000gn/T/atlas-g02-native-ndant_wm/state`; legacy preferences import was disabled.
- Native shell acceptance: two fixture projects/shells; 20 Code map → Changes → project B → Agents/B → project A/Agents/A cycles, plus window close/reopen. A kept PID 20490 and marker `kept`; B kept PID 20607 and marker `kept_b`. Terminal scrollback remained at the same visible lines. The fixture lifecycle journal had only preparing/running events until explicit Stop Sessions and Quit. Both ended as stopped after that fixture-only cleanup.
- Local evidence: `build/GraphWorkspace/g02-native-evidence.json`, `g02-before-navigation.png`, and `g02-after-navigation.png`. Presentation tests directly check selection and output cursors; native screenshots verify the scrolled display. The attempted native mouse selection did not show a highlight, so native selection itself is not claimed as checked.
- At the implementation handoff, G02 remained pending its separately tagged Astra ownership review and real observed Claude acceptance. No paid Claude task was launched, and the user's original app/session data was not exercised or restarted. No Release rebuild was performed for G01/G02.

### G02 Astra review validation (2026-10-02)

- User-declared GPT-6 Astra / High matched the review and repair tags. Five regressions were reproduced and fixed: startup queries under a Preparing snapshot, final output after a stale in-flight request, selection during region scrolling, stale lifecycle updates, and selection after column reflow.
- Full `./scripts/verify.sh`: 283 checks passed (218 ISO, two runtime units, 34 runtime integration, 15 Core, 14 Terminal). Four inherited ISO stress checks remain opt-in. The 14 Terminal checks include two isolated real PTY tests; the query test now explicitly exercises a lagging Preparing snapshot.
- Separate Debug build succeeded at `build/GraphWorkspaceReview/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.graphreview`. This reviewed candidate was not launched as a native app; earlier native navigation screenshots belong to the implementation candidate above. Logs are `/tmp/atlas-g02-review-{terminal,verify,build}.log`.
- G02 ownership review is complete; real observed Claude acceptance remains pending paid-provider authorization. No runtime/provider contracts or permissions changed, no user session was stopped, and no Release build or eight-session terminal pressure test was performed.

### G03 global dock validation (2026-10-02)

- User-declared GPT-6 Luna / High matched the implementation tag. The native dock consumes G01's global attention-first sessions and available drafts, with bounded rows, a selected off-project marker, and searchable session/history/draft access.
- Separate Debug build succeeded at `build/GraphWorkspaceG03/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.g03`. Native UI checks covered zero and one live session plus eight clearly labeled demo fixture sessions; duplicate titles across projects, long names, attention variants, generic Terminal, overflow, stopped/failed history, a draft, and search/keyboard selection were inspected. The candidate used its own app data and launched no provider sessions.
- The All tasks popover was repositioned after native inspection showed clipping from the initial trailing anchor. Search for approval returned one result; Return selected it and closed the popover. The debug fixture preference was removed and the candidate was quit. No automated UI tests were added or run.
- G04 remains dependent on G02's real Claude acceptance. G05 is next eligible through G01, and requires GPT-6.1 Sol / High+ or GPT-6 Astra / High+; the current Luna / High declaration requires the repository model warning before implementation.
- The minimum-width window layout was not checked.

### G05 graph contract validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched the implementation and review tags. Schema-v1 Rust graph responses decode through the real Swift bridge, alongside legacy `project.map`. Inventory-only coverage explicitly reports unavailable dependency analysis and emits no edges.
- Full `./scripts/verify.sh`: 299 checks passed (218 ISO, five runtime units, 34 runtime integration, ten graph integration, 18 Core, 14 Terminal). Formatting and strict Clippy passed; four inherited ISO stress checks remain opt-in.
- Graph fixtures cover stable content revisions excluding timestamps, membership/content changes, reversible namespaced IDs, stale/cross-scope pagination, unusual names, symlink targets without target reads, gitlinks without submodule reads, byte-adaptive pages, visible file/scan/area/overview budget errors, changed repository identity, and control-loop responsiveness under the two-worker cap. Non-UTF-8 display collisions are verified in Rust/Swift directly; this Mac's filesystem rejects creating the binary fixture filename.
- Separate Debug build succeeded at `build/GraphWorkspaceG05/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.g05`; it was not launched. Logs are `/tmp/atlas-g05-{check,rust,clippy,graph,verify,build}.log`. No Release rebuild, graph UI, paid provider, or active user-session test was performed. All runtime fixtures used disposable repositories and separate data.
- G06's implementation accepts the current Sol / High declaration, but its separate parser/resolver review requires Astra / High+. G08 is independently eligible with Sol / High+ or Astra / High+. G04 remains dependent on G02's pending real Claude acceptance.

### G06 JavaScript adapter implementation validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched implementation; the separately tagged Astra / High parser/resolver/file-boundary/partial-coverage review has not been performed. G06 remains pending that review.
- Final `./scripts/verify.sh`: 317 checks passed (218 ISO, 12 runtime units, 34 runtime integration, ten inventory graph integration, eleven JavaScript graph integration, 18 Core, 14 Terminal). Formatting/strict Clippy passed; four inherited ISO stress tests remain opt-in.
- Disposable fixtures verify syntax-backed static imports/re-exports, cycles/direction/repeated-reference aggregation, no edges from comments/string/template/regex lookalikes, parse errors/invalid UTF-8/unsupported references, ignored and symlink targets, cache refresh after content/membership/branch/deletion changes, decoded Unicode names, source/index integrity, source/record/evidence/overview budget diagnostics, and byte-adaptive/stale/cross-endpoint evidence pagination. Rust fixtures verify cache reuse/bounds/concurrent canonical insertion and source movement/deletion during a scan. The Swift real bridge now decodes actual Rust edges and evidence.
- Implementation verification caught and fixed a cache insertion race and covered Unicode line continuations/paired surrogates against decoy filenames. The final full-suite run includes these fixes and the additional evidence-memory budget fixture.
- Final separate Debug build succeeded at `build/GraphWorkspaceG06/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.g06`; not launched. Logs: `/tmp/atlas-g06-{verify,build}.log`. No Release rebuild, graph UI, project code execution, project dependency download, paid provider, or active user-session acceptance was performed.
- Parser source/analysis budgets return partial coverage; G05's separate inventory limits remain operation errors. The precise supported scope, cache ownership, revision inputs, evidence shapes, and distinct budgets are documented in PROTOCOL.md. No atomic filesystem snapshot is claimed.
- Next is the G06 Astra / High+ review, subject to the requested repository model check; G08 remains independently eligible with Sol / High+ or Astra / High+. G04 still awaits G02's real Claude acceptance.

### G06 Astra review validation (2026-10-02)

- User-declared GPT-6 Astra / High matched review and repair tags. Four findings were reproduced and repaired: false file matches from directory/URL-normalization forms, nested module declarations accepted by the permissive grammar, incorrect evidence lines for non-LF JavaScript line endings, and moves/deletions after early generation validation.
- Final `./scripts/verify.sh`: 320 checks passed (218 ISO, 12 runtime units, 34 runtime integration, ten inventory graph integration, fourteen JavaScript graph integration, 18 Core, 14 Terminal). Formatting/strict Clippy passed; four inherited ISO stress checks remain opt-in. The three new binary fixtures and strengthened publication-time mutation fixture failed before the relevant repairs and pass afterward.
- Separate review Debug build succeeded at `build/GraphWorkspaceG06Review/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.g06review`; not launched. Final logs: `/tmp/atlas-g06-review-{verify,build}.log`; reproduction logs: `/tmp/atlas-g06-review-{repro,mutation-repro}.log`. Existing Xcode/SwiftPM environment/resource notices remain nonfatal.
- G06 implementation and review are complete. No provider/session ownership or permissions changed, no active user session was stopped, and no paid provider, Release rebuild, or graph UI acceptance was performed. The next eligible implementation is G08 with Sol / High+ or Astra / High+; G04/G07 still depend on the pending G02 Claude acceptance.

### G08 layout and viewport validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched the implementation tag. Twelve new Core tests cover deterministic SCC/layer packing, disconnected projects, saved/manual positions, additions/removals, status-only stability, scoped Arrange, routes and hit/visibility bounds, viewport transforms/anchoring/pan/fit, and private bounded persistence with corruption fallback. Six fixtures compile production `WorkspaceModel` via `bash scripts/test_layout_workspace.sh` and verify asynchronous project arrival, initially empty graphs, persistence/reload/debounce/shutdown flush, project removal, and unchanged session storage.
- Final `./scripts/verify.sh`: 338 checks passed (218 ISO, 12 runtime units, 34 runtime integration, ten inventory graph, fourteen JavaScript graph, 30 Core, six workspace model, 14 Terminal). Formatting/strict Clippy passed; four inherited ISO stress checks remain opt-in. Log: `/tmp/atlas-g08-verify.log`.
- Synthetic Debug stress: 6,000 nodes, six projects, 3,998 edges, two deep chains, two large cycles, and 2,000 disconnected nodes. On this arm64 Mac, final initial placement took 28.9 ms and retained-position refresh 43.1 ms. Bounds are finite/disjoint, input permutations reproduce positions, and fit-all contains the complete graph. These measure layout math; canvas responsiveness awaits G09.
- Separate native Debug build succeeded at `build/GraphWorkspaceG08/Build/Products/Debug/Atlas.app`, bundle ID `dev.thenoonlight.atlas.g08fixture`; not launched. Log: `/tmp/atlas-g08-build.log`. Layout preferences use the runtime's resolved Atlas data directory, including `ATLAS_TEST_DATA_DIR`, and never write to project source. Corruption recovery touches presentation preferences only. No paid provider, user-session interruption, Release build or native graph UI acceptance was performed.
- G08 is complete. Remaining implementation depends on the pending G02 real Claude acceptance (Astra / High+ for ownership/lifecycle acceptance; explicit paid-provider authorization needed). G04 follows with Sol / High+ or Astra / High+, then G07/G09 follow the execution guide.

### G02 real Claude acceptance and repairs (2026-10-02)

- User-declared GPT-6 Astra / High matched lifecycle acceptance and the implementation alternative. The user's continuation after the real-Claude/allowance proposal authorized this fixture run. Two completed conversations used disposable repositories, isolated ISO workspaces, and `dev.thenoonlight.atlas.g02claude`; the original app remained running. A preliminary launch exited at the default trust-dialog choice before doing work.
- Real Claude exposed question/permission misclassification. Three failing-before unit regressions and the strengthened existing observer integration fixture now cover delayed generic notifications, AskUserQuestion permission events, missing PermissionRequest tool-use IDs, parallel same-tool candidates, and other-agent completions. The observer tracks all PreToolUse IDs and correlates conservatively by agent/tool; it emits no permission decisions. [Claude's hook reference](https://code.claude.com/docs/en/hooks#permissionrequest) documents the missing ID.
- The first conversation (Claude Code 2.1.287) completed a question, edit and follow-up while a shell heartbeat ran. Twenty actual terminal transfers were verified against both destination and selected session. Claude PID 67091 and shell PID 66440 survived navigation/window reopening, and the shell retained `G02_MARKER=kept`. The follow-up appeared exactly once; source fixture repositories stayed unchanged and creation baselines remained intact. Early unverified AX-index attempts were excluded from the 20-cycle evidence.
- Corrected build recheck used Claude Code 2.1.288 after the CLI's own update. A question held for over 57 seconds remained Needs input, including view navigation. Observed states then matched working, response finished, follow-up working, and response finished. The diff showed one marker edit plus exactly one follow-up line while the companion stayed running. Existing auto permission mode was retained; no bypass flags, hook decisions or global permission-mode changes were introduced.
- Final `./scripts/verify.sh`: 341 passed (218 ISO, 15 runtime units, 34 runtime integration, ten inventory graph, fourteen JavaScript graph, 30 Core, six workspace model, 14 Terminal). Formatting/strict Clippy passed; four inherited ISO stress tests remain opt-in. Separate Debug build passed at `build/GraphWorkspaceG02Claude/Build/Products/Debug/Atlas.app`. Logs: `/tmp/atlas-g02-claude-{repro,fixed,verify,build}.log`.
- Evidence is under `build/G02ClaudeEvidence/`: manifest, `terminal-navigation.json`, `navigation-evidence.json`, `corrected-question.json`, `corrected-result.json`, transition/event/session records, and before/fixed/history screenshots. All fixture sessions were explicitly stopped after checks; workspaces and data remain retained. Claude clears its interactive screen on exit, and the stopped view rendered the exit/resume message; persistent conversation transcripts are not claimed. Existing automated shell history, alternate-screen, input/query, scroll/selection and lifecycle checks still pass. No Release build or eight-session pressure run was performed.
- G02 is complete and G04 is eligible with GPT-6.1 Sol / High+ or GPT-6 Astra / High+. G07/G09 remain dependent on their earlier tasks.

### G04 contextual session inspector validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched full implementation. The contextual inspector uses explicit session IDs; Terminal/Changes tabs, opaque file choices and native diff scroll survive switching/closing within the running app. Expansion keeps the dock visible and collapse restores the canvas. Session actions stay in a compact menu. Runtime ownership, provider behavior and exact creation baselines are unchanged.
- Six production-model/AppKit fixtures pass, including a deliberately delayed response that ignores cancellation, superseded generations, forged response identities, stale successful results on failure, per-session presentation preferences, both scroll axes through destruction/refresh, and removal during an in-flight request. Run `bash scripts/test_session_inspector.sh` independently.
- Full `./scripts/verify.sh`: **347 passed** (218 ISO, 15 runtime units, 34 runtime integration, ten inventory graph, fourteen JavaScript graph, 30 Core, six layout workspace, six inspector, 14 Terminal). Formatting/strict Clippy passed; four inherited ISO stress checks remain opt-in.
- Separate native Debug candidates: `build/GraphWorkspaceG04/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g04fixture`) and `build/GraphWorkspaceG04Minimum/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g04minimum`). The final source builds under both identities. Debug-only fixture preference `atlas.g04MinimumWindow` selects 1120 × 720 initial content size; it is set only for the minimum fixture identity.
- Two disposable shells retained A PID 902/marker `retained_a` and B PID 2091. B project focus preserved A's review. A restored `long.txt` at visible line 221 after B selection and expansion; B showed its own baseline/edit. Closing details produced no stop/interrupt and both original PIDs remained alive. Returning to Terminal preserved A's history and in-memory marker. Binary review was inspected.
- Minimum fixture's native window frame was 1120 × 752 including title bar, giving 1120 × 720 content. The expanded diff was usable with its conflict and truncated-preview notices; collapsing restored canvas and dock. Its compact menu's Stop action targeted the fixture session. Failed resize gestures are excluded from sizing evidence.
- Evidence: ignored `build/G04Evidence/` manifests, before/after lifecycle records, restored-scroll/terminal, binary, expanded, and minimum-size screenshots. Logs: `/tmp/atlas-g04-{build,minimum-build,inspector-tests,verify}.log`. The fixture apps were quit and their shells stopped; workspaces/data remain for review. Original Atlas remained running and its active sessions were untouched. No paid provider or Release build was run.
- G04 is complete. Shared scheduling/coalescing/cache budgets remain G07; no persistence of detail preferences across full app relaunch is claimed. G07 implementation and review accept GPT-6.1 Sol or GPT-6 Astra / High+.

### G07 shared refresh and overlay validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched implementation and separately tagged review. The app owns one bounded inspection coordinator/queue on its existing runtime client; views consume cached graph, changes, diff, and membership. Admission permits two executing requests and 64 pending keys with one forced follow-up per key, selected priority, and background project fairness. Snapshot, terminal I/O, and control bypass inspection admission. Runtime/session/provider contracts are unchanged.
- Run `bash scripts/test_inspection_coordinator.sh` for eleven production-model fixtures: admission/coalescing/fairness, invalidation without premature slot release, three projects/eight sessions without redraw requests, selected review and stale graph isolation, workspace-only/exact overlap attribution, byte limits and selective history, staged logical regrouping, old revision rejection, pagination/cooldown, error accounting, and actual RuntimeClient control under blocked inspections. Five new Core attribution checks cover raw-byte identities, project namespace, same-directory unknown files, regrouping, potential overlap, and malformed/session-mismatched records.
- Full `./scripts/verify.sh`: **363 passed** (218 ISO, 15 runtime units, 34 runtime integration, ten inventory graph, fourteen JavaScript graph, 35 Core, six layout workspace, six inspector, eleven coordinator, fourteen Terminal). Formatting/strict Clippy pass. Four inherited ISO stress checks remain opt-in. Existing inspector/terminal/navigation checks pass with the centralized scheduler.
- The real runtime fixture uses three disposable repositories/eight real PTYs and two blocked Git workers, configured through fixture-only FIFO includes. Input, snapshot, and the explicitly selected Stop complete in **0.835 seconds** while scans remain blocked. Seven other sessions stay running until fixture cleanup; source contents/index are unchanged and Git configurations are restored. No paid provider is used.
- Final separate-identity Debug build succeeds at `build/GraphWorkspaceG07/Build/Products/Debug/Atlas.app` with bundle `dev.thenoonlight.atlas.g07fixture`. Native acceptance uses three disposable source projects and two live shells. A shows one attributed edit plus one same-folder workspace-only new file; dock/review both show two. B restores its own one-file diff and exact baseline. Focus C leaves selected session details intact. Closing/reopening/switching tabs retains original A PID 61582/marker `kept_a` and B PID 63390/marker `kept_b` without stop/interrupt events. Source repositories remain clean and creation commits unchanged.
- Evidence: ignored `build/G07Evidence/` manifest, shared map/dock/review screenshots, retained terminal screenshots, lifecycle/source and cleanup JSON. Logs: `/tmp/atlas-g07-{verify,build,inspection-tests,core,inspector-regression}.log`. Only the fixture app is quit and its shells stopped; data/workspaces remain retained and the original Atlas stays running. No Release rebuild or active user-session test is performed.
- G07 is complete. Native fault injection/regrouping is not claimed; these are coordinator fixtures, with the blocked-scan check exercising the real bridge. Cache byte estimates are bounded accounting, not measured RSS. G09 native graph shell is next with GPT-6.1 Sol or GPT-6 Astra / High+; Luna is scoped to node/toolbar appearance against frozen contracts. The complete graph milestone remains pending.

### G09 native graph shell validation (2026-10-02)

- User-declared GPT-6.1 Sol / High matched G09 full implementation; no override/delegation. The root now uses a native canvas, scoped project groups, toolbar, optional rail, 64-point global dock, and resizable area/evidence/session details. Pan/scroll, anchored zoom, node dragging, scoped Arrange, offscreen culling and project collapse use the existing app-owned world geometry. Demos are excluded from live lists. New task validates an explicit project; global draft/history search opens the existing launch/session interfaces.
- `bash scripts/test_graph_shell.sh` runs seven production-model fixtures: scope/collapse/empty-group culling, rendered edge hit testing at three scales, neighbors and selection/expansion ownership, 6,000-node/5,994-edge projection, shared evidence admission and on-demand paging, stale/forged replies, and repeated cursor failure retaining data. The stress viewport exposes 20 area controls; projection is about 6 ms on this arm64 Mac, not a frame-latency measurement. A new Core regression verifies independently arriving projects remain separate without moving existing nodes. Native snapshot-driven graph expansion failed a model check before the `.none`-only reconciliation fix and passes afterward; `/tmp/atlas-g09-expansion-repro.log` records the failing run.
- Final `./scripts/verify.sh`: **371 passed** (218 ISO, 15 runtime units, 34 runtime integration, ten inventory graph, fourteen JavaScript graph, 36 Core, six layout workspace, six inspector, eleven coordinator, seven graph shell, fourteen Terminal). Formatting/strict Clippy pass; four inherited ISO stress checks remain opt-in. Actual eight-PTY control under two blocked Git inspections remains responsive in 0.839 seconds.
- Final Debug builds: `build/GraphWorkspaceG09/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g09fixture`) and `build/GraphWorkspaceG09Minimum/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g09minimum`). The minimum identity alone has `atlas.g04MinimumWindow` set, selecting 1120 × 720 content in an observed 1120 × 752 native frame. Both contain the final source; no Release rebuild or original-app replacement is performed.
- Default native acceptance covers zero/one/three project graphs, a disconnected area, Add project, explicit-project Shell draft creation/launch, source files and actual edge evidence, viewport pan, persistent node drag, scoped Arrange, review resize/expand, and three concurrent Shell sessions. A1 PID 98828/marker `retained_a1`, A2 PID 99470/marker `retained_a2`, and B PID 239/marker `retained_b` survive all checked navigation. Two A sessions appear together in `src/client`, with an honest potential-overlap notice; A1's new file remains workspace-only. A direct edge click displays `../server/b.js` at `src/client/a.js:1:23`. Creation commits and source repositories remain unchanged.
- Final-source minimum native acceptance verifies separated project groups, a real 36-area/180-import dense/cyclic graph, long labels, culling, zoom, collapse/expand, selected neighbors and full-width graph details persisting through polling. Command-F/query/Return selects an offscreen area. A disposable Shell PID 56808 retains marker `retained_min` through full-width diff review; toolbar/dock remain visible and baseline `68d2ffad97…` matches its creation record. Workspace/control actions remain reachable through the explicit session menu. Primary concurrent-session acceptance preceded the final layout/presentation fixes; the minimum run verifies corrected final-source behavior.
- Evidence is in ignored `build/G09Evidence/`: manifests, screenshots, gesture/layout and native group-bound records, source checks, and before/after lifecycle data. Logs: `/tmp/atlas-g09-{verify,build,minimum-build,shell-tests,inspection-tests,expansion-repro}.log`. A preliminary picker interaction registered an unintended real repository in fixture metadata; that entry was removed before live-shell acceptance, without source edits/provider launch, and is not counted as acceptance. Fixture-only quit stops all four native test shells; data/workspaces remain retained and original Atlas remains running. No paid provider or active user-session test was performed.
- G09 is complete. Manual/saved overlapping placements are preserved until Arrange; simple routes may cross nodes/share segments. Full keyboard/screen-reader acceptance, editable logical membership and declared relationships, scoped task metadata and final architecture acceptance remain later work. Next single task is G10 with GPT-6.1 Sol or GPT-6 Astra / High+; the full graph milestone remains pending.


## G10-A retained-index implementation — October 2, 2026

- Implementation verified on user-declared GPT-6.1 Sol / High; separate Astra architectural review remains pending. Follow the execution-guide handoff for model checks and next task.
- Index state is reconstructible and isolated from session storage. Delete/rebuild only `graph-cache-v1` if needed; never reset `atlas.sqlite3`/ISO records to recover an index. V2 pages retain published generations; overviews reconcile source changes. Explicit Refresh now requests full content reconciliation. Grouping and parser scope are unchanged in this task.
- `./scripts/verify.sh` passes 382 checks, including seven new black-box retained-index cases and four new runtime watcher/publication cases. Four inherited ISO stress checks remain opt-in. The eight-PTY inspection fixture and Terminal PID/marker transfer acceptance also pass.
- Private Debug candidate: `build/GraphWorkspaceG10A/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g10afixture`), build and deep/strict signature verified; not launched. Production app/runtime were not quit or replaced. Logs: `/tmp/atlas-g10a-{verify,build,index,runtime-units,core,inspection}.log`.
- See PROTOCOL.md for cache/generation/cursor limits, notification recovery and v1 compatibility. This does not claim native visual acceptance, compiler/language expansion or provider/Git activity integration.


## G10-A Astra architecture review — October 2, 2026

- Reviewed and repaired on user-declared GPT-6 Astra / High. G10-A is complete; next task is G10-B logical roots/hierarchy and editable primary membership.
- Repairs cover cached-page access during refresh, stable identity refusal, project-bound cache payloads, descriptor-anchored cache writes/pruning, buffered save/retry, bounded asynchronous removal, immutable retained publication times and complete v2 byte accounting. Analysis coverage exposes persistence warnings.
- Full verification passes 390 checks; four inherited ISO stress checks remain opt-in. The subsequently strengthened cold-initialization concurrency assertion passes its focused rerun. Eight resident detail samples are 23.2–23.7 ms; eight-PTY slow-scan input/Stop/snapshot acceptance takes 0.844 seconds.
- Separate Debug candidate `build/GraphWorkspaceG10AReview/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g10areview`) builds and passes deep/strict signature verification. It was not launched, and production Atlas was not replaced. Logs: `/tmp/atlas-g10a-review-{verify,build,units,index,cold-concurrency}.log`. See the execution-guide review handoff for findings, limits and next model tags.


## G10-B source groups and editable membership — October 2, 2026

- Implemented and reviewed on user-declared GPT-6.1 Sol / High; both task model checks match. G10-B is complete, with G10-C as the next single item.
- Real read-only PixelPane inventory now exposes 16 areas across its current 193 files, including Panel, API, Actions, AgentRuntime, AgentKernel and Observability. Source folder context remains distinct from compiler target evidence. No source build/scripts or provider were invoked.
- Schema 2→3 adds authoritative logical UUID/name and single-primary overrides, expected revision checking, unresolved path preservation and explicit metadata reset. Historical graph generations stay immutable; regroup reuses extracted references. The native area editor uses the existing bounded membership queue and preserves source files and sessions.
- Final `./scripts/verify.sh` passes **404 checks**, including 11 new grouping integrations and saved-placement through rename. Four inherited ISO stress checks remain opt-in. Final Debug build/signature: `build/GraphWorkspaceG10B/Build/Products/Debug/Atlas.app`, bundle `dev.thenoonlight.atlas.g10bfixture`.
- Native isolated acceptance moved a running shell's change badge Panel→Interface through file assignment/rename, retained its PID/creation baseline, showed an unresolved source rename and restored it, then checked persistence and automatic area selection after rebuilding/relaunching the fixture. Only the disposable fixture session was stopped. Production Atlas and observed runtime/supervisors remained alive; no production relaunch, paid provider, Release build or full keyboard/minimum-window acceptance is claimed.
- Evidence is retained under ignored `build/G10BEvidence/`; final logs `/tmp/atlas-g10b-{verify,build}.log`. See PROTOCOL.md and the execution-guide handoff for limits, migration, model checks and unperformed acceptance details.

### G10-H2 observed coverage (October 3, 2026)

- Implementation is verified on user-declared GPT-6.1 Sol with last-confirmed High effort; required Astra / High+ contract review remains pending. See the G10-H2 handoff for model provenance and limits.
- `python3 scripts/test_scope_coverage.py` runs seven bounded private-runtime fixtures (one skips unless `ATLAS_PREVIOUS_RUNTIME` points to an archived actual prior binary). The final gate set that environment and passed all seven, within **571 integrated checks**. Core's real bridge negotiates the additive capability and verifies retained-generation decoding; four new Core contract checks exercise legacy fallback, accounting, version/generation/project validation and metadata bounds.
- Separate final Debug build/signature passes at `build/GraphWorkspaceG10H2Final/Build/Products/Debug/Atlas.app` (`dev.thenoonlight.atlas.g10h2final`). Native acceptance uses private data and a disposable mixed repository, 1120×720 content, keyboard disclosure/close, selected area/inspector, and Shell PID/marker/unsent-input continuity. Evidence/logs are in `build/G10H2Evidence`; production was not replaced or relaunched.
- Initial LaunchServices fixture startup timeouts and duplicate instances are recorded as an unresolved observation; single direct fixture launch and bundled-runtime probe succeed. No general startup repair is claimed. New coverage reporting does not change source grouping or resolve additional languages/import forms. See PROTOCOL.md for negotiation and bounds.

### G10-H2 contract review completion (October 3, 2026)

- User-confirmed GPT-6 Astra / High matched the tagged review and implementation alternative. Review repairs cover real extension boundaries, setup.py/source and versioned Swift manifest attribution, retained Swift failures under scope exhaustion, bounded native decoding and honest truncated summaries. Opaque coverage aggregation settings invalidate only reporting, preserving parsed-file reuse. No resolver/grouping behavior is expanded.
- The final gate passes **580 checks** with both `ATLAS_PREVIOUS_RUNTIME` and `ATLAS_PREVIOUS_COVERAGE_RUNTIME` set to archived real binaries. The second optional fixture exercises an actual original-H2 coverage-cache upgrade; default runs skip that compatibility fixture when no archive is supplied. The dense reference-count check exercises 4,830 imports and actual overview pruning. See `build/G10H2ReviewEvidence` for failures before repairs, final logs/counts and acceptance metadata.
- Final-source native Debug/signature checks pass using `dev.thenoonlight.atlas.g10h2review`, isolated data, minimum-size keyboard/details and a live Shell retaining PID/marker/input/session baseline. The original production app/runtime remain alive. The required H2 contract review is complete; public packaging, the recorded LaunchServices fixture timeout observation and additional adapters remain separate work.

### G10-D1 exact CommonJS inputs — October 3, 2026

Implementation is verified on user-declared GPT-6.1 Sol / High; the required Astra / High+ resolver review remains pending. Direct literal top-level require calls in .cjs/non-module .js now produce exact local file-input evidence and native provenance labels. Conservative binding exclusions and explicit extension-search omissions prevent the reproduced escaped-binding, wrapper-arguments and ignored-priority false connections. Full acceptance passes 594 checks plus an isolated Debug build/signature check. The real cache-upgrade fixture requires `ATLAS_PREVIOUS_COMMONJS_RUNTIME` pointing to `build/G10D1Evidence/previous-runtime`; retain the existing H2 archive variables for their separate upgrade checks. Evidence and the exact supported subset are recorded in the execution guide and protocol. Production was not relaunched; native CommonJS evidence interaction and Release validation remain unperformed.

### G10-D1 resolver review — October 3, 2026

Required review is complete on user-declared GPT-6 Astra / High. The final gate (`build/G10D1ReviewEvidence/verify-final-2.log`) passes 597 checks, including 17 CommonJS fixtures. Shared syntax caches no longer retain source-extension decisions; exact known older caches reparse affected CommonJS observations while retaining other extraction and published pages. Corrected JavaScript coverage descriptions use an independent aggregation marker. A parallel-session test now awaits the shell's post-write marker before reading its file.

For all actual archive checks, run `scripts/verify.sh` with `ATLAS_PREVIOUS_RUNTIME=build/G10H2Evidence/previous-runtime`, `ATLAS_PREVIOUS_COVERAGE_RUNTIME=build/G10H2ReviewEvidence/previous-coverage-runtime`, `ATLAS_PREVIOUS_COMMONJS_RUNTIME=build/G10D1Evidence/previous-runtime` and `ATLAS_PREVIOUS_COMMONJS_REVIEW_RUNTIME=build/G10D1ReviewEvidence/previous-runtime` (absolute paths recommended). Without archives, their explicitly optional fixtures skip; do not claim cache-upgrade acceptance from such a run.

Separate-identity Debug native acceptance verified located evidence, Imports filtering, configuration proof and corrected coverage limits using a disposable Git repository/private data at minimum window width. Screenshots and accessibility evidence are retained in `build/G10D1ReviewEvidence/`. Both this build and the reviewed candidate staged under `build/Current` pass deep/strict signature verification. Production was not relaunched. Full accessibility, Release distribution, network-filesystem and real provider/permission validation remain separate.

## Go package adapter acceptance (G10-E2)

`scripts/test_go_graph.py` runs 26 private-runtime synthetic Git fixtures for local module/workspace inputs, all observed package-member locations/proof, ambiguity/exclusions/internal ancestry, configuration/source/inventory invalidation, restored mtime, regrouping/restart, unchanged retained evidence and live-shell PID/marker/input continuity. Set `ATLAS_PREVIOUS_GO_RUNTIME` to an archived actual pre-E2 runtime to exercise the cache upgrade. That fixture requires only three new Go reads, unrelated extraction reuse and immutable historical pages; absent archive input explicitly skips that one check. Set `ATLAS_PREVIOUS_GO_REVIEW_RUNTIME` to the actual initial-E2 archive to seed a previously admitted conditional package: the upgrade rereads exactly four Go inputs, removes that relationship, reuses web analysis and preserves old evidence/membership through restart. Both archive tests explicitly skip when their inputs are absent. The shared corpus independently requires one Go workspace relationship with its import/package declaration positions and all three configuration proofs.

Six runtime units enforce strict configuration/escape handling, cumulative retained-import limits, scan/time/nonregular attribution and the configuration boundary cap. Core presentation checks keep Go inputs in Imports with explicit unverified-build provenance. Production runtime/session paths are untouched; native acceptance uses `dev.thenoonlight.atlas.g10e2fixture`, a disposable Git repo and `ATLAS_TEST_DATA_DIR`. Go builds and repository programs are not executed by indexing. The Astra resolver review covers module-path internal access, legacy build-tag whitespace, vendor workspace roots, requirement major versions and Go literal escapes; this adapter does not complete the public-release milestone.


## Rust input adapter acceptance (G10-E3)

`scripts/test_rust_graph.py` runs 25 private-runtime synthetic Git fixtures for local module/crate roots, nested filename rules, use-prefix positions, aliases/renaming and declaration/Cargo proof; forbidden attributes/macros/conditionals/custom builds, binding and ownership ambiguity, nested Cargo boundaries, outside/ignored/nonregular inputs, incremental edits/restored mtime, rename/ignore/deletion, regrouping/restart, old pages and a real disposable shell’s PID/marker/identity/input continuity. Six runtime units cover incomplete ownership traversal, syntax/configuration subsets, shared retained references, source-attributed resource/configuration limits, path normalization and bounded pending inputs.

Set `ATLAS_PREVIOUS_RUST_RUNTIME` to an actual archived pre-E3 binary. The upgrade seeds inventory/web evidence, rereads exactly three Rust/Cargo inputs, reuses unrelated extraction, preserves old evidence/files and survives restart. Missing archive input explicitly skips that fixture. The shared Rust corpus independently requires one located Cargo path-dependency crate input with source/target/workspace proof. Existing mixed Rust without a supported explicit edition is partial with withheld relationships. Native acceptance uses dev.thenoonlight.atlas.g10e3fixture, disposable Git and private ATLAS_TEST_DATA_DIR. Required Astra resolver review is separate from implementation verification.

G10-E3 resolver review adds failing-before regressions for unsupported raw aliases, invalid Cargo versions, and a truncated ownership walk that previously concealed shared ownership. Pinned semver 1.0.28 validates package versions and dependency requirements; it does not resolve or fetch external crates. Set `ATLAS_PREVIOUS_RUST_REVIEW_RUNTIME` to the actual initial-E3 runtime archive for the rust-v1 → rust-v2 migration: exactly five Cargo/Rust inputs reread, unrelated JavaScript extraction is reused, the invalid alias edge disappears, and historical pages/evidence and restart remain intact. Both Rust archive variables must be configured for the complete gate. Review evidence is in `build/G10E3ReviewEvidence/`.

Final reviewed acceptance passes 660 checks with all eight actual archive variables set and no migration skips. Native review uses `dev.thenoonlight.atlas.g10e3review` and `-atlas.g04MinimumWindow YES` with private data: 1120×760 screenshots include window chrome. Located crate/module proof, conditional omissions and Imports hide/restore pass. Both separate review and staged production-identity Debug builds pass deep/strict signature verification. Production remains running; the staged build is not launched. Full keyboard/VoiceOver, native GUI session continuity and release/distribution acceptance remain separate.


## G11-C Codex metadata implementation — October 3, 2026

Implementation is verified on user-confirmed GPT-6.1 Sol / High; required Astra lifecycle review remains pending. Codex CLI 0.160.0 capability probes gate invocation-only hooks and literal prompt submission with normal hook trust. Metadata covers tools, observed approvals and root turn boundaries. Codex file-read/edit/search badges, inferred shell/patch activity and authentication/question classification are unsupported. Normal provider permissions and runtime ownership are retained. The exact subset and bounds are in PROTOCOL.md and the execution-guide handoff.

Final integrated verification passes **679 checks**, formatting and strict Clippy, with all nine actual archive inputs and no migration skips. Add `ATLAS_PREVIOUS_CODEX_RUNTIME="$PWD/build/G11CEvidence/previous-runtime"` to the existing eight archive variables for the complete gate; missing archive configuration explicitly skips only that focused old-runtime fixture. The real reviewed pre-Codex runtime archive hash is recorded in `build/G11CEvidence/acceptance.json`. Focused checks are `cargo test --locked --manifest-path Runtime/Cargo.toml codex::` and `python3 scripts/test_codex_activity.py` with that variable set.

Separate Debug/signature and private native fake-provider acceptance pass at `build/GraphWorkspaceG11C/Build/Products/Debug/Atlas.app`, bundle `dev.thenoonlight.atlas.g11cfixture`. Native minimum-width trust/limitations text, toggle, task launch, working/approval/finished-turn attention and unsent-input inspector close/reopen retain PID 14011 and its memory marker. JPEG/AX/backend evidence is under `build/G11CEvidence/native/`; the fixture was shut down and source Git remained clean. Original production app/runtime 32210/32218 were not interrupted or relaunched; Current remains the reviewed Rust build.

Installed read-only version/help/features and inline configuration parsing were checked, separately from the fake provider. The attempted `--strict-config features` route is unsupported and is not a pass. Real installed hook execution/loading/trust, authenticated turns and actual approval/question/subagent behavior remain unperformed. Required Astra review, full keyboard/VoiceOver, managed-policy/native unsupported-version acceptance, Release distribution, network-filesystem and peak-memory acceptance remain open.


## G11-C Codex lifecycle review — October 4, 2026

The user-declared GPT-6 Astra / High selection matched the required review and implementation alternative; no override or delegation. This supersedes the pending-review status above. Review regressions repair false approval clearance, conflicting-ID tracking growth, leaked capability-probe descendants, probes preceding launch validation, incorrect provider labels and per-stage cold-start timeouts. Probes now share one 450 ms deadline, retaining the total budget. The final integrated gate passes **688 checks** with all nine actual archive inputs, zero migration skips and four inherited optional ISO stress tests ignored. The archive command in the implementation entry still applies; review logs and hashes are under `build/G11CReviewEvidence/`.

Private native acceptance on `dev.thenoonlight.atlas.g11creview` verifies waiting/ready labels, unresolved approval after a later tool return, root completion and unsent input across inspector reopening. All seven acknowledgements retain fake PID 10946 and its marker; the fixture is stopped and source Git clean. Both separate review and staged `build/Current` Debug/signature checks pass. The staged app was not launched. Production PIDs 32210/32218 were seen during verification but absent at the final check; no command targeted production shutdown/relaunch, and the cause is unknown.

Read-only installed Codex 0.160.0 `hooks/list` discovers all seven Atlas definitions as enabled, untrusted session flags without a thread or turn. Project-hook coexistence was blocked by normal project trust and is not a pass. No global configuration, credentials, trust records or permissions were changed. Pinned upstream Stop code accepts silent successful output. Real hook execution/trust UI/authenticated turns and actual approval/subagent behavior remain unperformed; Codex file activity is unsupported. Required review is complete, while installed-provider acceptance, accessibility and release checks remain partial. G11-D is the next separate implementation candidate.


## G11-D Git observations — October 4, 2026

Implementation verification on user-declared GPT-6.1 Sol / High passes **713 checks**, formatting and strict Clippy. Required GPT-6 Astra / High+ correctness review is pending. The per-supervisor Git status/Trace2 workers are advisory and independent of provider attention and terminal ownership; see PROTOCOL.md for typed records, identity checks, preservation and resource bounds.

The complete gate now takes ten actual archives: add `ATLAS_PREVIOUS_GIT_RUNTIME="$PWD/build/G11DEvidence/previous-runtime"` to the nine variables documented above. That actual pre-Git reviewed runtime is SHA-256 `ae84f9371cd1119a99c52eb39b8a878d12228008a634a2b3eaa3e2815b9be470`. No migration test skipped in this run; four inherited optional ISO stress checks remain ignored. Focused checks are `cargo test --locked --manifest-path Runtime/Cargo.toml git_activity::`, `swift test --package-path Core`, and `python3 scripts/test_git_activity.py` with the archive variable set. All fifteen Git fixtures pass with real Git and disposable PTYs.

Separate Debug/signature verification passes at `build/GraphWorkspaceG11D/Build/Products/Debug/Atlas.app`, bundle `dev.thenoonlight.atlas.g11dfixture`. Private native shell acceptance verifies Git status/operation metadata, unchanged attention, same PID/marker across unsent-input inspector reopening and a retained creation-baseline diff after commit/status clean. Screenshots are 1120×760 including chrome. The fixture is stopped, its app exited zero and source Git is clean. Evidence/counts/hashes are under `build/G11DEvidence/`. Current remains the reviewed G11-C build; production was not launched or stopped. New Git presentation, broader provider acceptance, accessibility and release checks remain separate.


## G11-D correctness review — October 4, 2026

Required review is complete on user-declared GPT-6 Astra / High, with no override or delegation. Five reproduced findings are repaired: skipped trace-config includes, concurrent lifetime-bound overflow, foreign Git metadata borrowing a worktree, false state after filter suppression, and ignored inherited filter configuration. Status explicitly becomes unavailable for tracked clean/process-filter dependencies, including Git LFS; it does not execute those helpers. Structured Trace2 environment proof withholds redirection, while existing tracing remains preserved. See PROTOCOL.md for the reviewed contract.

The final gate passes **721 checks**, formatting and strict Clippy with all ten archive variables, zero migration skips and four inherited ISO stress checks ignored. It includes ten Git units and all 21 real-Git fixtures. The archive command above remains valid; `build/G11DReviewEvidence/previous-runtime` is an additional actual initial-Git binary retained for reproducing review findings, not a replacement for the gate's pre-Git archive. Final logs, counts, source/binary hashes and limits are under `build/G11DReviewEvidence/`.

Final separate review and staged Current Debug/signature verification pass. The Current app was not launched. Final native acceptance uses `dev.thenoonlight.atlas.g11dreview`, private data and a disposable repository at 1120×760 including chrome: redirected Git stays unattributed; normal status/command events, PID/marker/unsent-input retention and the original-baseline diff after a clean commit pass. All four final acknowledgements retain PID 15918. The fixture is closed, source Git is clean and production was neither stopped nor relaunched. Git workspace-card presentation remains the next separate G11-E task; accessibility, broader provider and release acceptance remain partial.


## G11-E Codex/Git presentation acceptance — October 4, 2026

Implementation and review are verified on user-declared GPT-6 Astra / High. The existing activity feed now drives bounded workspace-card summaries and a session-specific Recent observations popover. No new producer, schema, trust, permission or dependency was introduced. Keep provider file evidence, historical tool/Git metadata, authoritative lifecycle and creation-baseline changes distinct.

The full gate passes **728 checks** (87 runtime, 218 ISO, 294 Python, 69 Core, 46 actual app-fixture PASS assertions, 14 Terminal), using the same ten archived runtimes and four inherited optional ISO ignores. Six new Core projection tests and the app tall-card geometry regression cover the new behavior. `build/G11EIntegrationEvidence/verify-command.sh` records the complete invocation and `acceptance.json` records hashes/evidence. Final isolated native acceptance uses two labeled demo providers with real Git; identity/PID/unsent input, filter-unavailable recovery, committed baseline diffs and source positions are preserved. Both fixtures were stopped explicitly. Current was built and signature-verified without launch. Popover content was verified through AX; the screenshot API omits its pixels. Actual installed-provider execution, full accessibility and distribution acceptance remain separate.


## G11-F scope and keyboard acceptance — October 4, 2026

Implementation and tagged review match user-declared GPT-6.1 Sol / High, with no override or delegation. Optional target areas are captured context rather than a sandbox or observed file membership. Scope travels through atomic draft persistence and immutable session JSON without changing schema 4; observed prompts append labeled JSON after literal instructions. Requested tasks appear separately from observed agents and remain reachable before changes. Use Command-N for creation, Command-P/F for workspace search, Command-1 for terminal focus, Command-2 for review, Command-Shift-I for searchable attention, Command-Shift-A for all tasks and Command-Shift-W to close details.

The complete gate passes **740 checks**: 87 runtime, 218 ISO, 301 Python, 74 Core, 46 actual app-fixture assertions and 14 Terminal. Supply the ten previously documented archive variables plus `ATLAS_PREVIOUS_SCOPE_RUNTIME="$PWD/build/G11FEvidence/previous-runtime"`. The actual pre-scope runtime hash is `40fd2193d8f788783c5d9d6cd22a74625548ed0eb1d8b065476b517bf1f0f667`. `build/G11FEvidence/verify-command.sh` records the full invocation, with `RUST_TEST_THREADS=1` after an existing capability-probe timing check failed under concurrent execution; that focused check also passed alone. No migration checks skipped; four inherited optional ISO stress checks remain ignored. The initial focused scope run used the stale debug executable before rebuilding and failed; its log remains distinct from the passing run.

Final native acceptance uses `build/GraphWorkspaceG11FReview/Build/Products/Debug/Atlas.app`, bundle `dev.thenoonlight.atlas.g11freview`, disposable Alpha/Beta repositories and private state. Two unscoped shells (PIDs 55624/56721) and a demo Claude provider (PID 60980) retain their identities and memory markers through keyboard review/attention/search and unsent input. Questions are answered in the retained terminal; historical scope remains unavailable after a temporary source rename and recovers after restoration. All sources finish clean with unchanged HEADs. The final fixtures were stopped explicitly and the app exited zero. Reviewed and Current Debug builds pass strict signatures; Current was not launched. Evidence/counts/source/binary hashes are in `build/G11FEvidence/acceptance.json`.

Limits: demo hooks establish app routing, not installed-provider/authenticated/trust acceptance. VoiceOver, full accessibility and release/distribution checks remain G12/separate work. The first-round shell exit briefly displayed a `session has no running process` alert; retained exit/history were correct. G12 should investigate that terminal shutdown race. One rapid harness sequence typed a search into the shell before the sheet took focus; final checks waited for the accessibility state before typing. The screenshot API omits popover pixels, so those contents/focus use AX evidence. No production Atlas/runtime was observed at entry/final checks or targeted for shutdown/relaunch; no paid request, trust, permission, dependency or global model change was made.
