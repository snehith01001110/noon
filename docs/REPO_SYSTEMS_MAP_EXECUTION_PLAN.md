# Repository systems maps — execution plan

**Status: revised by the October 12 Claude plan review; implementation pending.**
This is the single authoritative implementation plan for the systems map. The
[Claude review](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md) records the findings, evidence
and changes behind this revision. The pre-review proposal is preserved at
`git show a6e5a76:docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md`; its SM00–SM15 IDs are
superseded by the renumbered SM00–SM13 below (mapping in §8).
[The research plan](REPO_SYSTEMS_MAP_PLAN.md) retains interview, corpus and
technology rationale. [AGENTS.md](../AGENTS.md) and [WORKTABLE.md](WORKTABLE.md)
retain authority over execution, reviews, process ownership and release gates.

Application source baseline: `b4e3b0e`. Review baseline: `9e35fdd`.

**Recommended outcome:** a native, automatic systems diagram that explains a
repository's declared applications, components and evidenced interactions at a
glance, then exposes source evidence and deeper structure as the user explores.
Deterministic local analysis is the foundation. Built-in adapters sit behind a
shared contract. Third-party plugins and AI wait for a measured need.

**What changed in review, in short:** the first user-visible result now arrives
after SM05 instead of the old SM09. The layout/signing unknown is retired before
analysis work begins. The new map ships first as an opt-in preview beside the
unchanged legacy map, so task scoping and release work are not held hostage.
Incremental caching becomes a pure per-file cache with full resolution, which
removes a class of convergence bugs. Concrete corrections cover the Compose
default context, tracked `.env` files, global Git excludes, the FastAPI settings
validator, Kustomize, the two-slot inspection lane and Atlas's scripted runtime
embedding.

## 1. Decisions that are settled

These come from the user and are not reopened by this plan.

- Support diverse local repositories through composable manifest, language,
  framework and interface/configuration adapters. Inventory and honest source
  structure remain available when architectural semantics are unsupported.
- Generate the map automatically. No manual grouping, relationship creation,
  node positioning or hidden dependence on prior editing/navigation history.
- Draw only relationships supported by source/configuration evidence. A static
  call is not observed traffic; a configured endpoint is not a successful
  connection; a package import is not data flow; a name is not a role.
- Show major systems and immediate component previews together. Nested boxes
  visibly advertise their children; zoom/focus reveals further detail.
- Identical repository input with the same declared analyzer/layout/view
  versions yields the same completed map. No host environment, installed-tool
  discovery, random UUIDs, timing or optional AI in the canonical input.
- Keep the app responsive and native. Preserve the October spacing/click
  targets, framing, blank-space deselection, Escape dismissal, chat Return/IME
  behavior, provider sessions, ISO workspaces, creation baselines, permissions,
  historical task context and existing repository identities.
- Project changes stay in `Documents/atlas`. Test repos, probes, temporary
  outputs and helper evidence stay in `Documents/helpatlas`.

**Model tags.** Implementation, scoped UI and independent source reviews for SM
tickets target **GPT-6.1 Sol / High**, the user's stated choice for executing
this plan and their standing campaign override. These tags do not describe the
model of any planning or review session. The October 12 plan review was done by
Claude at the user's explicit request; that does not change the Sol tags.

**Open user decisions.** Two product questions belong to the user and are not
assumed settled. Neither blocks starting SM00–SM05.

1. Whether the v1 public release waits for any map checkpoint. This plan assumes
   it does not: SM00 is shared with the release queue, and the new map ships as
   a preview until the user accepts it. Release blockers stay in the worktable.
2. Whether the legacy area editor stays reachable once the systems map becomes
   the default (SM09). This plan assumes the legacy source map stays available
   read-only as a "Source dependencies" lens, keeping area-scoped task creation,
   with its grouping editor hidden. Ask the user before SM09 starts.

## 2. Findings that shape implementation

Verified against source and the pinned corpus unless marked as a proposal. The
[review](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md) gives file/line evidence.

| Finding | Consequence |
| --- | --- |
| A slow inspection RPC takes the client's fatal path, which terminates the runtime; runtime exit stops every session through the supervisor watchdog. Activity and workspace reads already use a non-fatal timeout pattern. | SM00 first. Extend the existing non-fatal pattern; do not raise deadlines. |
| Client and runtime both cap repository inspections at **two** concurrent jobs, shared by map, changes, diff and merge preflight. | Long architecture analysis must not occupy the inspection lane. It gets its own job lane (SM03). |
| Every existing language index publishes output shaped by wall-clock budgets; diagnostics enter the graph revision. | Reuse parsers/queries, not publication. Completed facts use deterministic byte/node budgets only. |
| The Git reader strips `GIT_*` variables but keeps the user's global config, so `--exclude-standard` applies their personal `core.excludesFile`. | Untracked-file admission is host-dependent today. The map inventory uses repository-local ignore rules only (SM03). |
| `docker compose` merges `compose.override.yml` by default. In the FastAPI pin that adds `mailpit`, `playwright`, published ports and `FASTAPI_ENV: development`, which activates the private router. | The default Compose context is the documented file pair, not `compose.yml` alone. Other Compose files stay separate unpaired contexts. |
| The FastAPI pin tracks a `.env` containing `changethis` credentials and `FASTAPI_ENV=development`. | Tracked env files are repository inputs, never substituted. Interpolation stays symbolic with declared defaults. Untracked env files are never read. |
| `DATABASE_URL` passes through `_use_psycopg_driver`, an arbitrary `mode="before"` validator, before `create_engine`. | Under the plan's own rule this ends value flow. Bind code to the *setting identity*; the system-level DB arrow comes from Compose alone (SM07). |
| The backend image copies the `frontend-build` stage output to the exact directory `app.frontend("/", directory=FRONTEND_DIR)` serves. The stage's `RUN bun run build` is opaque. | "Packages and serves the frontend build" is provable from Dockerfile + Python path arithmetic, with the build step labeled opaque. Vite's `outDir` is corroboration, not a required link. |
| Skaffold deploys `kubernetes-manifests` through Kustomize `resources`; `loadgenerator.yaml` is excluded there. | Online Boutique needs a literal Kustomize `resources` subset to establish the deployment context (SM11). |
| Atlas embeds `atlas-runtime` through a Run Script phase that calls `scripts/build-runtime.sh`. | Atlas's most important internal link cannot be proven without interpreting a repository script. Show it as an explicit unresolved binding (SM10). |
| The compact FastAPI projection fits 1056 × 428 at 1:1; expanded scenes shrink text to 6.88 points or less. | Readable projection precedes layout. Bounded previews, outline and focus scenes remain required. |
| Fifteen ELK runs over five small cases gave one geometry per case; Node and JavaScriptCore matched. JavaScriptCore is supplied by macOS, not pinned by Atlas. | Geometry determinism is claimed per Atlas build **and** JavaScriptCore version until a cross-version check proves more. |
| `elkjs` 0.12.0 is `EPL-2.0 OR GPL-3.0-or-later`, a 1.6 MB bundle. | Distribution needs the EPL notice and a source-availability statement, not just a license file. Helper startup cost must be measured. |
| Task scopes accept only `dir`/`logical`/`module-family` area IDs, 1–16 areas, 16 KiB, and are written into the effective prompt. | Architecture context needs its own field (SM08). Until then the legacy map keeps scoping tasks. |

Retained research limits: [follow-up analysis](../../helpatlas/repo-map-research-2026-10-12/research/followup-analysis.md),
[proof obligations](../../helpatlas/repo-map-research-2026-10-12/research/proof-obligations.json)
(25 anchors, five manually reviewed claims, seeds rather than extractor results),
[compact preview](../../helpatlas/repo-map-research-2026-10-12/design/compact-overview-followup.png)
(actual ELK coordinates, manually supplied facts). The preview's "Database
administration" subtitle came from the image name; the shipped map must take
such text from a pinned catalog with its basis shown, or omit it (§3.3).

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
    L --> C[Native canvas and accessible outline]
    S --> E[Evidence inspector and task context]
```

### 3.1 Fact model and arrow meanings

Add a new `architecture_map_v1` capability. Preserve `project.graph` schemas 1/2
and source-area identities for existing clients and history. Proposed homes:
`Runtime/src/architecture/` and `Core/Sources/AtlasCore/ArchitectureProtocol.swift`.
SM02 freezes wire names in a short protocol document; names here are proposals.

Records: `Entity`, `Relation`, `Evidence`, `Context`, `Coverage`,
`ViewOccurrence`, `Publication`. Entity kinds: application, library/module,
component, source group, interface/endpoint, datastore, channel, external
endpoint. Occurrences let one entity appear in several deployment contexts
without duplicating facts or forcing a single parent.

| Family | Claim | Default view |
| --- | --- | --- |
| Contains | Declared containment (target membership, registration tree, Compose project) | Nesting |
| Builds / packages | Declared artifact construction; never implies a successful build | Dependency lens, except "packages and serves" shown inside its application |
| Imports / references | Source or build dependency | Dependency lens only |
| Registers / serves | Resolved framework registration with path/prefix/condition | Inside the application |
| Routes | Resolved proxy/ingress rule binding an entrypoint to a declared service | Interaction, dashed |
| Configured endpoint | An explicit address in a named context resolving to a declared destination | Interaction, dashed |
| Calls | A resolved call site on a resolved client/interface; existence in code, not reachability | Interaction, solid |
| Reads / writes | A recognized operation plus a proven receiver-to-store binding | Interaction, solid |
| Publishes / receives | Explicit producer/consumer operations and channel binding | Producer → channel → consumer |
| Starts after | Deployment ordering only | Dependency lens only |

Direction runs from the initiator (the holder of the address or the call site)
to the receiver. Returned data stays in evidence details, never a reversed
arrow. Configured and routed arrows use a dashed line plus text; code-proven
arrows are solid. Color is never the only signal.

Every relation carries evidence, conditions and context; several facts may form
a proof chain. Unresolved destinations stay as unresolved interfaces or coverage
items. Separate projects never match by name or port. Aggregated arrows keep
member relation IDs and never merge opposite directions, protocols or mutually
exclusive conditions.

A **published host port or proxy entrypoint** is a declared fact and appears as
an ingress marker on its system. Atlas does not invent a "User" or "Browser"
actor.

Evidence binds to the captured content digest plus range. A stale location
offers refresh rather than opening a different line as proof. Redact credential
fields, URL userinfo and sensitive query values from labels, snippets, persisted
facts and logs. Raw source stays in bounded worker memory; persisted caches hold
validated facts, safe summaries and digests, never copies of source files.

### 3.2 Identity, determinism and publication

Four identities, all hashes:

1. **Input fingerprint:** admitted relative path bytes, file kind/content
   digests, repository-local ignore/configuration inputs and the analysis
   profile. Includes working-tree edits and admitted untracked files.
2. **Semantic revision:** canonical entities, relations, conditions, contexts and
   deterministic coverage. Excludes timing, absolute roots, project UUIDs and
   source-coordinate churn.
3. **Publication ID:** semantic revision plus evidence digests/ranges and adapter
   versions. Pages and task captures reference one immutable publication.
4. **View key:** a cache key for geometry: projected scene, label bins, projection
   policy, layout engine/profile version and the JavaScriptCore version.

Entity keys use versioned repository-relative qualified identities. A merged
Compose service is keyed by its context and service name, not by one file path.
The project UUID stays in the envelope. Renames may change a key; a key is never
reused for a different entity. Canonical sorting uses byte order.

**Inventory admission.** Tracked files from the index (with working-tree content)
plus untracked files not ignored by the repository's own `.gitignore` files and
`.git/info/exclude`. Disable `core.excludesFile` for this inventory so a user's
global excludes cannot change the map; record the rule in coverage. Never read
untracked or ignored env/credential files. No symlink escape; gitlinks are
recorded as submodule boundaries without descending.

**Budgets.** Deterministic byte, file, nesting-depth and syntax-node budgets
produce reproducible, explicit omissions. Wall-clock limits and worker failure
produce an *incomplete job* and keep the last completed publication. They never
publish a prefix as finished. Declaration parsing is admitted before deeper
source analysis so oversized source cannot starve manifests.

**Consistency.** The worker reads each admitted file once into memory and
digests it. All analysis uses those bytes. At the end the runtime re-checks the
index and file metadata; any change discards the result and schedules a new
generation, with a bounded retry count before showing "Repository is changing".
No on-disk copy of the repository is made.

**Caching.** Per-file extraction is a pure function of (content digest, path,
adapter ID/version, profile). Cache its output by that key in a bounded store
outside the session database. Cross-file resolution and binding always rerun in
full. Cold and warm runs therefore converge by construction; a test still
proves it. Move to incremental resolution only after a measured need.

**Safety.** Never execute repository scripts, build files, package hooks,
interpreters, language servers, plugins, template renderers or dependency
installs. Reuse the constrained Git reader (hooks, fsmonitor and lazy fetch
disabled). No network, no running-service inspection, no host environment or
secret expansion. Interpolation stays symbolic: `${DOMAIN:-localhost}` is shown
as that expression, never substituted from any `.env` file.

### 3.3 Adapters, contexts and coverage

Each built-in adapter declares ID/version, input formats, supported API/version
range, consumed and emitted fact kinds and its deterministic budget. Core
validation owns namespaces, limits, deduplication, ordering and provenance.

Responsibilities: declarations/build bindings, language bindings, framework
operations, and deployment/interfaces. Shared bounded value-flow handles literal
strings, assignments, qualified imports, receiver aliases and explicitly
supported helper summaries. No general whole-program analysis. Unsupported
reflection, metaprogramming, dynamic DI, arbitrary validators or generated routes
end that proof chain without suppressing independent facts.

**Contexts.** Deployment variants are named contexts. For Compose, the default
context is the documented default lookup: the first of `compose.yaml`,
`compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, merged with its
`*.override.*` file when present. Services behind `profiles` are outside the
default context. Other Compose files (for example `compose.deploy.yml`) appear as
separate unpaired files; Atlas does not guess their `-f` combination. Conditions
in code are displayed as text in v1; evaluating them per context is a later
enhancement. Selecting a context filters the view; it is not manual editing.
References: [Compose merge](https://docs.docker.com/reference/compose-file/merge/),
[profiles](https://docs.docker.com/reference/compose-file/profiles/),
[interpolation](https://docs.docker.com/compose/how-tos/environment-variables/variable-interpolation/).

**Well-known technology catalog.** Technology labels and kinds for third-party
images (for example `postgres` → PostgreSQL datastore) come from a small pinned,
versioned catalog keyed by exact image repository. The box shows its basis
("image postgres:18"). Unlisted images show the image reference only. No
purpose text is derived from names, folders or image tags outside the catalog.

**Coverage** is published per subproject: declarations found, interactions
supported, unresolved bindings, excluded inputs, freshness. No percentage based
on file counts. A library shows modules and dependencies; an infrastructure repo
shows declared resources and bindings; an unsupported language shows labeled
source structure and no invented service or flow semantics.

### 3.4 Scenes and native interaction

Two deterministic scene types over the same publication:

- **Overview:** declared systems, each with up to four immediate children from
  its declared containment tree (never flattened leaves) and an explicit
  remaining-child count. Rank previews by registration/entry role, evidenced
  boundary interaction, then stable key. Previews are labeled as previews.
- **Focus:** one entity's internal graph plus bounded boundary ports to external
  entities. Breadcrumbs, outline and Back keep context.

Semantic zoom changes detail inside the current scene without relayout. Entering
focus is an explicit navigation (disclosure, double-click, keyboard, or a
deliberate zoom-into action with hysteresis). Canonical geometry is stored per
scene; camera and selection are separate presentation state.

Fixed, versioned size bins and label bins feed layout; native system fonts render
inside them and truncate with full text in the outline and inspector. SF system
text for labels, system monospaced text for paths/symbols. Accessibility text
size is an explicit presentation profile.

The FastAPI overview must fit the 1100 × 650 reference canvas at approximately
1:1 with labels at least 12 points. Larger scenes open on a readable entry
viewport with an outline; full Fit is an orientation view, never the only way to
find things. No fabricated "domains" or forced frontend/API/database tiers.

Preserve the October UI repairs: margins, click targets, blank-canvas
deselection, Escape dismissal, focus/All Projects framing, Return-to-send. Graph
shortcuts apply only while the graph has focus and never intercept terminal
input or IME composition. Native disclosure, tooltips, focus rings and an
accessible outline mirroring the graph. Session cards stay overlays outside
canonical geometry. Node dragging is disabled in this map; dragging pans.

User-facing states, adjusted to the actual condition:

| State | Copy and action |
| --- | --- |
| Declarations ready, deeper analysis running | "Structure ready. Mapping supported connections…" View stays usable. |
| Unsupported semantics | "Source structure ready. Connections for this stack aren't mapped yet." Offer source navigation. |
| Unresolved destination | "This connection's destination couldn't be resolved from source." Show the declaration and limit. |
| Interrupted update | "Map update didn't finish. Showing the previous map." Offer Retry. |
| Repository changing during analysis | "Files changed while mapping. Showing the previous map." Retry automatically within bounds. |
| Stale proof | "This file changed after the map was built." Offer Refresh map. |

Errors use alerts only for actual failures. Adapter codes and parser details go
in expandable diagnostics.

### 3.5 Process and protocol boundaries

- **Provider ownership is untouched.** Runtime death already stops every session,
  so new parsers never run inside the runtime.
- **Analysis worker:** a one-shot `atlas-runtime` worker mode per generation,
  spawned and owned by the runtime, reading only admitted repository paths and
  writing a bounded facts frame. The runtime kills it on timeout, cancellation,
  supersession or shutdown. At most one worker runs at a time initially; each
  project keeps at most one pending newest generation. No database, session or
  provider authority. A one-shot worker needs no restart protocol and returns
  memory on exit. Panics, aborts, stack overflow and out-of-memory stay contained.
- **Lanes:** analysis never occupies the two-slot inspection lane. Reads of a
  completed publication (`project.architecture.read/children`) are bounded,
  in-memory and answered without filesystem work. Evidence reads that re-check a
  source file use the inspection lane under SM00 semantics.
- **Protocol:** provisionally `project.architecture.refresh/read/children/evidence`.
  Refresh acknowledges quickly and is idempotent per generation; reads return the
  latest completed publication plus job status. Pages bind to a publication ID.
  No long-running RPC; status comes with reads, not a polling loop.
- **Layout helper:** a separate signed Swift helper hosting the pinned ELK bundle
  in JavaScriptCore, launched with `Process`, explicit PID ownership and bounded
  JSON I/O. Long-lived with lazy start, killed and restarted on timeout. Any JIT
  entitlement it needs stays on the helper; the main app's hardened runtime is not
  relaxed. XPC remains an alternative only if it meets the same hard-kill
  requirement. No Node or browser runtime ships.
- **Validation:** whitelist geometry fields (dropping engine-only data such as
  `$H`), quantize, then validate IDs, finite coordinates, sizes, hierarchy,
  endpoints, counts and output size, with label/boundary margins.

### 3.6 Task context and migration

Legacy `TaskScope` records stay byte-for-byte in drafts and session history.
While the systems map is a preview, area-scoped task creation continues from the
legacy map unchanged. SM08 adds a separately negotiated
`architecture_task_context_v1`: project ID, publication ID and at most 16 entity
selections, each with kind, name and repository-relative source paths, inside the
existing 16 KiB metadata bound. The server validates the capture against that
publication, persists it with the draft once, and appends a labeled context block
to the effective prompt. Launch uses the captured context and existing draft
identity checks, never a reinterpreted map. Historical contexts remain
historical if entities disappear; nothing is silently mapped to source areas,
widened to the project or rewritten.

Old manual area configurations and saved positions are preserved but never
influence the canonical map. Presentation state and caches for the new map are
separate. Capabilities are negotiated both ways before any request field is
added.

## 4. Ordered tickets

All tickets are **pending**. Implementation, scoped UI and independent review
target **GPT-6.1 Sol / High** (§1). Work on one observable result at a time.
**Review granularity:** one fresh independent review per ticket-level result
integrated to `main`. Substeps that touch process lifecycle, persistence or Git
(SM00, SM01, SM03, SM08, SM09) are integrated and reviewed separately; other
substeps may share their ticket's review.

### Stage 0 — prerequisite

#### SM00 — Contain inspection timeouts

**Result:** a slow map, changes, diff or merge-preflight read cannot stop
unrelated sessions. **Depends on:** nothing. Also release blocker 1 in
[the release review](PUBLIC_RELEASE_REVIEW_OCT12.md).

**Status: implemented concurrently by the release-readiness session** as
[R2 inspection timeout containment](R2_INSPECTION_TIMEOUT_HANDOFF.md), fast-forwarded
into `main` at `2d6b37a` during this review. Its scope matches this contract: the
same seven methods, reservations held until the wire reply, duplicate and
third-request refusal, fatal behavior kept for real runtime exit. Its handoff
recorded the fresh independent review as pending at freeze; this plan review did
not verify that review. Once it passes, SM00 is complete. Do not reimplement it.

Start in `RuntimeClient.swift`, `InspectionQueue.swift`, `server.rs` and existing
timeout/inspection tests. Extend the existing activity/workspace non-fatal
pattern to the observational methods `project.map`, `project.graph*`,
`session.changes`, `session.diff` and `session.integration.preflight`. A timed-out
request keeps its wire reservation and queue slot until its reply or
disconnection, and counts toward the pending cap. Mutations keep uncertain-outcome
rules. No deadline increases or blanket retries. The `session.start` launch
timeout is release blocker 2 and is not in scope here.

**Pass:** delayed and late replies, repeated refresh, a saturated queue,
navigation cancellation and malformed inspection payloads behave as specified.
Two concurrent disposable sessions keep terminal input, resize and explicit stop
working throughout. An inspection timeout never calls the runtime-wide failure
path. Real runtime EOF or corrupt transport still fails as a dead connection.
Include shutdown/restart cases.

### Stage 1 — first useful map, as an opt-in preview

#### SM01 — Qualify the layout helper

**Result:** a signed, hardened helper lays out hand-authored overview and focus
scenes deterministically, can be killed and restarted, and a written decision
selects ELK or the fallback. **Depends on:** nothing in the analysis path; may
start after SM00.

Define the scene-layout input v1 (nodes with size bins, hierarchy, ports, edges
with label bins) independently of the fact schema. Fixtures: the research FastAPI
compact overview, one focus scene, the synthetic 30-system summary, and hostile
inputs (deep nesting, oversized counts, dangling endpoints, non-finite numbers).
Integrate pinned ELK with JavaScriptCore in the helper; add build, embedding and
signing configuration. Determine whether JavaScriptCore needs a JIT entitlement
under the hardened runtime and keep any such entitlement on the helper only.
Record the JavaScriptCore/macOS build in the view key. Measure helper start time
(the bundle is 1.6 MB), peak memory and per-scene latency. Add the EPL-2.0 notice
and a source-availability statement. Do not copy the research timer shim.

**Pass:** validated finite geometry; nested ports and labels; self, cyclic and
shared edges; no node/label overlap on the fixtures; repeat and cross-process
geometry equality; kill/restart without affecting a concurrent disposable
session; packaged signature/notice checks; compact FastAPI scene meets the
readability target. After two bounded attempts without a new diagnosis, record
the blocker and compare Graphviz and a compound extension of the current native
layout on the same fixtures.

#### SM02 — Freeze the contract and the slice oracle

**Result:** Swift and Rust agree on facts, evidence, contexts, revisions and the
refresh/read protocol, and source-reviewed expectations exist for the first slice.
**Depends on:** none (may precede or follow SM01).

Add the versioned model, codecs, validation and a short protocol document.
Write the oracle for the cases this stage must handle, not every corpus repo:

- **FastAPI default Compose context:** proxy, db, adminer, backend, mailpit,
  playwright as declared services; proxy → backend and proxy → adminer routes;
  backend → db configured `DATABASE_URL`; backend → mailpit configured
  `SMTP_HOST` (override); playwright → backend configured `PLAYWRIGHT_BASE_URL`;
  frontend packaged into and served by backend; private router conditional on
  `FASTAPI_ENV == "development"`. **Forbidden:** a separately deployed frontend
  service; adminer → db; any edge from `depends_on`; any substituted `.env` value;
  any engine → db arrow that assumes the validator preserves the host.
- **`compose.yml`-only and `compose.deploy.yml`:** listed separately, unmerged.
- **ripgrep:** custom `rg` binary path and local crate path dependencies;
  optional/target predicates kept; no web tiers.
- **Atlas:** app/library/binary targets; app → `atlas-runtime` embedding shown as
  unresolved because it is scripted.
- **Synthetic negatives:** a `database` folder with no datastore, an unused
  dependency, unrelated `get` functions, ambiguous hosts, mutually exclusive
  profiles, cycles, symlinks/gitlinks, raw/Unicode paths, an infrastructure-only
  repo and an unsupported-language repo.

Permanent fixtures live in Atlas's normal test locations as minimal reductions
with license attribution, or synthetic equivalents. Corpus checkouts stay in
helpatlas. Online Boutique and other stacks get their oracle in their own ticket.

**Pass:** round-trip and rejection tests cover IDs, byte-safe paths, bounds,
cyclic containment, dangling proof references, incompatible conditions and mixed
protocol versions. Expected answers come from source review, not extractor
output. Equivalent roots produce equal canonical identities.

#### SM03 — Inventory, analysis lane and publication

**Result:** each project gets a deterministic inventory-only architecture
publication through refresh/read, produced by the owned worker without using the
inspection lane. **Depends on:** SM00, SM02.

Implement inventory admission (§3.2) reusing the constrained Git reader with
global excludes disabled; the one-shot worker mode; deterministic budgets; the
end-of-run consistency check; the pure per-file extraction cache; job
coalescing; atomic publication retaining the last complete one; and the
protocol. Reuse framing and child-process ownership patterns from the existing
supervisor where their contracts fit. Keep caches separate from session records.

**Pass:** shuffled traversal, changed mtimes, relocated checkout, cold/warm cache
and different global excludes give identical publications. Edits, renames,
deletes and repository ignore changes invalidate correctly. Symlinks, gitlinks,
raw/Unicode paths, binaries, malformed config, oversized files and edits during
capture are covered. Sentinel hooks/build scripts never execute. Worker
kill/crash/hang/out-of-memory, superseded generations, malformed worker output
and refresh storms keep the last publication and leave concurrent session
controls, changes/diff inspections and any project/session/workspace unchanged.

#### SM04 — Package, target and workspace declarations

**Result:** web, Python, Rust and Swift/Xcode projects show declared packages,
targets and binaries instead of folder boxes. **Depends on:** SM03.

Substeps: (a) `package.json` workspaces and Python project metadata, including uv
workspaces; (b) Cargo workspace members, `[[bin]]`, path dependencies and
optional/target predicates; (c) a literal `Package.swift` subset and Xcode
`project.pbxproj` targets, products and build phases, with script phases recorded
as opaque declared outputs. Ambiguous globs, dynamic settings and conditions stay
explicit. Reuse existing parsers without their timing-dependent publication.

**Pass:** FastAPI frontend/backend packages; ripgrep `rg` binary and local
crates; Atlas app, AtlasCore, Terminal and `atlas-runtime` with embedding
unresolved; a directory named `api` or `database` creates nothing.

#### SM05 — Native preview of the systems map

**Result:** with a "Systems map (preview)" option enabled, every project shows the
deterministic overview and focus scenes for whatever its publication contains,
with outline, inspector evidence and honest states. The legacy map stays the
default and unchanged. **Depends on:** SM01, SM03, SM04.

Implement the projection as testable model code: occurrence/parent selection,
four-child previews from the containment tree, remaining counts, context filter,
typed aggregation, ingress markers and boundary ports. Integrate through
AtlasCore workspace state, `WorkspaceModel`, `WorkspaceCanvasModel`, graph views
and the inspection coordinator. Separate all-project packing from each project's
canonical coordinates. Read-only: no structural editing or node dragging.

**Pass:** every drawn item traces to canonical facts; aggregation loses no
direction, type or context; hidden content is discoverable; source order,
project UUIDs, sessions and navigation history do not change scene payloads.
Model/navigation tests and a build pass. User-owned acceptance covers readable
text, click targets, trackpad behavior, framing, blank-space deselection,
Escape, input ownership and keyboard/VoiceOver outline access; record it as
pending until performed. Disabling the preview restores the legacy map exactly.

#### SM06 — Deployment declarations and configured flows

**Result:** the FastAPI preview shows its declared services, routes and
configured connections from the oracle. **Depends on:** SM04, SM05.

Substeps, each with negative fixtures:

- **(a) Compose:** default-context discovery and override merge for the
  documented subset of merge rules, anchors/aliases with expansion limits,
  profiles, symbolic interpolation, networks, published ports as ingress, and
  configured endpoints. An endpoint resolves only when a URL-valued or
  host-valued setting names a service in the same context and shared network.
  `depends_on` is ordering only. Use a pinned parser dependency with notices and
  depth/size/alias limits.
- **(b) Dockerfile:** stages, `COPY`/`COPY --from`, `WORKDIR`, build context and
  `.dockerignore`. Derive "image packages stage output at path P" and map image
  paths back to source paths. `RUN` steps are opaque.
- **(c) Traefik Docker labels:** provider enablement from the proxy's command
  and socket mount, `exposedbydefault`, `traefik.enable`, router rule and
  entrypoint, and the documented single-service assignment default.
  Multiple-service ambiguity stays unresolved. [Traefik service assignment](https://doc.traefik.io/traefik/reference/routing-configuration/other-providers/docker/).
- **(d) Technology catalog:** the pinned image catalog from §3.3.

**Pass:** the SM02 FastAPI oracle facts are present, the forbidden facts are
absent, and malformed, ambiguous or templated inputs withhold only the affected
claim. Redaction holds for `.env`-sourced and inline credentials.

#### SM07 — FastAPI code-level slice

**Result:** opening the backend shows its registration tree, served frontend and
settings-bound database engine with source proof. **Depends on:** SM06.

Bounded Python module/object binding (qualified imports, aliases, reassignment,
shadowing) and versioned FastAPI rules: `include_router` with literal prefixes,
`APIRouter(prefix=...)`, conditional registration displayed as text, and
`app.frontend(path, directory=...)` bound to the SM06 packaged path through
literal `Path` arithmetic. Pydantic-settings rule: a `BaseSettings` field binds to
the same-named environment variable under the documented case rules. Link
`create_engine(str(settings.DATABASE_URL))` and `SessionDep` to the setting
identity. The validator is shown as an unanalyzed transformation. No read/write
claims.

**Pass:** all oracle facts and zero forbidden facts. Alias, shadowing,
reassignment, unused imports, dynamic factories, a non-literal prefix and a
changed validator break exactly the dependent claims. Every arrow opens the
right captured source. Coverage explains omissions in plain language.

**Checkpoint A — preview:** SM00–SM07, plus the SM12 checks that apply to them,
plus user acceptance of the preview on FastAPI, ripgrep and Atlas. The map stays
opt-in.

### Stage 2 — make it the default

#### SM08 — Architecture task context

**Result:** a new task can capture selected map entities as explicit context
while old tasks keep theirs. **Depends on:** SM05.

Implement §3.6 through AtlasCore, `task_scope.rs` or an adjacent module,
draft/session metadata, server launch validation, `NewTaskView`, `AtlasStore` and
the inspector.

**Pass:** preserved-data migration; draft retry/idempotency; restart;
stale/deleted entity; foreign publication; oversized input; old/new
client-runtime combinations. The same saved draft always launches with the same
captured context. Ordinary task creation still works when analysis is
unsupported.

#### SM09 — Default switch, refresh and upgrade

**Result:** the systems map becomes the default view, refreshes on change, and a
preserved-copy upgrade loses nothing. **Depends on:** SM07, SM08 and the user's
answer to open decision 2.

Watcher events are hints, with periodic reconciliation and debounce, reusing the
existing graph-index watcher pattern. Move the legacy map to the agreed lens.
Preserve old area configurations and positions without applying them to the new
map.

**Pass:** cold, warm, restart and relocated runs, and two edit histories reaching
the same content, give identical publications and geometry. A comment-only edit
refreshes proof without moving the diagram. Projects, scopes, sessions, baselines
and workspace ownership survive a preserved-copy upgrade and a cache wipe.
Release checklist items about node dragging and gap compaction are updated for
the new default.

**Checkpoint B — default map:** SM08–SM09 plus their SM12 checks and user
acceptance.

### Stage 3 — breadth

#### SM10 — Native app and CLI/library maps

**Result:** Atlas and ripgrep show useful, honest maps beyond web apps.
**Depends on:** SM04, SM05.

Add a Swift rule for `Process` launches whose executable comes from
`Bundle.url(forAuxiliaryExecutable:)` with a literal name, producing "launches
auxiliary executable atlas-runtime". Bind it to the Cargo binary only through a
declared, non-script link; Atlas's current script-based embedding stays
unresolved and says why. Add pipe/storage construction rules only where source
proves them. No special cases for Atlas directory names.

**Pass:** Atlas targets, the launch relation and the explicit unresolved binding;
ripgrep CLI/crate structure without web tiers; source-proof and determinism
checks; the user can explain each map from it.

#### SM11 — Distributed services without guessing

**Result:** Online Boutique explains at least one complete cross-service
interaction. **Depends on:** SM05, SM06.

Write its oracle first. Substeps: (a) Skaffold artifacts (image → context) and
the manifests source, including a literal Kustomize `resources` subset with no
patches, overlays or components; concrete Deployment, Service and selector
resolution; (b) Go package-scoped, field-based flow: enumerate every write to a
struct field; accept only literal env names, `os.Getenv`, and helper summaries
for small local functions such as `mustMapEnv` and `mustConnGRPC`; then a
qualified generated client call such as
`NewProductCatalogServiceClient(conn).ListProducts`, with checked-in generated
code as interface evidence.

**Pass:** frontend → productcatalogservice `ListProducts` has a reviewable chain
from env value through Service selector and Skaffold context to the server
registration. An unused proto, a colliding name, an unmatched namespace, a dynamic
helper, an extra unresolved field write or a missing binding cannot create the
edge. The loadgenerator stays outside the Kustomize context. Large service maps
stay navigable.

### Stage 4 — qualify and release

#### SM12 — Scale, accessibility and capability claims

**Result:** measured limits and a truthful support matrix for the accepted
checkpoint. **Depends on:** the tickets in that checkpoint.

Run the corpus and synthetic negatives, plus a larger monorepo and a
generated-heavy case when disk allows. Measure inventory and analysis time,
worker peak memory, cache size, added control latency during analysis, helper
latency and pan/zoom on the documented Apple Silicon host. Review copy against
real partial, unresolved and failed states.

**Pass:** all critical oracle facts and zero forbidden ones; convergence
matrix; no obstructing geometry in accepted scenes; actual keyboard, VoiceOver
and minimum-window results. The 30-second comprehension check is the user's
recorded acceptance on the representative cases, not a usability study; record
misses and fix their cause.

#### SM13 — Release the accepted map checkpoint

**Result:** one source-matching candidate with accurate support, privacy and
install documentation. **Depends on:** SM12 and the existing release gates.

Run the frozen-candidate backend/CLI/migration regression, the accepted UI and
provider journeys, independent source/artifact review, dependency notices
including ELK and the Compose/YAML parser, signing/notarization and
preserved-data installation. Release blockers in
[the release review](PUBLIC_RELEASE_REVIEW_OCT12.md) remain separate. No push,
publication or production launch without explicit instruction.

**Pass:** the candidate's exact identity matches the passing evidence;
human/credential gates not performed stay pending and block a release-ready
claim.

## 5. Checkpoints and expansion

| Checkpoint | Tickets | Meaning |
| --- | --- | --- |
| A — preview | SM00–SM07 | Opt-in map. FastAPI shows deployment-level flows and its backend internals; every repo gets declarations or honest structure. |
| B — default | + SM08–SM09 | The systems map is the default view; tasks can be scoped from it; upgrade is safe. |
| C — representative | + SM10–SM11 | Native app, CLI/library, full-stack and distributed shapes each demonstrated. |
| Release | + SM12–SM13 | Only if the user chooses to ship a map checkpoint with a release. |

What Checkpoint A's arrows mean, honestly: proxy routes, configured endpoints and
packaging/serving between systems, plus registration inside the backend.
Code-level reads/writes and client calls arrive with later adapters (SM11 and the
expansion queue).

**Expansion queue, one adapter at a time.** Each declares its subset/version,
adds positive and negative fixtures, passes determinism/provenance tests and
updates coverage.

| Family | Start with | Add only with a complete proof chain |
| --- | --- | --- |
| TypeScript/JavaScript | existing syntax support, workspaces | Express/Fastify/Next routes, generated OpenAPI clients with literal paths and same-origin base URLs, stores, workers |
| JVM | Maven, literal Gradle | Spring endpoints, DI, repositories with profile conditions (Petclinic) |
| .NET | csproj/solution references | ASP.NET endpoints, supported DI and storage (eShopOnWeb) |
| PHP/Ruby | Composer, literal routes | Laravel/Rails bindings without evaluating config |
| Python/Go/Rust beyond the slice | existing bindings | framework handlers, client operations, async/message APIs |
| C/C++ and other native | literal CMake/Bazel, supplied compile metadata | interface/process/storage bindings, no build execution |
| Data, messaging, infrastructure | SQL, OpenAPI/AsyncAPI/protobuf, concrete resources | query, producer/consumer and resource bindings; a schema is never a caller |

A FastAPI candidate for the TypeScript row: the SPA's generated client uses
literal `/api/v1/...` paths with `baseURL` from `VITE_API_URL ?? ""`, and the
Dockerfile sets `ARG VITE_API_URL=` empty, so calls are same-origin to the serving
backend. That is a plausible proof chain, not a v1 commitment.

Third-party plugins and AI stay deferred. Keep the adapter boundary suitable for
a later pinned, isolated plugin host. Any future AI summary works over proven
facts and never changes the canonical graph or requires network access.

## 6. Verification discipline

For each change: define the result and checks, implement, run affected
unit/integration suites and an applicable build, get the fresh Sol review at the
granularity in §4, repair, integrate locally and update the worktable. Reviewers
inspect source and do not rerun unchanged full suites by default. Documentation
changes need link/diff checks only.

Required across an accepted checkpoint:

- **Truth:** critical facts present, forbidden facts absent, inventory coverage
  reported separately from semantic recall.
- **Determinism:** cold/warm/restart/relocated, shuffled completion, mtime-only
  changes, different global Git excludes, converging edit histories, version
  bumps changing the right identity, and stable geometry regardless of sessions.
  Geometry equality is asserted per JavaScriptCore version; run a cross-version
  check when a macOS update is available.
- **Safety:** no repository code execution, no `.env` substitution, bounded
  malformed input, no source mutation, worker and helper failure isolation, no
  task/session loss, mixed protocol versions and stale-proof rejection.
- **Usability:** readable first view, visible hidden children, source drill-down,
  accurate arrow meaning, Back/All Projects, input ownership, small windows,
  accessible outline.
- **Performance targets to measure, not promises:** structure about 1 s and the
  supported view about 5 s for roughly 2,500 files/25 MiB; under 50 ms p95 added
  terminal/control latency during analysis; 60 fps for an accepted visible scene;
  a starting 256 MiB worker memory target. Larger repositories need an explicit
  profile; do not silently remove existing limits.

**Storage:** about 432 MiB was free during this review. Recheck before builds,
helper integration or corpus work. If space is insufficient, record the blocked
check. Never delete unrelated projects, user files or retained release evidence.

## 7. Starting the implementation session

Use this prompt when the user resumes implementation:

> Execute `docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md` (revised by the Claude review).
> I select GPT-6.1 Sol / High for all SM tasks and their reviews, extending my
> existing override to this plan. Read AGENTS.md and WORKTABLE.md. Confirm that
> SM00's fresh review (R2 inspection timeout containment, `2d6b37a`) has passed,
> then start SM01: qualify the layout helper. Work one
> observable result at a time, run the affected checks, obtain the required fresh
> independent review and integrate locally before advancing. Keep application
> changes in Documents/atlas and test repos/helpers in Documents/helpatlas.
> Preserve the local, automatic, evidence-only and deterministic map contracts.
> Ask me the two open decisions in §1 when their tickets arrive. Record real UI
> acceptance and storage/credential blockers honestly. Do not push, publish,
> launch production or expand the release scope implicitly.

A later session inspects current source and status before relying on the
baselines above.

## 8. Mapping from the pre-review ticket IDs

| Pre-review | Revised | Change |
| --- | --- | --- |
| SM00 | SM00 | Scope made exact; `session.start` excluded. Implemented at `2d6b37a` by the release-readiness session; review status per its handoff. |
| SM08 | SM01 | Moved first after SM00; scene schema decoupled; JIT entitlement, JavaScriptCore version and EPL notice added. |
| SM01 | SM02 | Oracle narrowed to the slice; FastAPI expectations corrected for the default Compose context. |
| SM02 + SM03 | SM03 | Merged; one-shot worker; separate lane; repository-local ignores; pure per-file cache. |
| SM04 + SwiftPM/Xcode part of SM12 | SM04 | Swift/Xcode declarations moved earlier because Atlas is a primary target. |
| SM07 + display part of SM09 | SM05 | First visible result, as an opt-in preview. |
| SM05 | SM06 | Override merge, `.env` policy, network resolution, technology catalog. |
| SM06 | SM07 | Binds to setting identity; validator not assumed; no read/write claims. |
| SM10 | SM08 | Now a prerequisite for the default switch rather than for any display. |
| SM11 + rest of SM09 | SM09 | Default switch, watcher refresh and upgrade; incremental resolution deferred. |
| SM12 | SM10 | Explicit unresolved embedding for Atlas. |
| SM13 | SM11 | Kustomize subset; field-based Go flow made concrete. |
| SM14 | SM12 | Comprehension check reframed as user acceptance. |
| SM15 | SM13 | Unchanged in intent; release coupling is the user's decision. |
