# Repository systems map — execution plan (tickets)

**Status: revised October 12, 2026 by the second plan review; implementation
pending.** This is the single authoritative plan for redesigning the map. Each
ticket below is written to be completed by one Claude Opus agent session with
no other context: its *Ground truth* section lists facts verified by reading
source in this review (file:line anchors at baseline `bda34ab`), its *Work*
section says what to build and where, and its *Pass* section is the completion
contract. [The second review](REPO_SYSTEMS_MAP_REVIEW_2.md) records findings and
the user decisions that shaped this revision; [the first review](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md)
and [the research plan](REPO_SYSTEMS_MAP_PLAN.md) retain earlier evidence and
rationale. The pre-revision plan is preserved at
`git show bda34ab:docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md`; §8 maps its IDs.
[AGENTS.md](../AGENTS.md) and [WORKTABLE.md](WORKTABLE.md) retain authority over
execution rules, reviews, process ownership and release gates.

**Outcome:** one native, automatic systems map that explains a repository's
declared applications, components and evidenced connections at a glance, shows
what agents are touching, lets the user scope tasks from it, and exposes source
evidence as they explore. Deterministic local analysis is the foundation. There
is no "old map" and "new map": the existing map is redesigned in place.

## 1. Decisions that are settled

From the user (October 12 interviews and the second review). Not reopened here.

| Decision | Answer |
| --- | --- |
| Scope | Diverse local repositories through composable manifest/language/framework/deployment adapters. Honest structure when semantics are unsupported. Local analysis only; no AI in facts, grouping or layout. |
| Automatic | No manual grouping, relationship editing or node positioning. The legacy area editor and declared roles are **removed** once map-based task context exists (SM13); their stored data is preserved, never applied. |
| Evidence | Draw only relationships proven by source/configuration. A configured endpoint is not traffic; an import is not data flow; a name is not a role. |
| Determinism | Same repository bytes + same analyzer/layout/view versions ⇒ same completed map. Nothing from host environment, installed tools, UUIDs, timing or navigation history enters canonical input. |
| Layout engine | **ELK in a signed JavaScriptCore helper is primary; the native engine is measured on the same fixtures as a real fallback (SM02).** |
| Overview shape | Systems are fixed-size cards with component previews rendered *inside* the card; only focus scenes use nested layout. (Research: every compound ELK layout shrank text below 8 pt; the only readable overview was flat.) |
| Priority stacks | Checkpoint A must map **Python + Compose, TypeScript/Node, Swift + Rust** well, with declarations for every family Atlas already parses; "as many as possible". Go + Kubernetes follows in Checkpoint C. |
| Agent overlay | Per-entity changed-file badges and session cards are part of **Checkpoint A**. |
| Release coupling | **v1 public release waits for Checkpoint C** (the full redesign: visible map, task context, refresh-on-change, TypeScript/Swift/Rust/Go depth). The release-readiness queue (launch delay, notices, notarization) continues in parallel. |
| Model | Implementation, scoped UI and independent review of SM tickets target **Claude Opus 5.5 / high**. Each ticket gets a fresh Opus subagent review that did not implement it. This supersedes the earlier Sol tags for map work only. |
| Storage | Project changes stay in `Documents/atlas`. Corpus checkouts, probes and helper evidence stay in `Documents/helpatlas`. The user frees disk before implementation (828 MiB free at review end); agents do not delete worktrees or evidence for space. |
| Foundation | Preserve the October UI repairs, provider sessions, ISO workspaces, creation baselines, permissions, historical task context and repository identities. No push, publication or production launch without instruction. |

## 2. Ground truth that shapes every ticket

Verified by read-only inspection in this review. Tickets cite these by number.

| # | Fact | Anchor |
| --- | --- | --- |
| G1 | App↔runtime transport is newline-delimited JSON. Request frames are capped at **64 KiB** (`read_frame` stops at 64 KiB); replies have **no size cap**. Requests use `deny_unknown_fields`. | `Runtime/src/protocol.rs:7,54-75`, `Core/Sources/AtlasCore/RuntimeClient.swift:131` |
| G2 | The Swift client treats a timeout on **any method outside** `inspectionMethods` (7 methods) or the activity/workspace sets as fatal: it closes the runtime and every session. Inspection methods get two wire slots, duplicate refusal and a local-only timeout. | `RuntimeClient.swift:40-43, 190-204` |
| G3 | `atlas-runtime` picks its mode from `argv[1]` by hand: `serve`, `supervise`, `workspace-create`, `merge-output`, `claude-event`, `codex-event`. A new subcommand is a new match arm. | `Runtime/src/main.rs:44-60` |
| G4 | The one-shot child template is `workspace-create`: `current_exe()` + `process_group(0)`, one JSON line on stdin, stderr capped at 8 KiB, **stdout capped at 16 KiB**, a 45 s deadline in the control loop, and `Runner::drop` SIGKILLs the process group. | `Runtime/src/server.rs:569-615, 1465-1477, 53-76` |
| G5 | Inspection jobs are **threads**, not processes; cancellation can only kill admitted Git children, and `Job::drop` does not join. A CPU-bound parser cannot be cancelled. | `Runtime/src/inspection.rs:79-114` |
| G6 | The runtime refuses a third concurrent inspection; 13 methods share that lane (map, graph×3, changes, diff, preflight, workspace×7). The client queue also runs two. | `Runtime/src/server.rs:693-695, 1382-1400`, `Atlas/Models/InspectionQueue.swift:80-179` |
| G7 | The constrained Git reader strips `GIT_*`, sets `GIT_OPTIONAL_LOCKS=0`, `GIT_TERMINAL_PROMPT=0`, `GIT_LITERAL_PATHSPECS=1`, `GIT_NO_LAZY_FETCH=1`, passes `-c core.fsmonitor=false -c core.hooksPath=/dev/null`, blanks clean/process filters, caps output at 4 MiB. It keeps `HOME`, so global config and `core.excludesFile` apply. Caller args follow `-C root`, so `-c core.excludesFile=/dev/null` can be passed by callers without changing the reader. | `Runtime/src/review.rs:22-93, 275-390` |
| G8 | Inventory is `ls-files --cached --others --exclude-standard -z` minus `--deleted`, BTreeSet-sorted, capped at 50,000 files. | `Runtime/src/code_map.rs:75-93` |
| G9 | The graph scan already re-checks root dev/inode, HEAD, `ls-files --stage`, the path list and per-file stamps before publishing and bails on change. | `Runtime/src/graph.rs:709-726` |
| G10 | The graph revision hash includes diagnostics, and language adapters emit diagnostics when wall-clock budgets (3 s per adapter, 100 ms per file) expire, so the revision can depend on machine speed. Do not reuse that publication path. | `Runtime/src/graph.rs:693-698`, `rust_index.rs:315,487,518-525` |
| G11 | The graph cache is JSON under `<data>/graph-cache-v1/`, SHA-256 checksum line, tmp + rename + fsync, 64 MiB cap, directory-fd anchored. SQLite (`atlas.sqlite3`, schema v5) holds `projects`, `drafts`, `sessions(data JSON)`, `graph_configuration`, `metadata`, etc. | `Runtime/src/graph_cache.rs:17-146`, `Runtime/src/database.rs:303-335` |
| G12 | The FSEvents watcher only collects hints; re-indexing is **pull-only** on the next `project.graph` request (150 ms debounce, 1 s settle, forced full re-read every 60 s). Nothing is pushed to the app. | `Runtime/src/graph_index.rs:58-121, 449-469, 587` |
| G13 | `TaskScope` (Rust and Swift) accepts 1–16 areas whose IDs are `dir:|logical:|module-family:` + `<project>:` + `[A-Za-z0-9_-]`, ≤ 4,096 bytes, names ≤ 256 bytes, JSON ≤ 16 KiB. The prompt suffix is appended only when `integration` is set. Draft scope lives in `metadata` under `draft_scope:<id>`; session scope and `effective_prompt` live inside `sessions.data`. | `Runtime/src/task_scope.rs:21-57`, `Core/Sources/AtlasCore/TaskScope.swift:17-33`, `Runtime/src/server.rs:205-213, 422-429` |
| G14 | A bounded OpenStep plist parser for `project.pbxproj` already exists (comments, strings, dicts, arrays, node cap). `toml` 0.8.23, `sha2`, `notify` 8.2, `tree-sitter` 0.26.3 with JS/TS/HTML/CSS/Swift/Python/Go/Rust grammars are present. **No YAML, plist, Dockerfile or regex crate** is present; `serde_yaml` is deprecated upstream. | `Runtime/src/swift_modules.rs:33-130`, `Runtime/Cargo.toml` |
| G15 | Existing concepts to reuse, not duplicate: area IDs `dir:/logical:/module-family:`, `Edge{id,source_area_id,target_area_id,kind,evidence_count,evidence_sample}`, `Evidence`, `DeclaredRole` (user-only), `graph_coverage`. Nothing in `Runtime/src` mentions systems, architecture, entities or relations. | `Runtime/src/js_index.rs:33-61`, `graph_config.rs:13-27` |
| G16 | The map is SwiftUI + AppKit, no Metal. A `Canvas` draws groups and edges (hit-testing off, AX hidden); area nodes are SwiftUI `Button`s; input goes through `CanvasGestureView` (`NSView`). `GraphLayout` is flat (no nesting), 200×76 nodes, Kosaraju ranks + shelf packing, saved positions in `graph-layout-v1.json`. Session cards attach to the **project**, in one lane right of all groups; per-area badges come from `WorkspaceAttribution` mapping `session.changes` file IDs to areas via paged membership; unmatched files go to pseudo-area `workspace-only`. | `Atlas/Views/WorkspaceCanvasView.swift:46-77, 212-259, 537-613`, `Core/Sources/AtlasCore/GraphLayout.swift`, `WorkspaceCanvasModel.swift:50-69`, `WorkspaceAttribution.swift:37-67`, `ContentView.swift:431-434` |
| G17 | Zoom range 1e-9…4; wheel zoom `exp(dy·0.04)` (mouse) / 0.015 (⌘-scroll); pinch; two-finger pan; arrows pan 60 pt; +/- zoom; F fits (56 pt padding, never past 1.0); <0.4 shows headers only; ≥0.75 adds node lines; viewport saved per scope with 250 ms debounce. Blank click clears selection; the canvas has no Escape handler (Escape closes the inspector via `.cancelAction`). | `WorkspaceCanvasView.swift:60-67, 454-457, 591-612`, `GraphGeometry.swift:51`, `GraphInspector.swift:38-40` |
| G18 | Only on-screen nodes at zoom ≥ 0.4 exist in the AX tree; edges are not AX elements; there is **no complete accessible outline**. Alternatives: navigator area list, Find (⌘F/⌘P), inspector lists. | `WorkspaceCanvasView.swift:227, 247-248, 561-562`, `ContentView.swift:410-428, 555-575` |
| G19 | Capability negotiation is one-way: `hello` advertises runtime capability strings; the client opts in per request with fields such as `schema_version: 2`. Adding an RPC family touches: a client flag + accessor (`RuntimeClient.swift:298-346`), `InspectionKey` + loader (`InspectionQueue.swift:18-64`), and six coordinator switches (`InspectionCoordinator.swift:232-256, 339-349, 382-440, 583-614`). | as listed; `Runtime/src/server.rs:104` |
| G20 | One Xcode target (`atlas`); no `.entitlements` file anywhere in the project; `ENABLE_HARDENED_RUNTIME = YES`, `ENABLE_APP_SANDBOX = NO`; Release is arm64 / macOS 27.0 with `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`. The runtime is embedded by a Run Script phase calling `scripts/build-runtime.sh`, which `cargo build`s, copies to `Contents/MacOS/atlas-runtime` and signs `--force --options runtime`. There is no precedent for a second executable target; `Tools/SwiftCompilerEvidence` is a standalone, unembedded SwiftPM executable. | `atlas.xcodeproj/project.pbxproj:84,121,133-135`, `scripts/build-runtime.sh`, `docs/R4_RELEASE_HANDOFF.md:59-62` |
| G21 | No JavaScriptCore/WebKit usage exists in the app, Core, Terminal or Tools. | repository grep |
| G22 | Core tests are Swift Testing under `Core/Tests/AtlasCoreTests` (one test target, `platforms: [.macOS(.v14)]`), inline JSON fixtures, fixture root `build/test-fixtures`, run by `swift test --package-path Core` from `scripts/verify.sh`. App-model tests compile with `swiftc` against an AtlasCore dylib (`scripts/test_*.sh`). Existing determinism tests: reversed input, 30 seeded random graphs, 6,000-node stress. | `Core/Package.swift`, `scripts/verify.sh`, `GraphLayoutTests.swift:35-63, 256-280` |
| G23 | Runtime tests are mostly in-module `#[cfg(test)]` (~160); one integration test (`tests/merge_output.rs`) uses `CARGO_BIN_EXE_atlas-runtime`. Fixture repos: `tempfile::tempdir()` + `/usr/bin/git init -q -b main` + user config + commit. They inherit the developer's global Git config. No cold-vs-warm, shuffled-inventory or cross-process determinism tests exist. | `Runtime/src/graph_index.rs:780-807`, `merge.rs:992-1003, 1723-1760` |
| G24 | Research layout facts: elkjs **0.12.0** (`EPL-2.0 OR GPL-3.0-or-later`), `elk.bundled.js` 1,609,707 B, in-process FakeWorker, every layout routed through `setTimeout`; GWT rethrows errors via `$wnd.setTimeout(function(){throw a},0)` and runs a 2 s `Date.now()` watchdog. Needed shims: `global`, `console`, `setTimeout`/`clearTimeout` plus a microtask/timer pump. Options used: `layered`, `RIGHT`, `ORTHOGONAL`, `hierarchyHandling=INCLUDE_CHILDREN`, `randomSeed=1`, `spacing.nodeNode=32`, between-layers 92 (48 compact). **The "shuffled" probe sorted input before ELK saw it, so input-order sensitivity is unproven.** Geometry was compared as raw doubles; outputs carry engine-only `$H` fields. The 1056×428 "fits at 1:1" overview was a **flat** 4-node graph with a childless 280×256 reserved backend box; previews were hand-drawn. No focus-scene fixture exists. No JSC load time, memory or JIT measurement exists. | `helpatlas/repo-map-research-2026-10-12/probes/layout*.js`, `results/layout-*.json`, `research/elkjs/` |
| G25 | `docs/SYSTEMS_DIAGRAM_DESIGN.md` (L02) states "no automatic endpoint/service/database/deployment discovery in the first implementation". This plan supersedes that sentence; the document now carries a banner saying so. | `docs/SYSTEMS_DIAGRAM_DESIGN.md:22` |
| G26 | `CodeMapView` and `LiveCodeMapView` are compiled but unreferenced. | `project.pbxproj`, repository grep |

Corpus facts (pinned in `helpatlas/repo-map-research-2026-10-12/research/corpus-manifest.json`): FastAPI template `7257e60` tracks `.env` (`FASTAPI_ENV=development`, three `changethis`), `compose.yml` + `compose.override.yml` (adds `mailpit`, `playwright` with `PLAYWRIGHT_BASE_URL=http://backend:8000`, published ports, `FASTAPI_ENV: "development"`, `SMTP_HOST: "mailpit"`), Traefik v3.7 with `exposedbydefault=false`, `traefik.enable=true` on backend and adminer; `DATABASE_URL` passes a `mode="before"` validator before `create_engine`. Online Boutique `38e7348`: `skaffold.yaml` → Kustomize `kubernetes-manifests` whose `kustomization.yaml` lists 10 resources and omits `loadgenerator.yaml`; `src/frontend/main.go` has 8 `mustMapEnv` / 7 `mustConnGRPC` calls (`SHOPPING_ASSISTANT_SERVICE_ADDR` is mapped but never connected). Atlas embeds `atlas-runtime` via a script phase and launches it with `Bundle.main.url(forAuxiliaryExecutable:)`.

## 3. Architecture and contracts

```mermaid
flowchart LR
    R[Local repository] --> I[Repository-local inventory]
    I --> W[One-shot analysis worker]
    W --> X[Pure per-file extraction, cached by digest]
    X --> B[Full resolution and binding]
    B --> S[Immutable publication]
    S --> P[Deterministic overview or focus scene]
    P --> L[Signed layout helper]
    L --> C[Native canvas, outline, agent overlay]
    S --> E[Evidence inspector and task context]
```

### 3.1 Fact model and arrow meanings

Capability `architecture_map_v1`. Rust home `Runtime/src/architecture/`; Swift
home `Core/Sources/AtlasCore/Architecture*.swift`. SM03 freezes wire names.

Records: `Entity`, `Relation`, `Evidence`, `Context`, `Coverage`,
`ViewOccurrence`, `Publication`. Entity kinds: `application`, `library`,
`component`, `source_group`, `interface`, `datastore`, `channel`,
`external_endpoint`, `repository`. Every entity declares the repository-relative
**source paths it owns** (sorted byte strings, prefix semantics); the deepest
owner wins. Ownership drives agent overlays and task context. A `source_group`
entity created by the fallback (SM06.0) carries the existing legacy area ID so
that task scoping keeps working before SM12.

| Family | Claim | Default view |
| --- | --- | --- |
| Contains | Declared containment (target membership, workspace member, registration tree, Compose project) | Nesting |
| Builds / packages | Declared artifact construction; never a successful build | Dependency lens, except "packages and serves" inside its application |
| Imports / references | Source or build dependency | Dependency lens only |
| Registers / serves | Resolved framework registration with path/prefix/condition | Inside the application |
| Routes | Resolved proxy/ingress rule binding an entrypoint to a declared service | Interaction, dashed |
| Configured endpoint | An explicit address in a named context resolving to a declared destination | Interaction, dashed |
| Calls | A resolved call site on a resolved client/interface; existence, not reachability | Interaction, solid |
| Reads / writes | A recognized operation plus a proven receiver-to-store binding | Interaction, solid |
| Publishes / receives | Explicit producer/consumer operations and channel binding | Producer → channel → consumer |
| Starts after | Deployment ordering only | Dependency lens only |

Direction runs from initiator to receiver. Configured/routed arrows are dashed
with text; code-proven arrows are solid. Color is never the only signal. Every
relation carries evidence, conditions and context. Unresolved destinations stay
as unresolved interfaces or coverage items. Separate projects never match by
name or port. Aggregated arrows keep member IDs and never merge opposite
directions, protocols or exclusive conditions. A published host port or proxy
entrypoint is an ingress marker; no "User" actor is invented.

Evidence binds to content digest plus byte range. Redact credential fields, URL
userinfo and sensitive query values everywhere. Persisted caches hold validated
facts, safe summaries and digests, never source copies.

### 3.2 Identity, determinism and publication

Four hashes: **input fingerprint** (admitted path bytes, kind/content digests,
repository-local ignore inputs, profile), **semantic revision** (canonical
entities/relations/conditions/contexts/coverage; no timing, roots, UUIDs,
coordinates), **publication ID** (revision + evidence digests/ranges + adapter
versions), **view key** (scene + bins + projection policy + layout engine
profile + JavaScriptCore version + macOS build; a cache key only).

Entity keys are versioned repository-relative qualified identities; the project
UUID stays in the envelope; byte-order sorting everywhere; **no Swift
`Dictionary`/`Set` iteration order may reach any canonical output** (G22 tests
cover this cross-process).

**Inventory admission (G7, G8):** tracked files from the index with working-tree
content, plus untracked files not ignored by the repository's own `.gitignore`
and `.git/info/exclude`, with `-c core.excludesFile=/dev/null`. Never read
untracked or ignored env/credential files. No symlink escape; gitlinks are
submodule boundaries. Record the rule in coverage.

**Budgets:** deterministic byte/file/depth/syntax-node budgets produce explicit
omissions. Wall-clock limits and worker failure produce an *incomplete job* and
keep the last publication; they never publish a prefix as finished.
Declarations are admitted before deeper source analysis.

**Two publications per generation.** The worker emits a *structure* publication
(inventory + declarations + fallback source groups) as soon as it completes,
then the *full* publication. Each is atomic and complete for its tier; the view
shows structure while the full tier runs ("Structure ready. Mapping supported
connections…").

**Consistency (G9):** the worker reads each admitted file once into memory and
digests it. It re-checks root dev/inode, HEAD, `ls-files --stage`, the path list
and stamps before writing; the runtime re-checks HEAD and index after the worker
exits. A change discards the result and schedules a retry (bounded, then
"Repository is changing").

**Caching:** per-file extraction is a pure function of (content digest, path,
adapter ID/version, profile), stored in `<data>/architecture-cache-v1/` with the
G11 mechanics. Resolution and binding always rerun in full.

**Safety:** never execute repository scripts, builds, hooks, interpreters,
plugins, template renderers or installs. Reuse the constrained Git reader. No
network, no host environment or secret expansion. Interpolation stays symbolic.

### 3.3 Adapters, contexts and coverage

Each built-in adapter declares ID/version, input formats, supported API range,
consumed/emitted fact kinds and its deterministic budget. Core validation owns
namespaces, limits, deduplication, ordering and provenance. Shared bounded
value-flow handles literals, assignments, qualified imports, receiver aliases
and explicitly supported helper summaries; unsupported constructs end that
proof chain without suppressing independent facts.

**Compose contexts:** the default context is the first of `compose.yaml`,
`compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, merged with its
`*.override.*` file when present. Profiles are outside the default context.
Other Compose files are separate unpaired contexts. Conditions in code are shown
as text. **Technology catalog:** a pinned, versioned map keyed by exact image
repository (`postgres` → PostgreSQL datastore) with the basis shown; unlisted
images show the reference only. **Coverage** per subproject: declarations
found, interactions supported, unresolved bindings, excluded inputs, freshness.

### 3.4 Scenes and native interaction

Two deterministic scene types over one publication:

- **Overview:** every system as a **fixed-size card** (size bin chosen by the
  number of preview rows, 0–4) showing name, kind/basis line, up to four
  immediate children from the declared containment tree and an explicit
  "+N more" row. Rank previews by registration/entry role, boundary interaction,
  then key. Cards are laid out flat (no ELK hierarchy) with labeled edges.
- **Focus:** one entity's internal graph (nested at most two levels) plus
  bounded boundary ports to external entities. Breadcrumbs, outline and Back.

Semantic zoom changes detail inside the current scene without relayout.
Entering focus is explicit (disclosure, double-click, keyboard, or zoom-into
with hysteresis). Canonical geometry is per scene; camera and selection are
presentation state. Fixed, versioned size and label bins feed layout; native
fonts render inside them and truncate with full text in the outline/inspector.

The FastAPI default-context overview (six services) must fit 1100 × 650 at
≈1:1 with labels ≥ 12 pt. Larger scenes open on a readable entry viewport with
an outline. No fabricated tiers.

Preserve the October repairs (G17): margins, click targets, blank-canvas
deselection, Escape via inspector, focus/All Projects framing, Return-to-send,
graph shortcuts only while the graph has focus. Node dragging is removed;
dragging pans. Session cards are overlays outside canonical geometry, anchored
to the entity owning the task's context (SM09). A complete accessible outline
mirrors the scene (G18 gap).

| State | Copy |
| --- | --- |
| Structure ready, deeper analysis running | "Structure ready. Mapping supported connections…" |
| Unsupported semantics | "Source structure ready. Connections for this stack aren't mapped yet." |
| Unresolved destination | "This connection's destination couldn't be resolved from source." |
| Interrupted update | "Map update didn't finish. Showing the previous map." + Retry |
| Repository changing | "Files changed while mapping. Showing the previous map." (auto-retry, bounded) |
| Stale proof | "This file changed after the map was built." + Refresh map |

### 3.5 Process and protocol boundaries

- **Provider ownership untouched.** No new parser runs inside the `serve`
  process (G5, supervisor SIGTERM-on-exit).
- **Analysis worker:** `atlas-runtime analyze`, one-shot per generation, spawned
  like `workspace-create` (G4): process group, one stdin line, stderr ≤ 8 KiB.
  Because stdout is capped at 16 KiB, the worker writes its facts file atomically
  under `<data>/architecture-jobs/` with a checksum and prints one status line
  (`{status, output, digest, head, index_digest, stats}`). The runtime kills it
  on timeout, cancellation, supersession or shutdown. One worker at a time; one
  pending newest generation per project.
- **Lanes (G6):** analysis never occupies the inspection lane. Completed reads
  are in-memory. Evidence reads that re-check a file use the inspection lane.
- **Protocol:** `project.architecture.refresh/read/children/evidence`. Refresh
  acknowledges quickly, idempotent per generation; reads return the latest
  completed publication plus job status. **Each reply is designed to stay under
  1 MiB via cursors** (G1 has no reply cap but the client decodes in memory).
  **The Swift client must give these methods a non-fatal timeout policy** (G2).
- **Layout helper:** `atlas-layout`, a SwiftPM executable embedded by a second
  script phase (G20 pattern), signed `--options runtime`, hosting pinned ELK in
  `JavaScriptCore`. Launched with `Process` from AtlasCore, PID owned, NDJSON
  one-in-flight, 4 MiB reply cap, lazy start, SIGTERM then SIGKILL on timeout,
  restart on demand. Any JIT entitlement lives on the helper only. No Node, no
  WebKit.
- **Validation:** whitelist geometry fields (drop `$H`), quantize to 0.5 pt,
  then validate IDs, finite coordinates, sizes, hierarchy, endpoints, counts,
  output size and label/boundary margins.

### 3.6 Task context and migration

Legacy `TaskScope` records stay byte-for-byte in drafts and session history and
remain decodable forever. Until SM12, task creation from the map works for
entities that carry a legacy area ID (fallback source groups). SM12 adds
`architecture_task_context_v1`: project ID, publication ID, ≤ 16 entity
selections (kind, name, owned source paths) within the 16 KiB metadata bound,
validated server-side against that publication, persisted once with the draft,
appended as a labeled context block. Historical contexts stay historical.

Old area configurations, declared roles and saved positions are preserved on
disk and in SQLite, never applied. Presentation state for the redesigned map is
a separate versioned document.

## 4. Tickets

Work one ticket at a time; each is one observable result with its own checks
and a fresh Opus review before local integration. Sub-tickets (`.0`–`.3`) are
separately reviewable when they touch process lifecycle, persistence or Git.
"Fixtures" are synthetic minimal repositories built by test code (G23) or
minimal licensed reductions; corpus checkouts stay in helpatlas.

Every ticket inherits: no repository code execution; no `.env` substitution; no
network; disposable fixtures only; affected unit/integration suites plus an
applicable build; handoff with commit, commands, exit status, focused results,
review outcome and unperformed checks; worktable update.

| Stage | Tickets |
| --- | --- |
| 0 — prerequisite | SM00 (complete) |
| 1 — geometry and contract | SM01 scene contract · SM02 layout helper · SM03 fact model and oracle |
| 2 — analysis pipeline | SM04 worker · SM05 store/protocol/client · SM06.0–.3 declarations |
| 3 — the map | SM07 projection · SM08 native redesign · SM09 agent overlay |
| 4 — Checkpoint A semantics | SM10.1–.2 deployment · SM11 FastAPI code |
| 5 — complete the redesign | SM12 task context · SM13 refresh/upgrade/legacy removal |
| 6 — depth | SM14 TypeScript · SM15 Swift/Rust · SM16 Go/Kubernetes |
| 7 — qualify and release | SM17 scale/accessibility · SM18 release |
| 8 — coverage for personal projects (October 14 review) | SM19 lone systems and previews · SM20 one connections view · SM21 partial-map truth · SM22 Python imports · SM23 Swift references · SM24 web depth and Cloudflare · SM25 Dockerfile and Supabase · SM26 launch chain · SM27 limits |

### Stage 0 — prerequisite

#### SM00 — Contain inspection timeouts — **complete**

Delivered as [R2 inspection timeout containment](R2_INSPECTION_TIMEOUT_HANDOFF.md)
at `2d6b37a`, fresh review passed (`8331c4e`). Scope: the seven inspection
methods get local-only timeouts with reservations held to the wire reply (G2).
Do not reimplement. Note for SM05: the new architecture methods are **not** in
that set yet.

### Stage 1 — geometry and contract

#### SM01 — Scene-layout contract, fixtures and validator — **complete**

Delivered October 12 ([handoff](SM01_SCENE_LAYOUT_HANDOFF.md)); the original
contract follows.

**Result:** AtlasCore defines `SceneLayoutInput v1` / `SceneGeometry v1`, a
`SceneLayoutEngine` protocol, versioned size/label bins, a validator, and the
fixture set every engine is judged on. Pure Swift, no helper, no UI.
**Depends on:** nothing.

**Ground truth:** G16 (flat engine, 200×76 nodes), G22 (Swift Testing, inline
fixtures), G24 (readable overview was flat; no focus fixture exists; raw-double
comparison; `$H`).

**Work.**
- `Core/Sources/AtlasCore/SceneLayout.swift`: `SceneLayoutInput` (nodes with
  `id`, `kind` ∈ card/group/port, `sizeBin` or explicit size, `children`
  (focus only, depth ≤ 2), `ports [{id, side?}]`; edges with `id`, endpoints,
  optional port endpoints, `labelBin`; options: direction, profile ID). Define
  the **bin tables** as code: card bins `S` 220×88 (0 rows), `M1`–`M4`
  280×(112 + 28·rows) with a 24 pt "+N more" footer, datastore/external
  variants of `S`; label bins 80/120/160 × 18. Fonts: SF 13 pt name, 11 pt
  basis line, 12 pt preview rows, system monospaced for paths. Bins are the
  only sizes layout ever sees.
- `SceneGeometry`: node frames, edge sections (polylines), label frames,
  quantized to 0.5 pt, with the view-key inputs echoed.
- `SceneLayoutEngine` protocol: `layout(_:) async throws -> SceneGeometry`.
- `SceneValidator`: finite numbers; frames inside bounds; no card/card or
  label/card overlap; edge endpoints exist; hierarchy acyclic and depth ≤ 2;
  counts (nodes ≤ 2,000, edges ≤ 5,000, labels ≤ 1 per edge); output ≤ 4 MiB;
  minimum boundary margin 16 pt; unknown fields rejected.
- Canonicalization: byte-order sort of nodes, children, ports and edges before
  any engine sees them; a test proves two differently ordered inputs produce
  byte-identical canonical JSON.
- Fixtures as Swift test resources (add `resources:` to `Core/Package.swift`):
  `fastapi-overview` (six default-context services: proxy, backend M4, db,
  adminer, mailpit, playwright; routes/configured edges per the SM03 oracle),
  `fastapi-backend-focus` (app, `api_router`, frontend assets, settings/engine
  component; boundary ports to proxy, db, mailpit), `synthetic-30-overview`,
  `synthetic-12-focus`, and hostile inputs (depth 6, 10,000 nodes, dangling
  endpoint, NaN/Infinity, duplicate IDs, empty IDs, 1 MiB label).
- A **reference native engine** `NativeSceneLayout` that extends `GraphLayout`'s
  rank/shelf approach to size bins and places edge labels at segment midpoints.
  It need not be beautiful; it exists so SM02 can compare and so tests run
  without a helper.

**Pass.** Validator accepts every well-formed fixture output and rejects every
hostile input with a specific error. Canonical JSON is order-independent and
cross-process stable (run the canonicalizer in two `swiftc`-built processes via
the `scripts/test_*.sh` pattern and compare bytes). Native reference engine
produces valid geometry for the four scene fixtures. `swift test` passes.

**Not in scope:** the helper, ELK, UI, projection from facts.

**Review focus:** bin tables are the only sizes; no `Dictionary` order leaks;
validator bounds are enforced before allocation.

#### SM02 — Layout helper: ELK in JavaScriptCore, embedding, measurements, decision — **complete**

Delivered October 12 ([handoff](SM02_LAYOUT_HELPER_HANDOFF.md),
[decision](LAYOUT_ENGINE_DECISION.md)):
- **Engine:** ELK in the signed `atlas-layout` helper, with `allow-jit` on the
  helper only. `FallbackSceneLayout` lays out natively per scene when ELK cannot.
- **Directions:** overviews use `down`; layer spacing is 40.
- **Coverage:** every overview tested, and about 81–85% of adversarial focus
  scenes, lay out with ELK. The rest hit ELK 0.12 bugs and use the native engine.

The original contract follows.

**Result:** a signed `atlas-layout` helper lays out the SM01 fixtures
deterministically, survives kill/restart without touching sessions, is embedded
and signed by the build, and a written memo compares it with the native
reference and records the engine decision. **Depends on:** SM01.

**Ground truth:** G20 (script-phase embedding, no entitlements file, hardened
runtime), G21 (no JSC use), G24 (shims, timer pump, GWT rethrow, watchdog,
unproven order sensitivity, no measurements), G4 (kill pattern).

**Work.**
- Package `Helpers/AtlasLayout` (SwiftPM, executable product `atlas-layout`,
  `platforms: [.macOS(.v14)]`, dependency `../Core` for the scene types).
  `import JavaScriptCore`. Provide `globalThis.global`, `console.{log,warn,
  error,err}` → stderr, `setTimeout`/`clearTimeout` backed by a queue, and a
  pump that drains microtasks and timers under a **wall-clock deadline passed in
  the request**; any JS exception (`JSContext.exceptionHandler`) or deadline
  overrun fails that request with a structured error. Reject a second
  concurrent request.
- Pin `elk.bundled.js` 0.12.0 as `Atlas/Resources/elk/elk.bundled.js` with
  `LICENSE.md` and a `NOTICE.md` naming the EPL-2.0 (with GPL-3.0-or-later
  secondary) and a source-availability statement (the npm tarball URL and
  sha512 from `research/elkjs/source.json`). The helper takes the bundle path
  as an argument and refuses to evaluate it unless its SHA-256 matches the
  constant compiled into the helper.
- ELK options: `layered`, `RIGHT`, `ORTHOGONAL`, `randomSeed=1`,
  `spacing.nodeNode=32`, between-layers 48 for overview, `INCLUDE_CHILDREN`
  only for focus scenes, `considerModelOrder` set so canonical order is the
  tie-break. Whitelist output fields; drop `$H`; quantize to 0.5 pt; run SM01's
  validator inside the helper and again in the client.
- **Geometry obligations from the delivered SM01 contract**
  ([handoff](SM01_SCENE_LAYOUT_HANDOFF.md)):
  - Groups use `elk.padding=[top=56,left=24,bottom=24,right=24]`: a 32 pt header
    plus 24 pt padding, with the header on top in both directions. Empty groups get
    at least 48×80 (`SceneBinTable.minimumGroupSize`), and a group grows to its
    ports' capacity at the 16 pt pitch.
  - Ports use `FIXED_SIDE`. No two ports may overlap, and each sits within 9 pt of
    its owner's outline.
    Per-side capacity is `SceneBinTable.portCapacity`, which input validation
    already enforces.
  - Each edge yields exactly one section; reject any other ELK output.
  - A port-less end lies on the node outline, within 1 pt.
  - Labels cover no card or port.
  - Coordinates are absolute.
- Client `LayoutHelperClient` in AtlasCore: finds the helper via
  `Bundle.main.url(forAuxiliaryExecutable: "atlas-layout")` or the
  `ATLAS_LAYOUT_HELPER` override; NDJSON one-in-flight; 4 MiB reply cap; PID
  owned; per-request deadline (default 5 s, 15 s for ≥ 500 nodes); on overrun
  SIGTERM then SIGKILL after 1 s; restart lazily; serialize the view key
  (engine profile version + `Bundle(identifier: "com.apple.JavaScriptCore")`
  version + `ProcessInfo` OS version).
- Embedding: `scripts/build-layout-helper.sh` modeled on `build-runtime.sh`
  (`swift build -c release --arch arm64 --package-path Helpers/AtlasLayout`,
  copy to `${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/atlas-layout`,
  `codesign --force --options runtime`), a second `PBXShellScriptBuildPhase`
  with its `outputPaths`, and `docs/RELEASE_PACKAGING.md` verification of the
  nested executable and the ELK notice files.
- **JIT:** measure p50/p95 scene latency and RSS for the 30-system fixture with
  and without `com.apple.security.cs.allow-jit` on the helper. Adopt the
  entitlement only if p95 without it exceeds 250 ms; if adopted, it is the
  project's first `.entitlements` file, applied with `--entitlements` in the
  script and documented in `RELEASE_PACKAGING.md`.
- **Determinism:** 20 seeded random permutations of each fixture through the
  client's canonicalizer into the helper; two separate helper processes;
  byte-equal quantized geometry. Also feed ELK *uncanonicalized* permutations
  once and record whether geometry changes (this is the knowledge the research
  lacked; the canonicalizer stays either way).
- **Measurements:** helper cold start to first reply; per-scene latency for
  the four fixtures; peak RSS; record in the memo.
- **Native comparison:** run the same fixtures through `NativeSceneLayout`;
  table of crossings, overlaps (validator), bounding box vs 1100 × 650, label
  collisions, time. Write `docs/LAYOUT_ENGINE_DECISION.md`: ELK remains the
  engine unless it fails a Pass item; name the fallback trigger.

**Pass.** All SM01 fixtures: valid geometry; nested ports and labels in focus
scenes; self, cyclic and shared edges; no node/label overlap; repeat and
cross-process equality; `fastapi-overview` ≤ 1100 × 650 with 12 pt labels.
Kill (SIGKILL) during a layout and a hang (inject an infinite-loop scene) are
contained: the client reports failure, restarts on the next request, and two
concurrent disposable terminal sessions keep input/resize/stop working
throughout (reuse the SM00 two-session check). Packaged private Debug build
contains `atlas-layout`, `elk.bundled.js`, `LICENSE.md`, `NOTICE.md`;
`codesign --verify --deep --strict` passes. Memo written. After two bounded
attempts without a new diagnosis on any item, record the blocker and let the
memo select the native engine for Checkpoint A.

**Not in scope:** projection, UI, Rust.

**Review focus:** no JS runs in the app or runtime process; bundle integrity
check; deadline enforcement cannot be bypassed by JS; signing of the nested
executable; notices present.

#### SM03 — Architecture fact model, codecs, protocol document and slice oracle — **complete**

Delivered October 12 ([handoff](SM03_ARCHITECTURE_MODEL_HANDOFF.md)):
- **Contract:** `architecture_map_v1`, revised before any code after a design
  review. It covers proof steps, homed contexts, occurrences, the frozen family
  directions, a normative error precedence, byte-level redaction and the scene
  context scope.
- **Decoders:** Rust and Swift walk a byte-level JSON parse by hand. serde
  `deny_unknown_fields` was not used: it accepts positional arrays and reports
  errors in document order.
- **Tests:** 129 shared vectors, plus a differential run in which Rust and Swift
  agreed on 9,515 documents.
- **Oracles:** 18 hand-reviewed oracle cases, checked by
  `scripts/check_architecture_oracles.py`.
- **Follow-ups:**
  - SM04 writes `<generation>.<tier>.json` per the contract.
  - SM06.1 must extend redaction for command text.
  - SM07 should precompute ownership.


**Result:** Rust and Swift share one versioned fact model with validation and
canonical encoding; `docs/PROTOCOL.md` gains the `architecture_map_v1` section;
hand-reviewed oracle expectations exist for the Checkpoint A slice. No runtime
behavior changes yet. **Depends on:** nothing (parallel to SM01/SM02).

**Ground truth:** G1 (frames, `deny_unknown_fields`), G13 (scope limits), G15
(existing IDs/edge/evidence shapes), G19 (negotiation), corpus facts in §2.

**Work.**
- `Runtime/src/architecture/model.rs` (records from §3.1 with `serde`,
  `deny_unknown_fields`, versioned), `validate.rs` (namespaces, byte-safe paths
  as unpadded base64url like file IDs, ≤ 4,096-byte IDs, ≤ 256-byte names, no
  control characters, cyclic containment, dangling references, incompatible
  conditions, mixed versions, counts), `canonical.rs` (byte-order sort,
  canonical JSON, the four hashes).
- `Core/Sources/AtlasCore/ArchitectureProtocol.swift`: strict decoders matching
  the Rust shapes, with the same rejections.
- `docs/PROTOCOL.md`: `architecture_map_v1` capability; methods
  `project.architecture.refresh` (`{id}` → `{generation, status}`),
  `read` (`{id, tier?}` → envelope + systems + system-level relations + child
  counts + coverage + job status), `children` (`{id, publication_id,
  entity_id, cursor?, limit}`), `evidence` (`{id, publication_id, relation_id
  | entity_id, cursor?, limit}` → evidence with captured snippet, digest and
  staleness). State the ≤ 1 MiB reply design and the inspection-lane rule for
  evidence.
- **Oracle** `Runtime/fixtures/architecture/<case>/expected.json` +
  `README.md` citing source lines, written from source review (not extractor
  output):
  - FastAPI default context: proxy, db, adminer, backend, mailpit, playwright;
    proxy → backend and proxy → adminer routes; backend → db configured
    `DATABASE_URL`; backend → mailpit configured `SMTP_HOST` (override);
    playwright → backend configured `PLAYWRIGHT_BASE_URL`; frontend packaged
    into and served by backend; private router conditional on
    `FASTAPI_ENV == "development"`. **Forbidden:** separate frontend service;
    adminer → db; any `depends_on` edge; any substituted `.env` value; any
    engine → db arrow that assumes the validator preserves the host.
  - `compose.yml`-only and `compose.deploy.yml`: separate, unmerged.
  - ripgrep: custom `rg` binary path, local crate path dependencies,
    optional/target predicates kept; no web tiers.
  - Atlas: app/library/binary targets; app → `atlas-runtime` embedding shown as
    unresolved (scripted).
  - TypeScript (new corpus, cloned by this ticket when disk allows; the user
    authorized cloning on October 12): a Next.js app-router project with
    Prisma, an Express + Prisma app, and a workspaces monorepo. Suggested:
    `shadcn-ui/taxonomy`, `gothinkster/node-express-realworld-example-app`,
    `excalidraw/excalidraw`, shallow, pinned by commit in the corpus manifest
    with licenses recorded. Oracle for Checkpoint A covers **declarations
    only** (packages, workspaces, scripts as opaque); routes/clients wait for
    SM14.
  - Synthetic negatives: `database` folder with no datastore; unused
    dependency; unrelated `get` functions; ambiguous hosts; exclusive
    profiles; cycles; symlinks/gitlinks; raw/Unicode paths; infrastructure-only
    repo; unsupported-language repo.
- Fixture licensing: minimal reductions with attribution files, or synthetic
  equivalents.

**Pass.** Round-trip and rejection tests in both languages for every validation
rule; equivalent roots produce equal canonical identities; a Swift decoder
rejects what Rust rejects (shared JSON vectors under `Runtime/fixtures/
architecture/vectors/`). Protocol doc reviewed for consistency with G1/G19.

**Not in scope:** any extraction, worker or UI.

**Review focus:** expected facts cite source lines; forbidden facts are listed;
IDs cannot collide across projects; no absolute paths or UUIDs in canonical
bytes.

### Stage 2 — analysis pipeline

#### SM04 — Inventory admission and the one-shot analysis worker — **complete**

Delivered October 12 ([handoff](SM04_ANALYSIS_WORKER_HANDOFF.md)):
- **Worker:** `atlas-runtime analyze` writes a self-validated structure-tier
  publication under a per-run staging name. The runtime promotes the file only
  for the run it currently owns.
- **Inventory:** repository-local ignore rules only. Links are never followed,
  files are read once from the root descriptor, and unsafe index paths are
  refused.
- **Ownership:** the worker runs in its own process group, the deadline is
  enforced, and the stdin lifeline ends an orphaned worker. Verification runs off
  the control loop, and every retry takes a new generation.
- **Contract change:** files are `<generation>.<tier>.json`, per the SM03
  contract, not `<generation>.json`.
- **For SM05:** `project.architecture.refresh` is served but unadvertised.


**Result:** `atlas-runtime analyze` produces a deterministic inventory-tier
facts file for a repository without using the inspection lane, is owned and
killable by the runtime, and leaves sessions untouched. **Depends on:** SM03.

**Ground truth:** G3 (subcommand match), G4 (child template and 16 KiB stdout
cap), G5 (threads are uncancellable), G7 (Git reader; `-c core.excludesFile=
/dev/null` via caller args), G8 (inventory command), G9 (publication re-check),
G11 (atomic file store), G23 (fixtures inherit global Git config).

**Work.**
- `main.rs`: `Some("analyze") => architecture::worker::run()`.
- Worker input (one stdin line): `{root, common, repository_identity, profile,
  output_dir, cache_dir, deadline_ms}`. Output: facts file
  `<output_dir>/<generation>.json` written tmp + rename + fsync with a checksum
  line (reuse `graph_cache::Storage` or factor its primitives into a shared
  module), then **one** stdout line `{status, output, sha256, head,
  index_sha256, stats}`.
- Inventory: new `architecture::inventory` using `GitReader` with
  `["-c","core.excludesFile=/dev/null","ls-files","--cached","--others",
  "--exclude-standard","-z"]` minus `--deleted`; record `ignore_rule:
  "repository-local"` in coverage; 50,000-file and 25 MiB profile bounds;
  kinds regular/symlink/submodule; no symlink following; no descent into
  gitlinks.
- Read each admitted file once (bounded), SHA-256 it, keep bytes in memory for
  adapters; declaration files first.
- Deterministic budgets only inside the worker (no per-file wall clock);
  `deadline_ms` is enforced by the **parent**, and a worker that is killed
  leaves no partial facts file (tmp names are unique and swept at start).
- Runtime side: `architecture::jobs` spawns the worker exactly like
  `workspace-create` (`process_group(0)`, stderr ≤ 8 KiB), tracks it in a
  `Runner`-like owner whose `drop` SIGKILLs the group, enforces `deadline_ms`
  (profile default 120 s), re-checks HEAD and index digest against the status
  line, and discards on mismatch with bounded retry. Shutdown kills any worker.
- Tests set `-c core.excludesFile=/dev/null` through the reader, so a developer
  global excludes file cannot change results (G23).

**Pass.** Shuffled traversal, changed mtimes, relocated checkout, and a global
excludes file that would hide fixture files all give byte-identical facts
files. Edits, renames, deletes and `.gitignore` changes change the input
fingerprint. Symlinks, gitlinks, raw/Unicode paths, binaries, oversized files
and an edit during capture (discard + retry) are covered. A sentinel
`.git/hooks/pre-commit`, `package.json` postinstall and `build.rs` never
execute (assert their marker files are absent). Worker kill, crash (`abort()`
test hook), hang (sleep hook), out-of-memory (allocation hook) and malformed
status line each leave no facts file and no runtime change; two live disposable
sessions keep input/resize/stop working during all of them; shutdown with a
running worker is clean. `cargo test`, `cargo clippy -D warnings` pass.

**Not in scope:** protocol, publication store, cache, adapters, UI.

**Review focus:** process ownership and kill paths; no inspection-lane use; no
host-dependent inputs; no partial publication.

#### SM05 — Publication store, per-file cache, protocol and Swift client — **complete**

Delivered October 12 ([handoff](SM05_PUBLICATION_STORE_HANDOFF.md)):
- **Store:** the last verified publication per tier, restored at startup off the
  control loop. One worker runs at a time across projects, and refreshes
  coalesce.
- **Methods:** `read`, `records` and `children`, all bounded under 1 MiB. Error
  codes are stable.
- **`evidence`:** runs on the inspection lane with redacted excerpts.
- **Cache:** a per-project extraction cache.
- **Swift client:** non-fatal methods with a bound of four, and validated
  publication reassembly.
- **App:** the coordinator holds the publication per project.
- **Deviations:** see the handoff. Notably, watcher-driven dirtiness moves to
  SM13.


**Result:** every project can be refreshed and read through
`project.architecture.*`; the runtime keeps the last complete publication per
tier, coalesces refreshes, caches per-file extraction, and the Swift client
treats these methods with non-fatal timeouts and exposes them through the
inspection coordinator. **Depends on:** SM04.

**Ground truth:** G1 (reply design), G2 (**fatal timeout outside the inspection
set**), G6 (lanes), G11 (cache mechanics), G12 (pull-only watcher), G19 (how an
RPC family is added, six coordinator switches).

**Work.**
- `architecture::index`: per-project state {structure publication, full
  publication, pending generation, job}; `refresh` coalesces (one worker at a
  time globally; one pending newest per project); results are validated
  (SM03) before pointer-swap; the previous publication is retained on any
  failure; publications persist under `<data>/architecture-publications-v1/`
  with G11 mechanics (bounded count per project, newest wins).
- Per-file extraction cache `<data>/architecture-cache-v1/` keyed by
  (digest, path, adapter, version, profile); bounded 64 MiB; separate from
  session records; a corrupt entry is ignored, never trusted.
- Methods in `server.rs` outside the inspection cap: `refresh`, `read`,
  `children` (in-memory, cursor-paged, ≤ 1 MiB replies). `evidence` re-reads
  the file under the inspection lane with SM00 semantics and reports
  `stale: true` when the digest differs. Add `architecture_map_v1` to `hello`.
- Reuse the existing watcher's hints to mark a project dirty; refresh stays
  pull-driven in this ticket (the app asks on open/select/explicit Refresh and
  after a session stops); SM13 adds periodic reconciliation.
- Swift: `RuntimeClient` flag `supportsArchitectureMap()`; a new
  `architectureMethods` set with the same local-only timeout and reservation
  rules as `inspectionMethods` (do **not** reuse the two-slot inspection
  reservation for in-memory reads; use a separate bound of four); `InspectionKey`
  cases `.architecture(.read/.children/.evidence)`; the six coordinator
  switches; `WorkspaceState` holds the publication per project.
- `scripts/test_architecture_protocol.py` following `scripts/test_graph.py`.

**Pass.** Cold/warm cache runs give identical publications; cache wipe gives
identical publications; refresh storms coalesce; superseded generations never
publish; malformed worker output keeps the previous publication; a slow or
dead `read` fails locally and the runtime connection stays open (assert the
fatal path is not taken); evidence on a changed file reports stale; restart
restores the last publications. Rust and Swift suites, the new Python script
and a Debug build pass.

**Not in scope:** adapters beyond inventory, projection, UI.

**Review focus:** G2 registration; no inspection-lane use by analysis; atomic
swap; cache cannot poison a publication.

#### SM06 — Declarations and the structure tier

Four sub-tickets, each separately reviewable, each adding an adapter behind the
SM03 contract and extending the structure publication.

##### SM06.0 — Source structure fallback and ownership — **complete**

Delivered October 12 ([handoff](SM06_0_SOURCE_GROUPS_HANDOFF.md)):
- **Source groups:** `source_group` entities come from `graph_config::discover`
  and carry their legacy area keys.
- **Ownership:** reproduces discovery membership for every file.
- **Grouping limits:** publish without groups, with a note.
- **Oracle runner:** the new `scripts/run_architecture_oracles.py` checks facts by
  ticket. All 17 runnable corpus and synthetic cases pass at SM06.0.


**Result:** every repository, declared or not, publishes a `repository` entity
with `source_group` children taken from the existing grouping discovery, each
carrying its legacy area ID, and every file has exactly one owner.
**Depends on:** SM05.

**Ground truth:** G13 (scope IDs), G15 (`graph_config::discover`, area IDs),
G10 (do not reuse the timed publication).

**Work.** Call `graph_config::discover` inside the worker with an unreachable
deadline and the deterministic inputs it already takes; map each area to a
`source_group` entity with `legacy_area_id`; containment Repository →
groups; path ownership table (deepest declaring entity wins; declared
systems from later adapters take precedence over groups). No imports edges
in this tier (they belong to the dependency lens added in SM14/SM15).

**Pass.** Atlas, ripgrep, FastAPI and the three TypeScript corpus repos each
publish a non-empty structure tier; reversed inventory order gives identical
output; ownership is total and unique; a `database` directory is a source
group, nothing more.

##### SM06.1 — JavaScript/TypeScript and Python package declarations — **complete**

Delivered October 13 ([handoff](SM06_1_PACKAGES_HANDOFF.md)):
- **Packages:** npm and Python packages are `application`/`library` entities.
  Workspace roots are `npm`/`python` contexts, scripts are opaque `build_step`
  entities, and local dependencies are `references`.
- **Budget:** declarations get a budget of entities, relations and bytes, and
  are added in phases (packages, then references, then scripts). A large
  monorepo therefore keeps every package.
- **Hostile inputs:** bounded by indexed line lookups, capped patterns and a
  glob-work budget.
- **Oracles:** all 17 runnable corpus and synthetic cases pass at SM06.1.


**Result:** `package.json` (npm/yarn/pnpm workspaces, `workspace:` protocol,
scripts as opaque), `pyproject.toml`/`uv.lock` workspaces and project metadata
become `application`/`library` entities with containment and local path
dependencies. **Depends on:** SM06.0.

**Ground truth:** G14 (`toml` present; JSON/JSONC parser in `web_syntax.rs:425`;
Python metadata reading in `python_index.rs:136`).

**Pass.** FastAPI `frontend` and `backend` packages; the Next.js, Express and
monorepo corpus repos show their packages and workspace members; ambiguous
globs are explicit; a `package.json` in `node_modules` is never admitted
(ignored by repository rules); scripts are opaque declared outputs.

##### SM06.2 — Cargo workspace and binary declarations — **complete**

Delivered October 13 ([handoff](SM06_2_CARGO_HANDOFF.md)):
- **Packages:** Cargo packages are `application` with a binary, otherwise
  `library`.
- **Binaries:** explicit and implicit binaries sit under their package.
- **Workspaces:** each `[workspace]` is a `cargo` context. Members are listed
  members, the root package and in-tree path dependencies.
- **Path dependencies:** they become `references`, with optional, target and
  dev/build conditions that always pass the condition grammar.
- **Oracles:** all 17 runnable cases pass at SM06.2.


**Result:** workspace members, `[[bin]]` (including custom `path`), path
dependencies, optional/target predicates kept as conditions.
**Depends on:** SM06.0. **Ground truth:** `rust_index.rs:135` already reads
`Cargo.toml` with `toml`.

**Pass.** ripgrep `rg` binary and local crates; Atlas `atlas-runtime` binary and
`vendor/iso-code` member; predicates preserved; no web tiers.

##### SM06.3 — SwiftPM and Xcode declarations — **complete**

Delivered October 13 ([handoff](SM06_3_SWIFT_XCODE_HANDOFF.md)):
- **SwiftPM:** `Package.swift` is read as a literal subset with the Swift grammar:
  packages, targets as components, and local `.package(path:)` references.
  Computed parts are withheld with a `manifest_unresolved` note.
- **Xcode:** `project.pbxproj` gives `xcode` contexts. Targets occur in them,
  script phases are opaque `build_step` entities with their declared outputs,
  and local package products and target dependencies become references.
- **Atlas:** shows the `atlas` app, AtlasCore and AtlasTerminal, and both
  embedding phases (runtime and layout helper).
- **Oracles:** all 17 runnable cases pass at SM06.3, and the Swift validator
  accepts every corpus publication.


**Result:** `Package.swift` literal subset (targets, products, dependencies by
path) via the existing Swift grammar, and `project.pbxproj` targets, products,
local package references and build phases with script phases recorded as
opaque declared outputs. **Depends on:** SM06.0. **Ground truth:** G14
(existing OpenStep parser in `swift_modules.rs`), G20 (Atlas's own phases).

**Pass.** Atlas shows the `atlas` app target, AtlasCore and AtlasTerminal
packages, the runtime script phase as an opaque output, and (after SM02) the
layout helper phase likewise; a `Package.swift` with computed values yields an
explicit unresolved declaration.

**Checkpoint A-structure:** SM06 complete ⇒ every corpus repo has a truthful
structure tier. Not user-visible until SM08.

### Stage 3 — the map

#### SM07 — Projection model — **complete**

Delivered October 13 ([handoff](SM07_PROJECTION_HANDOFF.md)):
- **Scenes:** `ArchitectureProjection` makes deterministic overview (`down`) and
  focus scenes, following PROTOCOL's scope and selection rules. One amendment:
  with no context, the scene is the whole repository.
- **Content:** ranked previews, ingress markers, typed edge aggregation with
  member IDs, and label bins measured from text. Ends outside the scope are
  listed.
- **Models:** an outline that enumerates everything in scope, and an ownership
  index.
- **Results:** the FastAPI overview has six cards and the oracle's edges.
  Scene bytes are identical across processes.


**Result:** pure AtlasCore code turns a publication into deterministic overview
and focus scenes (SM01 contract), an outline model, and an ownership index for
overlays and task context. **Depends on:** SM01, SM03, SM06.0.

**Ground truth:** G16 (all-projects packing is `compactProjects`/
`arrangeProject`), G22 (tests), §3.4 (cards with previews).

**Work.** `ArchitectureProjection.swift`: occurrence/parent selection, system
selection (applications, libraries, datastores, channels, external endpoints
and, when none are declared, the repository itself), four-child previews from
the containment tree with the §3.4 ranking, "+N more", context filter,
typed aggregation that never merges direction/type/exclusive conditions,
ingress markers, boundary ports for focus scenes, repeated-name
disambiguation with parent context, label text per relation family. Separate
per-project canonical coordinates from all-projects packing (keep the existing
packing for project placement). `OutlineModel`: the same hierarchy and
relations as a tree for keyboard/VoiceOver. `OwnershipIndex`: path → entity.
From SM02 ([decision](LAYOUT_ENGINE_DECISION.md)):
- Overview scenes use direction `down`. In `right`, every label layer adds the
  label's width, and the labelled FastAPI overview cannot fit 1100 pt wide.
- Choose each label bin from the measured 12 pt text width plus a 4 pt inset.

**Pass.** Every drawn item traces to canonical facts; aggregation loses nothing;
hidden content is enumerable; source order, project UUIDs, sessions and
navigation history do not change scene payloads; cross-process byte equality
of scene JSON for the oracle publications; the FastAPI overview projection has
exactly six cards and the oracle's edges.

#### SM08 — Native map redesign

SM08.1 and SM08.2 are **complete** ([model](SM08_1_MAP_MODEL_HANDOFF.md),
[views](SM08_2_MAP_VIEWS_HANDOFF.md)); user acceptance is pending.

Split at implementation (October 13) into **SM08.1 — presentation model**
(AtlasCore: states, navigation, geometry pipeline and cache, packing, hit
testing, Find, inspector details; unit tests) and **SM08.2 — native views**
(canvas, cards, edges, focus, inspector, outline, Find UI, selection; drag
removed; Debug build). Each has its own light review.

**Result:** the map shows the systems overview for every project, focus
navigation, labeled dashed/solid edges, inspector evidence, honest states, a
complete accessible outline and Find over entities/relations. Node dragging
and the area-node rendering are removed; the area editor entry points are
hidden (removed in SM13). **Depends on:** SM02, SM05, SM07.

**Ground truth:** G16, G17, G18, G25 (design doc superseded), G26 (dead
views), `UI_WORKSPACE_DESIGN.md` pane/shortcut contract, `UI_REVISION_OCT12.md`
Escape/Return/IME rules.

**Work.** Replace area-node rendering in `WorkspaceCanvasView` with card views
driven by `SceneGeometry` (name, basis line, preview rows, "+N more", kind
glyph; datastore/external variants); edges from geometry sections with label
frames; focus scene with breadcrumbs, Back, Fit selection; disclosure via
chevron, double-click, Return on a focused card, and zoom-into with hysteresis;
`LayoutHelperClient` invoked off the main thread with geometry cached by view
key in a versioned presentation document (not `graph-layout-v1.json`, which is
preserved untouched); states table copy; inspector sections (what it is /
contains / connects, evidence with captured snippet and stale/refresh);
outline as a `List` mirroring `OutlineModel` with selection sync; Find lists
entities and relations; remove drag-to-move; dragging pans. Keep viewport
persistence, blank-click deselection, inspector Escape, the pane contract and
graph-shortcut focus rules. Delete `CodeMapView`/`LiveCodeMapView` references
only if they are confirmed dead (G26).

**Pass.** Model/navigation tests and a Debug build pass; two live sessions
survive map navigation; helper failure shows the interrupted state and the
previous geometry; user acceptance (recorded pending until performed):
readable text at 1:1, click targets, trackpad/mouse behavior, framing,
deselection, Escape, input ownership, outline keyboard/VoiceOver access,
1120×720 minimum window.

#### SM09 — Agent overlay on the redesigned map — **complete**

Delivered October 13 ([handoff](SM09_AGENT_OVERLAY_HANDOFF.md)):
- **Badges:** ownership-based badges on drawn systems, plus out-of-view counts
  on the project.
- **Session cards:** anchored to the system owning the task's requested
  context.
- **Runtime fix:** nested package roots now reparent under their package.


**Result:** running and finished sessions show on the map: per-entity "N changed
files" badges from path ownership, observed read/edit counts where available,
requested-scope badges, and session cards anchored next to the entity that owns
the task's context (project card when none). **Depends on:** SM08.

**Ground truth:** G16 (`WorkspaceAttribution` maps change file IDs via
membership pages; cards attach to the project lane; `workspace-only`
pseudo-area), `AgentMapActivity.swift`.

**Work.** Replace membership-page attribution with `OwnershipIndex` lookups
(no paging needed); files outside any entity attribute to the repository
entity; cards anchor to the owning entity's frame in the current scene and fall
back to the project when the entity is not in the scene; badges never alter
geometry; Attention and the dock are unchanged.

**Pass.** Synthetic `session.changes` sets attribute deterministically; a
change in a nested component shows on its system card in the overview and on
the component in focus; cards never overlap canonical cards; no session,
provider, permission or scope state is touched (assert PID/marker/unsent-input
continuity in the existing shell tests).

### Stage 4 — Checkpoint A semantics

#### SM10 — Deployment declarations

##### SM10.1 — Compose contexts, symbolic interpolation and the technology catalog — **complete**

Delivered October 13 ([handoff](SM10_1_COMPOSE_HANDOFF.md)):
- **Compose:** contexts and profiles, the catalog, ingress, ordering, and
  same-network endpoints.
- **Full tier:** worker output and runtime verification.
- **YAML:** pinned `yaml-rust2` 0.13.0 behind a bounded tree.


**Result:** the FastAPI map shows its six default-context services, published
ports as ingress, configured endpoints resolved only to same-context services
on a shared network, `depends_on` as ordering only, and catalog labels with
their basis. **Depends on:** SM06.0. **Ground truth:** G14 (no YAML crate),
corpus facts.

**Work.** Pin a maintained YAML crate (candidates `yaml-rust2` or `saphyr`;
record choice, version and license in the notices) with a 1 MiB input cap,
node-count cap and alias-expansion cap (billion-laughs fixture); documented
merge subset for `*.override.*`; profiles; symbolic `${VAR:-default}`; networks;
`ports`; `environment`/`env_file` names only (values from tracked `.env` are
**never** read); catalog `Runtime/src/architecture/catalog.rs` keyed by exact
image repository (`postgres`, `traefik`, `adminer`, `mailpit`/`axllent/mailpit`,
`redis`, `mysql`, `mongo`, `rabbitmq`, `nats`, `kafka`) with version.

**Pass.** Oracle facts present, forbidden facts absent; `compose.deploy.yml`
listed separately; malformed/templated inputs withhold only the affected claim;
redaction holds for inline and `.env`-sourced credentials; alias bomb rejected.

##### SM10.2 — Dockerfile stages and Traefik labels — **complete**

Delivered October 13 ([handoff](SM10_2_DOCKER_TRAEFIK_HANDOFF.md)):
- **Dockerfile:** stage components and `packages` with image-to-source
  mapping.
- **Traefik:** routes from Docker labels.
- **Hostile input:** bounded work and notes.


**Result:** "image packages stage output at path P" with image paths mapped to
source paths, and proxy routes from Traefik Docker labels. **Depends on:**
SM10.1.

**Work.** Hand-written bounded Dockerfile parser (`FROM … AS`, `COPY`,
`COPY --from`, `WORKDIR`, `ARG`/`ENV` names, `.dockerignore`); `RUN` opaque.
Traefik: provider enablement from the proxy's command and socket mount,
`exposedbydefault`, `traefik.enable`, router rule/entrypoint, documented
single-service default; multiple services stay unresolved.

**Pass.** backend packages and serves the frontend build (Dockerfile + path
arithmetic, build step labeled opaque); proxy → backend and proxy → adminer;
a second service on the same container stays unresolved.

#### SM11 — FastAPI code-level slice — **complete**

Delivered October 13 ([handoff](SM11_FASTAPI_HANDOFF.md)):
- **Binding:** a bounded, deterministic Python binding layer.
- **FastAPI:** registration with literal prefixes and settings conditions.
- **Serving and settings:** serving through the image mapping, and settings
  binds.

Checkpoint A's automated work is complete; the user's acceptance is pending.


**Result:** focusing the backend shows its registration tree, served frontend
and settings-bound database engine with source proof. **Depends on:** SM10.

**Work.** Bounded Python module/object binding (qualified imports, aliases,
reassignment, shadowing) over the existing Python grammar; FastAPI rules:
`include_router` with literal prefixes, `APIRouter(prefix=...)`, conditional
registration shown as text, `app.frontend(path, directory=...)` bound to the
SM10.2 packaged path through literal `Path` arithmetic; pydantic-settings:
`BaseSettings` field ↔ same-named environment variable; `create_engine(str(
settings.DATABASE_URL))` and `SessionDep` linked to the **setting identity**;
the validator shown as an unanalyzed transformation; no read/write claims.

**Pass.** All oracle facts, zero forbidden facts; alias, shadowing,
reassignment, unused import, dynamic factory, non-literal prefix and changed
validator each break exactly the dependent claims; every arrow opens the right
captured source; coverage explains omissions.

**Checkpoint A — visible map:** SM01–SM11 plus the SM17 checks that apply, plus
the user's acceptance of the map on FastAPI, the TypeScript corpus (structure
tier), ripgrep and Atlas. Honest meaning of Checkpoint A arrows: routes,
configured endpoints, packaging/serving and registration; code-level calls
arrive in Stage 6.

### Stage 5 — complete the redesign

#### SM12 — Architecture task context — **complete**

Delivered October 13 ([handoff](SM12_TASK_CONTEXT_HANDOFF.md)):
- **Selection:** systems selected on the map are captured with tasks and
  validated against their publication.
- **Persistence:** saved once with the draft, and launched exactly as
  captured.
- **Compatibility:** capability-gated, with old data untouched.


**Result:** a new task captures selected map entities as explicit context; old
tasks keep theirs; legacy scope remains decodable. **Depends on:** SM08.

**Ground truth:** G13 (both validators, storage keys, prompt suffix rule).

**Work.** `architecture_task_context_v1` in Rust (`task_context.rs` beside
`task_scope.rs`) and Swift; capability negotiated; server validates the capture
against the named publication (entities exist, paths match ownership, ≤ 16,
≤ 16 KiB), persists once with the draft under `draft_context:<id>`, appends a
labeled block to the effective prompt only when `integration` is set, exactly
as scope does; `NewTaskView` selects entities from the current scene/outline;
old clients/runtimes degrade to no context, never to a reinterpreted scope.

**Pass.** Preserved-data migration (old drafts/sessions untouched and still
launchable); draft retry/idempotency; restart; stale/deleted entity; foreign
publication; oversized input; old/new client-runtime combinations; the same
saved draft always launches with the same captured context.

#### SM13 — Refresh on change, upgrade safety and legacy removal

Split in two reviewed slices:
- **SM13.1 — refresh on change: complete** October 13
  ([handoff](SM13_1_REFRESH_HANDOFF.md)). The reconcile interval is 300 s with
  a working watcher and 60 s once events are lost.
- **SM13.2 — legacy removal, upgrade safety and determinism: complete**
  October 13 ([handoff](SM13_2_LEGACY_REMOVAL_HANDOFF.md)). The user confirmed
  the removal. The compiler-evidence control moved to the area inspector.

**Result:** the map refreshes after repository changes without user action, a
preserved-copy upgrade loses nothing, and the legacy area editor, declared
roles UI, node dragging code and dead map views are removed. **Depends on:**
SM09, SM12, and the user's confirmation at ticket start that removal proceeds.

**Ground truth:** G12 (hints, debounce, 60 s reconcile), G16 (saved positions
file), G26, `project.graph.configure` family in `docs/PROTOCOL.md:356-390`.

**Work.** Runtime: watcher hints schedule a refresh with debounce/settle and
periodic reconciliation; app: subscribe via reads (status in replies), no
polling loop. Remove `GraphAreaEditor`, role picker, `regroupGraph`,
drag-to-move, `CodeMapView`, `LiveCodeMapView`; keep `graph-layout-v1.json`,
`graph_configuration` rows and declared roles on disk, unread. Mark
`project.graph.configure/configuration` deprecated in `PROTOCOL.md` (runtime
keeps serving them for one release). Update the release checklist items about
dragging and gap compaction.

**Pass.** Cold, warm, restart and relocated runs and two edit histories
reaching the same content give identical publications and geometry; a
comment-only edit refreshes proof without moving the diagram; projects,
scopes, sessions, baselines and workspace ownership survive a preserved-copy
upgrade and a cache wipe; the removed UI has no remaining references; `verify.sh`
passes.

**Checkpoint B — complete redesign:** SM12–SM13 plus user acceptance.

### Stage 6 — depth for the priority stacks

#### SM14 — TypeScript/JavaScript depth

Split in three reviewed slices, each starting from oracle facts written from
source review:
- **SM14.1 — Next.js routes: complete** October 13
  ([handoff](SM14_1_NEXTJS_HANDOFF.md)).
- **SM14.2 — Express/Fastify registration: complete** October 13
  ([handoff](SM14_2_EXPRESS_FASTIFY_HANDOFF.md)).
- **SM14.3 — same-origin client calls: complete** October 13
  ([handoff](SM14_3_CLIENT_CALLS_HANDOFF.md)).
- **SM14.4 — the dependency lens and the excalidraw facts: complete** October 13
  ([handoff](SM14_4_IMPORTS_HANDOFF.md)).

**Result:** Next.js (app and pages routers), Express/Fastify route registration,
generated OpenAPI clients with literal paths, same-origin base URLs, and the
dependency lens from existing web resolution. **Depends on:** SM11 (shared
value-flow). **Ground truth:** existing `js_index`/`web_syntax`/`web_resolve`
(G15, PROTOCOL.md "Web syntax and static local resolution"); the FastAPI SPA
proof chain (`frontend/src/main.tsx:18` `baseURL: import.meta.env.VITE_API_URL
?? ""`, Dockerfile `ARG VITE_API_URL=` empty ⇒ same-origin).

**Pass.** Oracle facts for the three TypeScript corpus repos (written first,
from source review); FastAPI frontend → backend same-origin calls; dynamic
routes, computed paths and middleware-only files withhold only their claims.

#### SM15 — Swift and Rust depth

- **SM15.1 — the runtime launch, the unresolved embedding and ripgrep's full
  tier: complete** October 13 ([handoff](SM15_1_LAUNCH_HANDOFF.md)).
- **SM15.2 — the Swift/Rust dependency lens:** deferred until after release
  (user decision, October 13). The existing resolution yields no imports on
  real crates and apps; package-level `references` serve as the v1 lens.

**Result:** Atlas shows the `Process` launch of `atlas-runtime` through
`Bundle.url(forAuxiliaryExecutable:)` with a literal name, the explicit
unresolved scripted embedding with its reason, and pipe/storage construction
only where source proves it; ripgrep shows crate structure and binary
dependencies; the dependency lens uses existing Swift/Rust resolution.
**Depends on:** SM06.2, SM06.3, SM11.

**Pass.** Atlas targets, the launch relation and the unresolved binding;
ripgrep without web tiers; no Atlas-specific directory names in any rule.

#### SM16 — Go, Kubernetes, Skaffold and Kustomize

- **SM16.1 — Skaffold, Kustomize and Kubernetes objects: complete** October 13
  ([handoff](SM16_1_KUBERNETES_HANDOFF.md)).
- **SM16.2 — the Go gRPC chain: complete** October 13
  ([handoff](SM16_2_GRPC_HANDOFF.md)). This completes Checkpoint C's
  automated work; the user's acceptance is pending.

**Result:** Online Boutique explains at least one complete cross-service
interaction. **Depends on:** SM10, SM11. **Ground truth:** corpus facts
(Kustomize subset, `mustMapEnv`/`mustConnGRPC` lines).

**Work.** Oracle first. Skaffold artifacts (image → context) and manifests
source including a literal Kustomize `resources` subset (no patches, overlays or
components); Deployment/Service/selector resolution; Go package-scoped,
field-based flow: enumerate every write to a struct field; accept literal env
names, `os.Getenv`, and helper summaries for small local functions; then a
qualified generated client call such as
`NewProductCatalogServiceClient(conn).ListProducts` with checked-in generated
code as interface evidence.

**Pass.** frontend → productcatalogservice `ListProducts` has a reviewable chain
from env value through Service selector and Skaffold context to the server
registration; an unused proto, colliding name, unmatched namespace, dynamic
helper, extra unresolved field write or missing binding cannot create the
edge; `SHOPPING_ASSISTANT_SERVICE_ADDR` produces no connection; the
loadgenerator stays outside the Kustomize context; large maps stay navigable.

**Checkpoint C — representative depth:** SM14–SM16 plus user acceptance.
**v1 release waits for this checkpoint.**

### Stage 7 — qualify and release

#### SM17 — Scale, accessibility and capability claims

- **Automated part complete** October 14
  ([handoff](SM17_MEASUREMENTS_HANDOFF.md),
  [support matrix](MAP_SUPPORT_MATRIX.md)). The keyboard, VoiceOver,
  minimum-window, pan and zoom, and 30-second comprehension checks are the
  user's and pending.

**Result:** measured limits and a truthful support matrix. **Depends on:** the
checkpoint being qualified.

**Work.** Run the corpus and negatives plus a larger monorepo and a
generated-heavy case when disk allows. Measure inventory/analysis time, worker
peak memory, cache size, added control latency during analysis, helper latency
and pan/zoom on the documented Apple Silicon host. Review copy against real
partial, unresolved and failed states.

**Pass.** All critical oracle facts present and zero forbidden ones; the
determinism matrix (cold/warm/restart/relocated, shuffled completion,
mtime-only, global excludes, converging histories, version bumps changing the
right identity, geometry stable across sessions, per-JSC-version equality);
no obstructing geometry in accepted scenes; keyboard, VoiceOver and minimum-
window results recorded; the user's 30-second comprehension acceptance on the
representative cases.

#### SM18 — Release the accepted map checkpoint

**Result:** one source-matching candidate with accurate support, privacy and
install documentation, joining R4–R6. **Depends on:** SM17 and the release
gates in the worktable.

**Pass.** The candidate's exact identity matches the passing evidence; the
frozen-candidate regression, accepted UI/provider journeys, independent
source/artifact review, dependency notices (ELK, YAML crate, catalog data),
signing/notarization and preserved-data installation pass; unperformed
human/credential gates stay pending and block a release-ready claim.

### Stage 8 — coverage for personal projects (added October 14)

The user's own repositories (`paloma-data`, `pixel-pane`, `tigermonkey`) map
to one card each with no connections, while Atlas maps richly. The
[coverage review](MAP_COVERAGE_REVIEW_OCT14.md) ran the analyzer on all four,
found the causes (one card per declared system; no Python imports or Swift
reference lens; Dockerfile-without-Compose, Supabase and Cloudflare unread;
previews ranked by ID; a vendored bundle flagging "Partial map"; Atlas's own
launch chain broken by a refactor) and defines **SM19–SM27** in priority
order, with results, work and pass conditions in the same form as the tickets
above. They are the next map work after the user's Checkpoint C acceptance
and the release items, or alongside them at the user's choice. Same tags as
the rest of the plan: Claude Opus 5.5 / high, one light fresh review each.

## 5. Checkpoints

| Checkpoint | Tickets | Meaning |
| --- | --- | --- |
| A — visible map | SM01–SM11 | Redesigned map for every repo: structure for all parsed families; FastAPI deployment flows and backend internals; agent overlay. |
| B — complete redesign | + SM12–SM13 | Task context from the map; refresh on change; legacy editor removed; upgrade safe. |
| C — representative depth | + SM14–SM16 | TypeScript, Swift/Rust and Go/Kubernetes depth. **Release gate.** |
| Release | + SM17–SM18 | Joins the R4–R6 release queue. |

**Expansion queue after C, one adapter at a time** (declares subset/version,
positive and negative fixtures, determinism/provenance tests, coverage):
JVM (Maven, literal Gradle → Spring), .NET (csproj/sln → ASP.NET), PHP/Ruby
(Composer/literal routes), C/C++ (literal CMake/Bazel, supplied compile
metadata), data/messaging/infrastructure (SQL, OpenAPI/AsyncAPI/protobuf,
concrete resources). Plugins and AI stay deferred; keep the adapter boundary
suitable for a later pinned, isolated plugin host.

## 6. Verification discipline

For each ticket: define the result and checks, implement, run the affected
suites and an applicable build, obtain the fresh Opus review, repair, integrate
locally, update the worktable. Reviewers inspect source and evidence and do not
rerun unchanged full suites by default. Documentation changes need link/diff
checks only. After two bounded attempts at the same failure without a new
finding, change approach or record the blocker and move on.

Across an accepted checkpoint: **truth** (critical facts present, forbidden
absent, inventory coverage separate from semantic recall); **determinism** (the
SM17 matrix); **safety** (no repository code execution, no `.env` substitution,
bounded malformed input, no source mutation, worker and helper failure
isolation, no task/session loss, mixed protocol versions, stale-proof
rejection); **usability** (readable first view, visible hidden children,
drill-down, accurate arrow meaning, Back/All Projects, input ownership, small
windows, accessible outline); **performance targets to measure** (structure
≈ 1 s and supported view ≈ 5 s at ~2,500 files/25 MiB; < 50 ms p95 added
control latency during analysis; 60 fps on an accepted visible scene; 256 MiB
starting worker memory target).

**Storage:** the user frees disk before implementation. Recheck before builds,
helper integration or corpus cloning; record a blocked check rather than
deleting anything.

## 7. Starting the implementation session

> Execute `docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md` (revised by the second
> October 12 review). I select Claude Opus 5.5 / high for all SM tasks and their
> fresh independent reviews. Read AGENTS.md and WORKTABLE.md. SM00 is complete
> at `2d6b37a`; start SM01. Work one ticket at a time: define the result and
> checks, implement, run the affected checks and a build, obtain the fresh Opus
> review, integrate locally, update the worktable, then take the next ticket in
> order. Keep application changes in Documents/atlas and corpus/helpers in
> Documents/helpatlas. Preserve the local, automatic, evidence-only and
> deterministic contracts. Confirm with me before SM13 removes the legacy
> editor. Record real UI acceptance and storage/credential blockers honestly.
> Do not push, publish, launch production or expand the release scope.

A later session inspects current source before relying on the §2 anchors.

## 8. Mapping from the first-review ticket IDs

| First review | This plan | Change |
| --- | --- | --- |
| SM00 | SM00 | Unchanged; complete. |
| SM01 | SM01 + SM02 | Split: engine-neutral contract/fixtures/validator/native reference first; helper, embedding, measurements and decision memo second. Overview is flat cards. |
| SM02 | SM03 | Adds TypeScript corpus and declarations-only oracle; protocol doc moved here. |
| SM03 | SM04 + SM05 | Split: worker/inventory (process lifecycle) from store/cache/protocol/client (G2 registration added). |
| SM04 | SM06.0–SM06.3 | Adds the fallback/ownership tier; per-family sub-tickets; pbxproj parser reuse. |
| SM05 | SM07 + SM08 + SM09 | Projection, native redesign (in place, no toggle), agent overlay. |
| SM06 | SM10.1 + SM10.2 | YAML crate choice and caps made explicit. |
| SM07 | SM11 | Unchanged. |
| SM08 | SM12 | Unchanged in intent. |
| SM09 | SM13 | Now also removes the legacy editor/roles/dragging (user decision). |
| SM10 | SM15 | Swift/Rust depth. |
| SM11 | SM16 | Go/Kubernetes. |
| — | SM14 | New: TypeScript depth (user priority). |
| SM12 | SM17 | Unchanged. |
| SM13 | SM18 | Release now waits for Checkpoint C (user decision). |
