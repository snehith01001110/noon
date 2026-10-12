# Repository systems maps — Sol execution plan

> **Current next action: Claude review and revision.** The user's latest request
> is for a fresh Claude session to thoroughly review and improve this proposal
> before implementation. Read [the review handoff](CLAUDE_REPO_MAP_REVIEW_HANDOFF.md).
> All SM tickets remain pending; the later Sol bootstrap is not the current task.

**Status: analysis complete; implementation pending.** Prepared October 12, 2026
after the user's request for further analysis and a plan to execute with Sol.
Application source baseline: `b4e3b0e`; research documentation baseline: `56880b8`.
This document makes the sequence in [the research plan](REPO_SYSTEMS_MAP_PLAN.md)
concrete and supersedes its M0–M7 table where this document is more specific.
[AGENTS.md](../AGENTS.md) and [WORKTABLE.md](WORKTABLE.md) retain authority over
execution, reviews, process ownership and release gates.

**Recommended outcome:** a native, automatic systems diagram that explains the
repo's declared applications, components and supported interactions at a glance,
then exposes source evidence and deeper structure as the user explores. Keep
local analysis and deterministic generation as the foundation. Ship built-in
adapters behind a shared contract; add third-party plugins or AI only after a
measured need appears.

## 1. Decisions that are settled

- Support diverse local repositories through composable manifest, language,
  framework and interface/configuration adapters. Inventory and honest source
  structure remain available when architectural semantics are unsupported.
- Generate the map automatically. No manual grouping, relationship creation,
  node positioning or hidden dependence on prior editing/navigation history.
- Draw only relationships supported by source/configuration evidence. A static
  call is not observed traffic; a configured endpoint is not a successful
  connection; a package import is not data flow.
- Show major systems and immediate component previews together. Nested boxes
  visibly advertise their children; zoom/focus reveals further detail.
- Keep facts and canonical geometry reproducible for identical input and the
  same declared analyzer/layout/view versions. No host environment, installed
  tool discovery, random UUIDs, timing or optional AI in the canonical input.
- Preserve the native app, provider sessions, ISO workspaces, creation baselines,
  permissions, historical task context and existing repository identities.
- Keep project changes in `Documents/atlas`. Keep test repos, probes, temporary
  outputs and helper evidence in `Documents/helpatlas`.

The execution target is **GPT-6.1 Sol / High**, consistent with the user's request
to execute with Sol and their existing campaign selection. These are the model
tags for the SM implementation/design/review tickets below, not an observation
of this planning session's model/effort. Honor the standing override where it
applies; the bootstrap prompt explicitly selects this setup for the new map
tickets as well. Do not switch global settings.

The current independent **plan review** is explicitly assigned to Claude by the
user. The Sol tags above concern later implementation and its source reviews;
they do not override that newer review request.

## 2. Findings that change implementation

| Finding | Consequence |
| --- | --- |
| Existing unchanged ripgrep scans produced different revisions/coverage diagnostics, while visible nodes/edges stayed identical. | Separate semantic/evidence/progress revisions. Timeouts cannot define a completed map's facts. |
| The fully expanded FastAPI example fits 13-point text at only **6.88 points** in an 1100 × 650 canvas. A compact overview is **1056 × 428**, fitting at 1:1. | Build a readable projection before applying layout. Merely replacing the engine will not fix the map. |
| Expanded synthetic 12-/30-system diagrams shrink text to about **3.92/1.60 points** on fit; collapsed cards alone are still too dense. | Use bounded component previews, an outline and focused scenes. Arbitrary large graphs cannot be completely readable in one small viewport. |
| Fifteen follow-up ELK runs across five small/synthetic cases produce one geometry per case after canonical ordering. Limited overlap checks pass. | ELK remains the preferred candidate, subject to native worker, rendering and signing gates. These results do not establish production performance or general layout quality. |
| Existing task scopes only accept source-area IDs and are preserved in draft/session history. | Introduce separately negotiated architecture context. Never disguise an architecture entity as an existing area. |
| FastAPI uses `app.frontend()` and a settings validator; Online Boutique uses Skaffold image bindings and Go helper functions. | Versioned API rules and bounded local value-flow analysis are necessary. Names, folder proximity and shared interface definitions are insufficient. |
| A slow inspection RPC can still close the provider-owning runtime. | Repair that defect before integrating heavier indexing. Use owned map workers and bounded admission. |

The [follow-up analysis](../../helpatlas/repo-map-research-2026-10-12/research/followup-analysis.md)
contains the source findings and limits. The
[proof obligations](../../helpatlas/repo-map-research-2026-10-12/research/proof-obligations.json)
record 25 verified source anchors for five manually reviewed cases, with remaining
binding obligations. They seed the test oracle; they are not extractor results.
The [compact diagram preview](../../helpatlas/repo-map-research-2026-10-12/design/compact-overview-followup.png)
uses actual layout coordinates with manually supplied facts/previews.

## 3. Architecture and contracts to implement

```mermaid
flowchart LR
    R[Local repository] --> I[Bounded read-only inventory]
    I --> W[Owned indexing worker]
    W --> A[Built-in adapters and binding resolver]
    A --> F[Versioned facts and source evidence]
    F --> S[Atomic immutable snapshot]
    S --> P[Deterministic overview or focus projection]
    P --> L[Owned native layout helper]
    L --> C[Native canvas and accessible outline]
    S --> E[Evidence inspector and task context]
```

### 3.1 A shared fact model, with explicit meanings

Create a new `architecture_map_v1` capability and model. Preserve `project.graph`
schema 1/2 and its source-area identities for existing clients/history.
Recommended implementation home: `Runtime/src/architecture/` with a matching
`ArchitectureProtocol.swift` in AtlasCore. Freeze wire details in a short protocol
document during SM01; these are proposed names, not existing APIs.

Minimum records: `Entity`, `Relation`, `Evidence`, `Context`, `Coverage`,
`ViewOccurrence`, `Snapshot`. Entity kinds cover application, module/library,
component, source group, interface/endpoint, datastore and channel. Occurrences
let one source entity participate in several deployment contexts without
inventing duplicate facts or forcing multiple logical parents into a single tree.

| Relationship family | What the diagram may claim |
| --- | --- |
| Contains / builds / packages | Declared containment or artifact construction; no implied successful build or deployment. |
| Imports / references | Source or build dependency; separate from interaction arrows. |
| Registers / serves | A resolved framework registration with path/prefix/condition evidence. |
| Configured endpoint | An explicit address/binding in a named configuration context. |
| Calls | A resolved call site and target interface/client; possible static interaction. |
| Reads / writes | A recognized operation and supported receiver-to-storage binding. Importing an ORM is insufficient. |
| Publishes / receives | Explicit producer/consumer operation and channel binding, retained as distinct directions. |
| Starts after | Deployment ordering only; hidden from the default interaction view. |

Freeze arrow directions with the schema: calls/queries/writes run from the
initiating component to the receiving service/store and use those explicit
verbs; message flow runs producer → channel → consumer. A query arrow describes
the request, with returned data/schema in its evidence details. Configured
endpoint arrows are visibly distinct. Do not silently reverse an operation into
a response-data arrow or reuse import arrows as data flow.

Every relation carries supporting evidence, conditions and context. Multiple
facts may form a proof chain. Preserve unresolved endpoints as unresolved
interfaces or coverage items; never match separate projects by name/port alone.
An aggregated arrow retains exact member relation IDs and its semantic family.
Opposite directions, different protocols and mutually exclusive conditions must
not disappear into an ambiguous count.

Use source lines/configuration pointers in the inspector. Evidence is bound to
the captured file content digest, not just a path and current line number. A
stale source location offers refresh rather than opening an unrelated line as
proof. Redact known credential fields, URL credentials and sensitive query
values from derived labels, evidence snippets, persisted facts and logs. Retain
proof locations and safe structural bindings. Keep raw captured source/CST data
in bounded memory by default; persistent caches should retain validated facts,
safe summaries and input hashes rather than copying unredacted source files.

### 3.2 Deterministic input and publication

Define four separate identities:

1. **Input fingerprint:** admitted relative path bytes, file kind/content,
   relevant ignore/configuration inputs and explicit analysis context. Include
   working-tree changes and eligible untracked files; HEAD alone is insufficient.
2. **Semantic revision:** stable entities, typed relationships, conditions,
   supported role facts and deterministic coverage. Exclude timing, absolute
   roots, project UUIDs and source-coordinate churn.
3. **Evidence revision / publication ID:** exact source digests/ranges and the
   input/analysis version that backs those semantic facts. All pages and task
   captures reference an immutable publication.
4. **View revision:** projected entities/relations, labels, fixed dimensions,
   projection policy and layout-engine/profile version. A comment-only edit can
   update evidence without moving the diagram.

Entity keys use versioned repository-relative qualified identities. Keep Atlas's
project UUID in the envelope/UI namespace, outside equivalent-repo canonical
facts. Renames may change an entity key; never reuse its key for a different
entity because the label happens to match. Canonical sorting uses byte order,
not locale, hash-map iteration or asynchronous completion order.

Enforce deterministic size/count/AST-work budgets, reserving a declaration phase
before deeper source analysis. A supported subset can complete with explicit,
reproducible omissions. Wall-clock cancellation, transient unreadability or
worker termination leaves an incomplete job and the last completed snapshot;
it cannot publish an arbitrary prefix as a finished analysis. Do not include
elapsed-time diagnostic counts in the semantic revision.

Capture immutable admitted input bytes or content-addressed input records.
Analyze one captured generation consistently; source changes enqueue another
generation. Revalidate freshness before presenting it as current. Stale data is
visibly stale, and late worker results cannot replace a newer publication.

Cache parsing in bounded memory by bytes + parser/version/options; cache facts by their full
input dependencies; invalidate resolution for new competing declarations,
deleted files, changed manifests/profiles and previously absent dependencies.
Cold rebuild and incremental rebuild must converge to identical canonical
output. Treat watchers as hints and reconcile after event loss/restart.

Do not execute repository scripts, build files, package hooks, interpreters,
language servers, plugins, template renderers or dependency installation during
import. Reuse the constrained Git reader, which already disables hooks,
fsmonitor and lazy fetching. Do not follow source symlinks out of the root,
fetch remote references, inspect running services, or expand the host's secrets
and environment. Parse configuration variables symbolically.

### 3.3 Adapter composition and coverage

Each built-in adapter declares its version, input formats, supported API/version
range, required fact kinds, emitted fact kinds and deterministic budget. It
consumes read-only bounded inputs and emits facts, proof references and explicit
unsupported/ambiguous items. Core validation owns namespaces, limits,
deduplication, ordering and provenance integrity.

Use four responsibilities: declarations/build bindings, language bindings,
framework operations, and deployment/interfaces. Shared bounded value-flow
rules handle literal strings, assignments, qualified imports, receiver aliases
and explicitly supported local helper summaries. Do not start with a general
whole-program analyzer. Unsupported reflection, metaprogramming, dynamic DI,
arbitrary configuration validators or runtime-generated routes terminate that
proof chain without suppressing independent facts.

Represent deployment variants as named contexts. The automatic initial view
shows base declarations, with conditional items visibly conditional. If several
independent configurations exist, expose them in a deterministic context list;
do not guess which is deployed. Selecting a context is a view filter, not manual
map editing. Compose merges/profiles must follow documented semantics for the
implemented subset; unsupported overrides stay separate/unresolved.
[Compose merge rules](https://docs.docker.com/reference/compose-file/merge/),
[profiles](https://docs.docker.com/reference/compose-file/profiles/) and
[interpolation](https://docs.docker.com/compose/how-tos/environment-variables/variable-interpolation/).

An initial FastAPI rule must recognize the pinned repo's actual
[`app.frontend()` API](https://fastapi.tiangolo.com/tutorial/frontend/). An Online
Boutique rule needs its explicit [Skaffold image/context mapping](https://skaffold.dev/docs/design/config/).
Framework recognition based on a dependency name alone cannot authorize an
operation rule. Checked-in generated bindings can supply explicit interface
evidence; a blanket generated-file exclusion must not silently break that proof.

Publish capabilities per subproject: declarations, supported interactions,
unresolved bindings, excluded inputs and freshness. Avoid a misleading
"95% understood" based on files counted. A library gets modules and dependencies;
an infrastructure repo gets declared resources/bindings; an unsupported language
gets labeled source structure with no invented service/data-flow semantics.

### 3.4 Projection and native interaction

Use two deterministic scene types over the same facts:

- **Overview:** major declared systems with up to four immediate component
  previews per card and an explicit remaining-child count. Rank previews by
  declared entry/registration role, evidenced boundary interaction, then stable
  identity; mark this as a preview, never exhaustive contents. Do not create
  architectural boundaries from visual clustering or folder names alone.
- **Focus:** the selected component's internal graph plus a bounded set of
  external interfaces/reference nodes. Breadcrumbs, the outline and Back retain
  context. Every boundary port identifies the underlying entity/relation.

Semantic zoom changes detail within the current scene; it does not repeatedly
invoke layout or move siblings at a threshold. Entering a deeper focus scene is
an explicit navigation transition (disclosure/double-click/keyboard, or an
intentional zoom-into action with hysteresis). Store canonical geometry per
scene; preserve the camera/selection separately. Merely scrolling through the
threshold must not oscillate between layouts.

Use fixed, versioned geometry/label bins and a pinned layout profile instead of
feeding platform-dependent font measurements into canonical positioning. Native
system typography renders inside those bounds. Use SF system text for labels,
monospaced system text for symbols/paths, and readable secondary text. Truncate
with full text in the outline/inspector; do not shrink labels to make arbitrary
graphs fit. An accessibility text-size profile is an explicit presentation
profile, not an unexplained canonical-map change.

The FastAPI overview must fit the 1100 × 650 reference canvas at approximately
normal size with labels at least 12 points. For larger scenes, maintain a
readable entry viewport and provide a minimap/outline; a full-extent Fit may be
an orientation view with reduced detail, never the only way to find components.
Use declaration-backed hierarchy to reduce clutter, not fabricated "business
domains" or forced frontend/API/database tiers.

Draw directed orthogonal connections with short typed labels, stable ports and
evidence in the inspector. Keep configured relationships visually distinct from
code calls and use both text/line style and color. The default view prioritizes
interactions; imports/build/startup relationships remain accessible through a
dependency lens. A selected static path can highlight supported links, but must
not invent a runtime trace or ordered execution sequence.

Preserve the October UI repairs: proper content margins, comfortable click
targets, blank-canvas deselection, Escape dismissal, focus/All Projects framing
and Return-to-send in chat. Graph shortcuts apply only while the graph owns
focus; they cannot intercept terminal input, composing text or IME confirmation.
Use native disclosure, tooltips, focus rings and an accessible outline mirroring
the graph. Verify minimum window, light/dark appearance, Increase Contrast,
Reduce Motion and keyboard navigation. Keep session cards/activity outside the
canonical source geometry so live work does not rearrange the repo.

Treat partial coverage as useful output, not a failed import. Suggested state
copy, adjusted to the actual condition:

| State | User-facing explanation/action |
| --- | --- |
| Declarations ready; deeper analysis active | "Structure ready. Mapping supported connections…" Keep the current view usable. |
| Unsupported semantics | "Source structure ready. Connections for this stack aren't mapped yet." Offer source/dependency navigation. |
| Ambiguous destination | "This connection's destination couldn't be resolved from source." Show the relevant declaration and limitation. |
| Interrupted update with a prior snapshot | "Map update didn't finish. Showing the previous map." Offer a bounded Retry. |
| Stale source proof | "This file changed after the map was built." Offer Refresh map. |

Reserve error alerts for actual failures. Keep internal adapter codes, parser
stacks and protocol details in expandable diagnostics, not the primary message.

### 3.5 Worker and protocol boundaries

- Keep provider lifecycle ownership in its existing runtime. Add a separately
  owned indexing-worker mode to the trusted runtime executable, with bounded
  read-only inputs and validated fact output. Run at most one deep analysis job
  initially; coalesce superseded generations and yield between deterministic
  units. A worker has no session database mutation or provider-control authority.
- Host pinned local ELK/JavaScriptCore in a separate signed native layout helper.
  Prefer a small Swift `Process` helper with explicit PID ownership and bounded
  JSON I/O for the first implementation; XPC is an alternative if it meets the
  same hard-cancellation/ownership requirements. No browser canvas or Node
  runtime dependency in the shipping application.
- Timeouts terminate only the owned worker, never the provider runtime or a
  process group shared with a user session. Validate worker exit, late replies,
  bounded stderr, restart and stale-generation rejection. A background thread
  alone does not contain a native parser/engine crash.
- Add a small negotiated job/snapshot interface, provisionally
  `project.architecture.refresh/read/children/evidence`. Refresh acknowledges a
  bounded idempotent/coalesced job quickly; reads return completed snapshots and
  status. Pagination binds to a publication ID. Do not keep a normal UI RPC open
  for a long indexing operation, and do not let polling consume control capacity.
- Validate geometry IDs, finite coordinates, dimensions, hierarchy, edge
  endpoints, counts and output size. Strip engine-only fields such as `$H` and
  quantize the whitelisted geometry before checksumming. Validate after
  quantization, including boundary/label safety margins.

The existing JavaScriptCore CLI shim only establishes feasibility. Do not ship
its dummy cancellation/timer behavior. The native helper must work under the
actual hardened signing settings without relaxing the main app's security just
to make the engine work. Bundle dependency licenses/notices as part of that task.
If two bounded native attempts yield no new diagnosis, checkpoint the blocker
and compare Graphviz/current native layout on the same projection fixtures.

### 3.6 Existing tasks and migration

Keep legacy `TaskScope` records byte-for-byte in draft/session history. Add a
separate capability, provisionally `architecture_task_context_v1`, with a bounded
capture of project ID, publication ID and at most 16 selected entity identities,
names and safe source references. The server validates capture against that
publication. Persist the resulting context once with the draft; launch uses that
captured context and existing draft identity checks, not a freshly reinterpreted
map. Keep it within the existing request/metadata bounds (initially 16 KiB).

Context remains a request to the provider, not a file-access boundary or proof
that the provider worked there. Show the exact captured summary before launch.
If an entity later disappears, show the historical context as historical. Do
not silently map it to an unrelated source area, widen it to the project, or
rewrite the effective prompt of an existing task.

Preserve old manual area configurations and saved positions for history/rollback,
but do not let them influence the new canonical map. Remove their editing
controls from the automatic map. Add separate architecture presentation state
and caches; no destructive conversion of existing preferences or project data.
Negotiate old/new capabilities in both directions before adding request fields.

## 4. Ordered implementation tickets

All tickets are **pending**. Implementation, scoped UI and independent review
target for each is **GPT-6.1 Sol / High** as described above. Work on
one observable implementation result at a time. Substeps with separate diffs
receive their own fresh review; do not accumulate an unreviewable mega-change.

### SM00 — Contain inspection timeouts

**Result:** a slow map/diff/preflight read cannot stop unrelated sessions.
**Depends on:** nothing; this is the existing release blocker.

Start in `RuntimeClient.swift`, `InspectionQueue.swift`, `server.rs` and existing
timeout/inspection tests. Classify exact observational methods; retain wire
reservations after local timeout until completion/disconnection; bound both
in-flight and expired requests. Preserve uncertain-outcome rules for mutations.
Do not simply increase deadlines or make every operation freely retryable.

**Pass:** delayed/late replies, repeated refresh, queue saturation, navigation
cancellation and malformed inspection payloads behave as specified; concurrent terminal
input/resize/explicit stop remain usable; an inspection timeout never calls the
runtime-wide failure path. Include process ownership and shutdown/restart cases.
Keep actual runtime EOF/corrupt transport distinct from a bad inspection result;
do not silently accept a broken control protocol to make this test pass.

### SM01 — Freeze the canonical contract and independent oracle

**Result:** Swift/Rust agree on typed facts, evidence, contexts and revisions.
**Depends on:** none; complete before downstream implementation.

Add the versioned model/protocol and hand-authored fixtures. Seed them from the
pinned seven-repo corpus and five proof-obligation cases, then finish the source
binding/negative expectations before implementing each adapter. Put permanent
small regression fixtures in Atlas's normal test locations; corpus checkouts and
temporary oracle/probe artifacts stay in helpatlas.

**Pass:** round-trip and rejection tests cover IDs, byte-safe paths, bounds,
invalid/cyclic containment, dangling proof references, incompatible conditions
and mixed protocol versions. The expected answers are source-reviewed, not
snapshots copied from the future extractor. Equivalent repo roots produce equal
canonical identities after removing the project envelope.

### SM02 — Capture bounded deterministic inputs

**Result:** unchanged admitted input produces the same captured inventory/profile.
**Depends on:** SM01.

Reuse safe inventory/Git-reading components in `code_map.rs`, `review.rs` and
`graph_index.rs`; keep new publication semantics separate. Define deterministic
file/byte/configuration/AST-work budgets and typed exclusions. Preserve independent
declaration work when source parsing is unsupported or oversized.

**Pass:** shuffled traversal, changed mtimes, relocated checkout and cold/warm
inputs match; source edits/renames/deletes/ignore changes invalidate correctly.
Fixtures cover symlinks, gitlinks, raw/Unicode paths, binaries, malformed config,
oversized files and source changes during capture. Sentinel hooks/build scripts
never execute. Cancellation cannot become a completed semantic omission.

### SM03 — Add owned background analysis and immutable snapshots

**Result:** indexing progresses behind a responsive, bounded snapshot API.
**Depends on:** SM00–SM02.

Add the trusted index-worker mode, job ownership/coalescing, short RPCs and atomic
publication. Start with an honest inventory-only publication, not a large
framework implementation. Reuse framing and process-management components where
their ownership contracts fit. Keep caches separate from session records.

**Pass:** cancel/crash/hang/restart tests retain the last complete snapshot;
superseded results never publish; malformed output is contained; refresh storms
remain bounded; concurrent session controls keep working. Interrupted publication
cannot leave mixed-generation pages or alter a project/session/workspace.

### SM04 — Establish useful package/workspace structure

**Result:** web, Python and Rust projects show declared modules/targets instead of
only folder boxes. **Depends on:** SM01–SM03.

Implement the adapter contract and bounded JSON/TOML declarations for package.json
workspaces, Python project metadata and Cargo workspace/target/path dependencies.
Keep ambiguous globs, optional dependencies, build conditions and dynamic settings
explicit. Split the format adapters into small reviewed changes. Reuse existing
parsers without importing timing-dependent old graph publication behavior.

**Pass:** the FastAPI frontend/backend packages and ripgrep's custom `rg` binary
path/local crate references are correct. Optional/conditional dependencies remain
conditional. A directory named `api`/`database` alone creates no service/datastore.

### SM05 — Extract declared systems and build bindings

**Result:** the FastAPI base Compose context has proxy, backend, database and
Adminer with correctly typed configuration relationships. **Depends on:** SM04.

Add bounded Compose and literal Dockerfile stage/COPY/context parsing, with a
pinned parser dependency and notices. Implement a documented subset of aliases,
merges, profiles and symbolic interpolation. Keep startup ordering separate from
connections. Resolve the backend image/source context and packaged frontend
artifact declaration without executing a build. Add a separate, bounded Traefik
Docker-label rule for the illustrated HTTP routes: prove provider enablement,
router/service/port binding and supported conditions. Document any framework
default used in the proof; do not invent routing from a proxy image name.
[Traefik's service-assignment rules](https://doc.traefik.io/traefik/reference/routing-configuration/other-providers/docker/)
cover the one-service label case; ambiguous multiple-service cases need explicit
binding or an unresolved result. Keep Compose, Dockerfile and routing rules as
separate reviewed substeps.

**Pass:** no invented separately deployed frontend; no Adminer→DB traffic arrow
from `depends_on` alone; no host `.env` expansion. Invalid/ambiguous URLs or
overrides or proxy-service bindings withhold only the affected claim. YAML expansion/depth/output limits
and configuration redaction have negative fixtures.

### SM06 — Prove the first code-level interaction slice

**Result:** FastAPI app/router/component relationships explain what the backend
contains and expose their source proof. **Depends on:** SM04–SM05.

Add bounded Python binding/value-flow support and versioned FastAPI registration,
frontend-serving and SQLModel/Pydantic rules. Start with app→API routers and
conditional private routes. Add session/operation/storage chains only when the
receiver and settings transformation are supported. Do not label the configured
DB endpoint as a proven read/write operation while that chain is incomplete.

**Pass:** all designated critical FastAPI facts and zero forbidden facts;
alias/shadowing/reassignment, unused imports, dynamic factories and changed
validators break unsupported claims correctly. Every arrow's proof opens the
right captured source. Coverage explains omissions in ordinary language.

### SM07 — Build deterministic overview and focus projections

**Result:** a small evidence graph becomes an understandable systems/component
diagram before rendering. **Depends on:** SM01 and representative SM05–SM06 facts.

Implement occurrence/parent selection, four-component previews, remaining-child
counts, context filters, typed edge aggregation, boundary ports and focused
subgraphs in testable model code. Keep unresolved endpoints visible without
connecting them to guessed implementations. Separate all-project packing from
each repository's canonical coordinates.

**Pass:** each rendered item traces to canonical facts; aggregation loses no
direction/type/context distinction; cycles and shared modules stay explainable;
source order, project UUIDs, active sessions and navigation history do not affect
the scene's canonical payload. All hidden content remains discoverable.

### SM08 — Qualify the native layout helper

**Result:** a bounded, cancellable native helper returns deterministic valid
geometry for overview and focus fixtures. **Depends on:** SM07 fixtures.

Integrate pinned ELK with JavaScriptCore in the owned helper and add its build,
embedding and signing configuration. Measure startup, peak memory, queue behavior
and cancellation. Compare Node research/JSC/native geometry after normalization;
shipping runtime must not depend on Node. Do not copy the research host shim as
the production implementation.

**Pass:** finite/bounded validated output, nested ports/labels, self/cyclic/shared
connections, collision checks and repeat/cross-process geometry equality;
worker kill/restart leaves sessions alive; hardened helper/signature and packaged
license checks pass. The compact FastAPI scene meets the readability target.
Retain concrete failures; use the bounded alternative-engine gate if necessary.

### SM09 — Integrate the native map and navigation

**Result:** the user can understand, enter, inspect and leave nested components
without losing their place or disrupting a session. **Depends on:** SM03, SM07–SM08.

Integrate through AtlasCore workspace state and the relevant `WorkspaceModel`,
`WorkspaceCanvasModel`, graph views and inspection coordinator. Keep models
testable without launching the production app. Deliver overview, focus,
breadcrumbs, child cues, outline/search, evidence inspector and coherent loading,
partial, stale and failure states. Disable manual structural editing in this map.

**Pass:** navigation/model tests plus a build; bounded isolated UI checks or user
acceptance for readable text, large click targets, native trackpad behavior,
focus/All Projects framing, blank-space deselection, Escape, text-input ownership
and keyboard/VoiceOver outline access. Actual UI acceptance stays pending until
performed; rendering/build success alone does not establish it.

### SM10 — Bridge architecture selection into task creation safely

**Result:** a new task can capture the selected component as explicit context
while old tasks retain their original context. **Depends on:** SM01, SM03, SM09.

Implement the separately negotiated architecture context through AtlasCore,
`task_scope.rs` or an adjacent new module, draft/session metadata, server launch
validation, `NewTaskView`, `AtlasStore` and inspector display. Keep the legacy
field and effective-prompt history unchanged. No silent area-ID conversion.

**Pass:** preserved-data migration, draft retry/idempotency, restart, stale/deleted
entity, foreign publication, oversized input and old/new client-runtime cases.
The same saved draft always launches with the same captured context. Ordinary
project task creation remains available if architecture analysis is unsupported.

### SM11 — Finish incremental convergence and upgrade behavior

**Result:** edits/reopen/upgrade converge to the clean map while preserving data.
**Depends on:** SM02–SM10.

Complete dependency-aware invalidation, negative dependency tracking, bounded
cache retention/eviction and presentation migration. Preserve old area/manual
layout data without applying it to the new automatic scene. Test worker
interruption and the immutable publication pointer around persistence boundaries.

**Pass:** cold/warm/restart/relocated and two converging edit histories produce
identical completed facts/geometry. Comment-only edits refresh proof without
unnecessary layout movement. Existing projects, scopes, sessions, baselines and
workspace ownership survive a preserved-copy upgrade and cache removal/rebuild.

### SM12 — Validate native-app and library maps

**Result:** Atlas and ripgrep demonstrate that the design is useful beyond web
apps. **Depends on:** SM04 and SM07–SM11.

First add literal SwiftPM/Xcode target/product/source membership in a separate
reviewed adapter change. Then add reusable, resolved native process/pipe and
local-storage construction rules for the Atlas snapshot where source proves
them. Do not special-case Atlas directory names or infer an IPC connection from
a module import. Keep the CLI/library dependency view first-class.

**Pass:** correct native targets/components and the designated proven interaction;
unresolved packaging/call bindings remain explicit. ripgrep has CLI/crate
structure with no fake web tiers. Both cases pass source-proof, determinism and
human comprehension checks appropriate to their supported capability level.

### SM13 — Validate distributed services without guessing

**Result:** Online Boutique explains at least one complete, evidenced cross-service
interaction. **Depends on:** the shared model, bindings, contexts and renderer.

Implement two bounded changes: (a) concrete Kubernetes resources plus Skaffold
image/source mappings; (b) Go environment/receiver/local-helper flow and a
qualified gRPC client operation, with checked-in binding/protobuf evidence.
Resolve Service ports/selectors and deployment context explicitly. Keep optional
service/configuration variants distinct.

**Pass:** frontend→ProductCatalog `ListProducts` has a reviewable proof chain.
An unused proto, colliding service name, unmatched namespace, dynamic helper,
missing binding or stale/contradictory interface cannot manufacture the edge.
Larger service maps remain navigable and do not attempt to fit all nested text.

### SM14 — Qualify scale, accessibility and capability claims

**Result:** publish measured limits and a truthful support matrix for the accepted
map checkpoint. **Depends on:** the tickets included in that checkpoint.

Run the pinned corpus and synthetic negatives, then add an infrastructure-only
fixture, unsupported-language fixture and larger monorepo/generated-heavy case
when storage permits. Measure indexing latency, memory, cache size, control
latency and visible-scene pan/zoom on the documented Apple Silicon host. Review
labels/errors with actual partial/unknown/failed states.

**Pass:** all critical oracle facts; zero forbidden connections; convergence
matrix passes; accepted projections have no obstructing node/label geometry;
users can identify main systems, one supported interaction and its proof in
roughly 30 seconds on the small representative cases. Record unsuccessful
answers and fix the cause. VoiceOver/keyboard/minimum-window checks need actual
results, not inferred accessibility from an element tree.

### SM15 — Release the accepted map checkpoint

**Result:** one source-matching candidate with accurate support/privacy/install
documentation. **Depends on:** SM14 and the existing release gates.

Run the required frozen-candidate backend/CLI/migration regression and accepted
UI/provider journeys. Complete independent source/artifact review, current build,
dependency notices, signing/notarization and preserved-data installation checks.
Retain the independent launch/provider/packaging blockers in
[the release review](PUBLIC_RELEASE_REVIEW_OCT12.md); map work does not resolve
them implicitly. No push, publication or production launch without the user's
explicit instruction.

**Pass:** the candidate's exact source/artifact identity matches the passing
regression, migration, review and performed acceptance evidence; signing,
notarization/stapling and installation checks are verified on that artifact.
Unperformed human/credential-dependent gates remain pending and prevent a
release-ready claim. Preparing an accepted candidate does not authorize publication.

## 5. Delivery checkpoints and expansion

**Checkpoint A — useful local map:** SM00–SM11 plus the relevant SM14 checks.
FastAPI provides the first complete declaration-to-components-to-native-diagram
slice; package/workspace and truthful fallback behavior serve other repos.
Keep it a development preview until data preservation and UI acceptance pass.

**Checkpoint B — representative map release, recommended:** add SM12 and SM13,
then SM14–SM15. Atlas/native, ripgrep/CLI, FastAPI/full-stack and Online
Boutique/distributed demonstrate distinct repo shapes. The recommendation is a
map-quality target, not an instruction to reopen every historical release
feature or silently make all future language adapters pre-release requirements.
The user may ship the narrower accepted capability set with honest limits.

**Expansion queue — one adapter at a time:**

| Next family | Start with | Add only with a complete proof chain |
| --- | --- | --- |
| TypeScript/JavaScript frameworks | package/workspace and existing syntax support | Express/Fastify/Next routes, client operations, stores and workers; preserve server/client/build distinctions. |
| JVM | Maven modules and literal Gradle declarations | Spring endpoint, DI and repository calls with profile conditions; qualify against Petclinic. |
| .NET | csproj/solution references | ASP.NET endpoints, supported DI and storage operations; qualify against eShopOnWeb. |
| PHP/Ruby | Composer and literal package/autoload/route declarations | Laravel/Rails framework bindings without evaluating application config. |
| Other Python/Go/Rust apps | Existing language bindings plus entry/build declarations | Framework-specific handlers, client operations and supported async/message APIs. |
| C/C++ and additional native stacks | CMake/Bazel literal declarations and supplied compilation metadata | Qualified interface/process/device/storage bindings; no implicit compiler/build execution. |
| Data, messaging and infrastructure | SQL schemas, OpenAPI/AsyncAPI/protobuf, concrete resource declarations | Query, producer/consumer and resource bindings; never treat a schema as evidence of a caller. |

Each extension declares its supported subset/version, adds independent positive
and negative examples, passes deterministic/provenance/convergence tests and
updates coverage documentation. Broad import support is a platform capability;
complete runtime-flow inference for arbitrary code is not a release claim.

Third-party plugins are deferred. Keep the adapter boundary suitable for a later
pinned, explicit, isolated plugin host; do not add native dynamic-library loading
or repository-installed plugins now. AI is also deferred. If later evaluation
shows a real explanation gap, an opt-in summary over proven facts can be added
without changing the canonical graph or making it require network access.

## 6. Verification and execution discipline

For each implementation change: define the result/checks, implement, run affected
unit/integration suites and an applicable build, obtain the required fresh Sol
review of the frozen diff/evidence, repair findings, integrate locally, and
update the worktable. Reviewers use a fresh context and inspect source; they do
not duplicate unchanged full suites automatically. One concise handoff records
commit, commands/results, review and unperformed checks. Documentation-only
changes need link/diff checks rather than builds.

Test matrix required across the accepted checkpoint:

- **Truth:** all designated critical facts and zero forbidden relationships in
  source-reviewed fixtures. Distinguish inventory coverage from semantic recall.
- **Determinism:** cold/warm/restart/relocated input, shuffled work completion,
  changed mtimes, converging edit histories, profile/adapter upgrades and stable
  per-project geometry with different session/workspace presentation state.
- **Safety:** no repository-code execution; bounded malformed inputs; no source
  mutation; worker timeout/crash/cancel isolation; no task/session data loss;
  mixed protocol versions and stale proof rejection.
- **Usability:** readable first view, visible hidden children, source drill-down,
  accurate edge meaning, working Back/All Projects, keyboard/input ownership,
  small windows and accessible non-canvas navigation.
- **Performance:** measure before advertising. Starting targets from the research
  plan are a structural view around 1 second and supported full view around
  5 seconds for roughly 2,500 eligible files/25 MiB; 60 fps for an accepted visible
  scene; less than 50 ms p95 added terminal/control latency; initial 256 MiB
  per-worker memory target. These are gates to test/revise, not proven results.
  Larger 25,000-file/250 MiB cases require an explicit bounded profile; do not
  silently remove the current inventory/scan limits to meet a size claim.

**Storage precondition:** this analysis observed only about 235 MiB free at its
start. Recheck space before builds, worker integration or larger corpus work.
Use the existing scoped build/evidence locations and helpatlas for new helpers.
If there is insufficient capacity, record the exact blocked check; do not delete
unrelated projects, user files or retained release evidence. No large dependency
installation/build was performed during this follow-up analysis.

## 7. Start a later Sol implementation session after plan review

Use this prompt only after Claude has delivered the plan review and the user
resumes implementation. Read the revised plan/worktable rather than treating
the pre-review ticket sequence as frozen:

> Execute `docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md`. I select GPT-6.1 Sol / High
> for all SM tasks and their reviews, extending my existing override to this plan.
> Read AGENTS.md and WORKTABLE.md, then start with SM00:
> contain inspection timeouts without interrupting sessions. Work one observable
> result at a time, run the affected checks, obtain the required fresh independent
> review and integrate locally before advancing. Keep application changes in
> Documents/atlas and test repos/helpers in Documents/helpatlas. Preserve the
> local, automatic, evidence-only and deterministic map contracts. Record real
> UI acceptance and storage/credential blockers honestly. Do not push, publish,
> launch production or expand the release scope implicitly.

This planning turn starts none of those implementation tickets. The next session
reviews and revises the plan with Claude, then reports back without implementing.
A later implementation session must inspect current source/status before applying
the baseline assumptions.
