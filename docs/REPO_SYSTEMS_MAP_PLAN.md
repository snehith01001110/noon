# Deterministic repository systems maps

> Two October 12 reviews are complete ([first](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md),
> [second](REPO_SYSTEMS_MAP_REVIEW_2.md)). Use
> [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) for the authoritative
> SM00–SM18 tickets, contracts, checks and Opus prompt. Where this research
> document differs (for example the M0–M7 phases, the "base declarations" default
> context, `.env` handling, the compound-overview assumption, the Sol model tags or
> the incremental-invalidation design), the execution plan wins. This document
> retains the original research, corpus and technology rationale. Nothing is
> implemented yet.

Research and implementation plan · October 12, 2026 · **Planning complete; application implementation has not started.**

Build an automatically generated, nested architecture diagram that explains the repository's major systems, their components and their evidenced interactions. Keep the native Mac canvas. Add a shared architecture model and modular local analyzers above the existing source index; use a compound layout engine to turn that model into a readable whiteboard diagram.

**Recommended architecture: local static analysis + first-party adapter modules + deterministic diagram projection.** Start with built-in modules behind a stable contract. Keep an extension boundary for future plugins; a plugin marketplace and AI are not prerequisites.

## 1. Decisions from the user interview

- The first job is understanding **major systems and how data flows between them**.
- Support as many repository types as possible, including mixed stacks. Research modular architecture and plugins rather than assuming a single stack.
- Analyze locally. AI may be considered later for specific shortcomings; do not use it where local analysis suffices.
- Show only directly supported structure and relationships. No speculative architecture or guessed connections.
- Generate the entire map automatically. No manual naming, grouping, connection editing or saved node placement is part of this new map.
- Unchanged repository inputs must yield the same completed map. Systems and their main components should appear together, with nested boundaries and zoom revealing details. Hidden contents must be discoverable.
- Use Atlas plus public test repositories. Product source/plans stay in `Documents/atlas`; test repositories, helper code, research notes and mockups stay in `Documents/helpatlas`.

This request supersedes the previous *planning* deferral for deeper maps. It does not silently authorize implementing every phase below before release or waive the existing runtime/session-safety blockers. The standing campaign model override is user-declared Sol / High; this planning session's model/effort is not independently verified. No app implementation or tagged implementation review was performed.

## 2. What the research established

### The current graph is solving a different problem

`Runtime/src/graph_config.rs` primarily discovers source-folder/package boundaries and assigns each file a primary area. The language adapters produce bounded source references. `Core/Sources/AtlasCore/GraphLayout.swift` places fixed-size area nodes in dependency ranks and preserves saved positions. `WorkspaceCanvasModel` wraps them in project boundaries. This is useful dependency navigation, but it is not yet an application/component/interface model with nested architecture boundaries.

Reuse the inventory, path identities, Tree-sitter parsers, retained generations, evidence paging, coverage, scheduler, selection and native rendering. Do not replace the runtime or terminal foundation. A new layout alone cannot supply missing architecture facts.

### Measured baseline on real inputs

The existing private runtime from UI revision `b4e3b0e` scanned seven isolated inputs, twice each, with forced refresh. All 14 requests succeeded and every working tree remained unchanged. No repository build/setup script or provider ran.

| Pinned input | Tracked files | Current areas | Visible area-to-area edges | What architecture analysis needs to add |
| --- | ---: | ---: | ---: | --- |
| Atlas source snapshot of `77b9c18` | 382 | 30 | 1, Swift type reference | App/target/library boundaries, embedded Rust process, IPC, storage and PTY components |
| FastAPI full-stack template `7257e606cb94` | 252 | 35 | 25, imports/resources | Compose services, router registrations, served frontend assets and configured database connection |
| Online Boutique `38e7348eb289` | 364 | 27 | 0 | Kubernetes service bindings, RPC interfaces, actual client bindings and configured stores |
| eShopOnWeb `4da8212117e8` | 459 | 43 | 3, CSS references | .NET project dependencies, endpoints and supported DI/storage registrations |
| Spring Petclinic `500158f73241` | 132 | 15 | 1, HTML resource | Application/module boundaries, controller routes, repository bindings and separate database profiles |
| ripgrep `3fce3b5bb023` | 237 | 22 | 0 | Custom binary root, workspace crates and explicit path dependencies |
| Laravel template `f4000aeb018f` | 66 | 11 | 0 | Composer namespaces, application bootstrap, literal routes and views |

These are aggregated **between-area** counts, not all source references. Zero does not establish that a repository has no dependencies. Observed request times were approximately 0.20–2.98 seconds on these small cases; they are not a large-repository performance result.

There is also a determinism defect to address: four additional unchanged ripgrep scans produced four revisions but identical visible nodes/edges. Rust time-budget cutoffs varied diagnostic counts; diagnostics enter the revision hash (`rust_index.rs:315–345`, `graph.rs:693–697`). This demonstrates revision/coverage instability, not a reproduced layout change.

Full origins, commits, runtime hash and results are in [the corpus manifest](../../helpatlas/repo-map-research-2026-10-12/research/corpus-manifest.json) and [baseline results](../../helpatlas/repo-map-research-2026-10-12/results/baseline.json). [Source observations](../../helpatlas/repo-map-research-2026-10-12/research/corpus-observations.md) record positive and forbidden interpretations.

### Design and technology findings

- **Use C4-inspired boundaries and vocabulary.** C4 distinguishes applications/data stores from their internal components and recommends directional, descriptive, technology-labeled relationships. Atlas should combine those levels in one nested view rather than require separate diagrams. This is an Atlas design choice, not a claim of strict C4 conformance. [Containers](https://c4model.com/diagrams/container), [components](https://c4model.com/diagrams/component), [notation](https://c4model.com/diagrams/notation).
- **Tree-sitter remains a good parsing foundation.** It provides concrete syntax trees, locations, incremental parsing and language-specific queries. It does not by itself resolve symbols, configuration, dependency injection or cross-service identities. Add resolvers and framework contracts around the parsers Atlas already ships. [Parsing](https://tree-sitter.github.io/tree-sitter/using-parsers/2-basic-parsing.html), [incrementality](https://tree-sitter.github.io/tree-sitter/using-parsers/3-advanced-parsing.html), [queries](https://tree-sitter.github.io/tree-sitter/using-parsers/queries/1-syntax.html).
- **Manifest/configuration adapters offer the broadest first improvement.** Explicit target, package and deployment declarations are useful across languages, even where symbol analysis is unavailable. Their relationship types matter: Compose `depends_on` establishes startup ordering, while Kubernetes selectors bind Services to workloads; neither independently establishes actual traffic. [Compose ordering](https://docs.docker.com/compose/how-tos/startup-order/), [Kubernetes Services](https://kubernetes.io/docs/concepts/services-networking/service/).
- **API schemas are contracts, not call traces.** OpenAPI/protobuf can establish interfaces and message shapes. AsyncAPI can establish declared send/receive operations. A declaration alone does not identify an actual caller or guarantee a message route. [OpenAPI](https://spec.openapis.org/oas/v3.0.4.html), [AsyncAPI](https://www.asyncapi.com/docs/reference/specification/v3.0.0), [C4 dynamic diagrams](https://c4model.com/diagrams/dynamic).
- **Prefer ELK Layered for compound geometry, subject to the native integration gate.** It supports nested graphs, cross-hierarchy edges, ports and orthogonal routing. A local ELK 0.12.0 probe produced identical geometry in 12 normalized/shuffled-input runs. JavaScriptCore CLI produced exactly the same geometry after small host shims. This makes a native renderer plus a local layout worker plausible; it does not prove app packaging or cancellation. [ELK Layered](https://eclipse.dev/elk/reference/algorithms/org-eclipse-elk-layered.html), [elkjs](https://github.com/kieler/elkjs), [JavaScriptCore](https://developer.apple.com/documentation/javascriptcore/jscontext).
- **Keep compiler-grade evidence optional.** SCIP is a language-neutral symbol/reference interchange, useful for importing compatible precomputed indexes. Compilers and analyzers can require dependencies or execute build logic; even some CodeQL no-build modes run dependency tools/build scripts. Do not invoke them automatically on import. [SCIP](https://github.com/scip-code/scip), [CodeQL build behavior](https://docs.github.com/en/code-security/reference/code-scanning/codeql/build-options-for-compiled-languages), [Clang compilation databases](https://clang.llvm.org/docs/JSONCompilationDatabase.html).

## 3. What a box and an arrow will mean

Use explicit kinds: **Application, Library, Module, Source group, Datastore, Endpoint, Topic/Queue, External endpoint**. A repository boundary is organizational; it is not necessarily a deployed system. A package is not automatically a service. A directory remains a Source group unless stronger declarations establish its role.

Each box shows its source-derived name, kind/technology, a short factual summary and a child count where relevant. Examples: “HTTP API · 8 declared routes”, “Cargo library · 3 local dependencies”, “Source package · relationships unavailable”. Business-purpose summaries must come from an explicit supported declaration or remain absent; names such as `billing` do not prove responsibility.

Maintain typed relationships rather than a universal `uses` arrow:

| Relationship | Minimum acceptable evidence | Presentation |
| --- | --- | --- |
| Contains / builds / packages | Explicit target membership, workspace declaration or supported build mapping | Nested boundary where appropriate; build links in their own layer |
| Imports / references | Existing resolved source-reference proof | Secondary code-dependency layer, never relabeled data flow |
| Registers endpoint / serves asset | Bound framework API and resolved literal route/mount target | Labeled internal connector; condition/prefix retained |
| Calls interface | Resolved client call and interface/endpoint binding | Directed call connector with protocol/method when established |
| Configured connection | Resolved configuration binding to a declared destination | Label explicitly says configured; no assertion of observed traffic |
| Reads / writes | Supported query/client operation plus resolved store identity | Label specifies the operation; unresolved store remains unresolved |
| Publishes / receives | Supported API or schema operation plus scoped channel identity | Producer → channel → consumer, only for independently proven sides |
| Starts after / depends on at build time | Corresponding declaration | Optional configuration/dependency layer, outside the default communication layer |

Every relation has source locations, extractor version, a proof chain, configuration context and conditions. No heuristic confidence slider is needed: it is either supported at its stated meaning or withheld. “Declared”, “static call” and “configured” describe what is known, not a probability.

**Direction must be consistent.** The default map follows requests/operations from initiator to destination; “queries PostgreSQL” points from caller to store. An explicit payload-flow detail may show returned data in the reverse direction. Do not mix call arrows and returned-data arrows without labels. Event delivery has its own producer/channel/consumer direction. Do not animate static relationships as live traffic.

A selected connection should answer: what connects, which direction, through what interface, why Atlas believes it, which configuration it belongs to, and where the proof is. Following a connected static path must not claim a feasible end-to-end execution sequence: incompatible conditions, unknown dispatch and unresolved bindings break the path. No automatic numbered runtime sequence without adequate evidence.

## 4. Analysis architecture

```mermaid
flowchart LR
    I[Read-only repository inventory] --> P[Content-addressed parse cache]
    P --> M[Manifest and build adapters]
    P --> L[Language and framework adapters]
    P --> C[Configuration and API adapters]
    M --> F[Typed facts with source evidence]
    L --> F
    C --> F
    F --> R[Resolve identities, bindings and conditions]
    R --> A[Canonical architecture graph]
    A --> V[Deterministic nested view]
    V --> G[Compound layout worker]
    G --> U[Native SwiftUI / AppKit canvas]
```

### Shared model

Add a separate versioned architecture capability, provisionally `architecture_map_v1`, with overview/children/evidence paging. Keep existing `project.graph` schemas for source dependencies and old-client compatibility. Do not overload a source `area` into an application, deployment and endpoint simultaneously.

Core records should include:

- `Entity`: stable logical key, kind, declared name, source anchors, supported role facts and context memberships.
- `Relation`: typed source/target, source evidence IDs, conditions/context, interface/message identifier and resolution status.
- `Evidence`: byte-safe file ID, content digest, source range/configuration pointer, extractor ID/version and referenced supporting facts.
- `ViewOccurrence`: reference to an entity, chosen visual parent and boundary ports. An entity can appear in multiple deployment contexts without becoming two unrelated facts.
- `Coverage`: capabilities actually exercised by subproject; unresolved counts/reasons, skipped scopes and freshness.
- `Snapshot`: input, analysis and view fingerprints; stable graph payload; observational timing/progress stored separately.

A deployment context, source module and logical component are different relationships. Keep them separate in the canonical model. Select one well-defined parent tree for a view; shared libraries appear once with references, or as explicitly linked occurrences when context requires it. Do not force multi-parent truth into the current single-primary-area model.

Cross-project relationships require exact declared identity/binding, never matching names, ports or similar technology. When only a schema or address is known, show that declared interface/endpoint without guessing the remote implementation.

### Adapter contract

Use first-party Rust modules behind a common interface initially. A module declares its ID/version, supported file formats/framework versions, detection rules, dependencies on other facts, resource budget and emitted fact types. It receives bounded read-only source/parsed data and emits facts, evidence, unresolved items and diagnostics. The core validates identities, provenance, bounds and deterministic ordering.

Separate modules by responsibility:

1. **Manifests/build structure:** package.json workspaces, Cargo, SwiftPM/Xcode, go.mod/go.work, Python project metadata, Maven, literal Gradle subsets, .NET projects, Composer, Ruby manifests and literal CMake/Bazel subsets.
2. **Language bindings:** reuse JS/TS, Swift, Python, Go and Rust; expand Java/Kotlin, C#, PHP, Ruby and C/C++ independently. Preserve unsupported scopes rather than withholding unrelated manifest facts.
3. **Framework semantics:** bounded route registration, DI, client construction, worker/event APIs and storage operations for named supported framework versions. Syntax matches must resolve the relevant binding; an unrelated function named `get` is not an HTTP route.
4. **Deployment/interfaces/data:** Compose, concrete Kubernetes resources, OpenAPI, protobuf, AsyncAPI, SQL/schema declarations and supported literal Terraform references. Templates, scripts and unresolved interpolation remain explicit limitations.

Facts from several modules compose into a proof chain. Example: a SQLModel engine reads a configuration field → Compose binds that field to hostname `db` → the same Compose context declares the PostgreSQL service. Do not draw that connection merely because Python imports SQLModel.

**No code execution on import.** Read build declarations without invoking Gradle, Swift manifests, Cargo build scripts, package scripts, PHP/Ruby configuration, Helm rendering or repository executables. No dependency installation, remote `$ref` fetch, host environment/secret expansion or symlink escape. Parse limits and malformed-input containment apply equally to configuration. Existing generated artifacts may be read only with explicit provenance and freshness; do not generate them by running repository code.

Precomputed SCIP/compile evidence may become an optional local input with content/version validation. Merely having a language server installed must not change the default map.

### Plugins later, without a rewrite

The first release of the new map should ship known adapters. An arbitrary native-library plugin loader adds distribution/security/compatibility work before it improves coverage. Establish the module contract and fixture conformance now; introduce externally installable plugins only when there is a demonstrated need.

A later extension host can accept pinned, explicitly installed adapters in an isolated process or restricted Wasm environment, with host-mediated read-only input, no implicit network/process access, deterministic work limits and output validation. Plugin version/profile becomes part of the analysis fingerprint. Repository-local files must never silently install or execute a plugin. Wasmtime's fuel and interruption mechanisms are a candidate, not a selected implementation dependency. [Wasmtime configuration](https://docs.rs/wasmtime/latest/wasmtime/struct.Config.html).

## 5. Determinism and indexing lifecycle

Define the guarantee precisely: **the same repository input bytes, analysis profile, adapter versions and layout version produce the same completed facts, IDs, ordering and canonical geometry**, regardless of cache warmth, checkout path, worker completion order or previous navigation. Analyzer upgrades may intentionally improve the map; disclose that version change. Identical content across separate imports must have equivalent structure/layout even though Atlas's project/session IDs differ.

- Derive entity keys from repository-relative byte-safe paths plus qualified declarations/configuration pointers. Avoid registration UUIDs, absolute paths, inode values, timestamps and line-number-only identity.
- Hash eligible tracked/working-tree content, relevant manifests/ignore rules and explicit analysis context. HEAD alone is insufficient when working files changed. Never use host environment variables to choose a profile silently.
- Canonically sort facts and edges before resolution, aggregation and layout. Pin parser/query/adapter/layout versions and the ELK seed; a fixed seed alone does not normalize input order.
- Keep semantic revision separate from scan duration, observation time, retries and diagnostic timing. Fix the demonstrated Rust timeout-dependent publication.
- Prefer deterministic work budgets/checkpoints. Wall-clock deadlines may cancel/yield work but must not publish an arbitrary half-processed “completed” map. Retain the last completed view, or show a clearly incomplete structural phase. Publish completed phases atomically; do not rearrange as individual worker results arrive.
- Preserve conditions and configuration variants as explicit graph inputs. Do not merge development, test and production into a fictitious combined deployment. Default to declared base/default configuration when provable; otherwise show separately identified contexts and an unresolved choice, without guessing from the machine.
- Treat progressive presentation as a view of canonical geometry. Pan, zoom, focus and disclosure are presentation state, not source facts or saved manual positions. The same view state yields the same display; UI text scaling must not alter semantic identity.
- Incrementally invalidate facts using file/configuration dependency keys. An alias, workspace, route-prefix or deployment-binding edit must invalidate dependent relations beyond the directly changed file. Compare incremental output against a clean rebuild.
- Verify the source generation before publication; if inputs change mid-scan, invalidate/retry the affected generation. Never combine current nodes with stale relationship evidence.

Avoid a history-dependent “preserve old positions” layout in this mode: two checkouts reached through different edit histories must converge. Across a code change, exact position stability is a best-effort readability objective; repeatability for identical final inputs is the stronger requirement.

## 6. Native diagram and navigation design

[Open the proposed visual concept](../../helpatlas/repo-map-research-2026-10-12/design/systems-map-concept.png) · [SVG](../../helpatlas/repo-map-research-2026-10-12/design/systems-map-concept.svg)

The concept is manually curated from the pinned FastAPI source to illustrate UI and semantics. It is not new analyzer output or a live trace. That repository currently builds its frontend into the backend image and serves it from the application: two source folders must not automatically become two deployed services.

### First view

Show applications and their main internal components together. Use nested rounded boundaries with header bands, subdued depth-dependent backgrounds and consistent labels. Show datastores with an additional shape/icon and external endpoints with a distinct border; never rely on color alone. Keep source dependencies available as a secondary layer, with communication/configuration relationships leading the default architecture view.

Every expandable boundary has a disclosure chevron, child count and visible child preview or “N more components” affordance. A node with hidden contents must never look like an empty leaf. For large parents, show a deterministic, explicitly bounded summary with the hidden count and a focus action; avoid shrinking hundreds of boxes into unreadable text or silently dropping content.

Use source-derived names plus compact factual summaries. Repeated names include parent context. Tests, tooling, generated/vendor inputs and disconnected libraries remain discoverable in clearly named sections/layers; they should not dominate the default application view. Classification must have a stated basis, and coverage must report exclusions.

### Semantic zoom and focus

- Ordinary zoom: system boundaries, main components and major labeled interactions.
- Closer zoom/focused boundary: additional nested components, ports, routes and local connections.
- Detailed inspection: exact files, symbols and proof chains in the inspector, not a box for every line of code.
- Keep outer-boundary context/breadcrumbs visible. Add **Focus inside**, **Back to parent** and **Fit selection** alongside whole-map Fit. Double-click can focus a boundary; a button and keyboard equivalent provide the same action.
- Pan/zoom must not unexpectedly re-layout nodes. Precompute stable geometry/projections and reserve boundary space; use screen-space thresholds with hysteresis to avoid detail flicker. Reduced Motion disables animated transitions.
- Blank-space click clears map selection; Escape dismisses the map inspector/selection where focus belongs to the map. Never consume Escape or ordinary typing from an active terminal/editor.
- Disable manual structural editing and node dragging in this mode; dragging the canvas pans. Retain existing annotation/layout records for migration safety, but do not let them silently alter the generated architecture.

Apple's disclosure guidance supports visible controls for hidden content, and its input guidance calls for standard gestures and alternative input paths. [Disclosure controls](https://developer.apple.com/design/human-interface-guidelines/disclosure-controls), [pointing devices](https://developer.apple.com/design/human-interface-guidelines/pointing-devices), [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

### Connections and evidence

Prefer orthogonal routes with restrained rounded corners, arrowheads, short verb/protocol labels and explicit boundary ports. Layout must account for label dimensions. Aggregate parallel relations only by matching endpoints/type/context and show a count; preserve all underlying evidence. Do not fuse unrelated arrows into a bus that implies an actual broker.

Selecting a component emphasizes its neighbors while keeping background context. Selecting an edge opens a compact explanation, conditions and source links. Multi-hop exploration follows proven relations and exposes unresolved breaks. Hidden relations are counted and accessible through the inspector/search; dense-graph simplification is explicit.

The outline/search must expose the same hierarchy and relations to keyboard and VoiceOver users. At the minimum supported window, controls remain reachable and the inspector can collapse. Agent badges remain overlays and cannot influence layout, meaning or project focus.

## 7. Layout engine decision

| Candidate | Assessment | Decision |
| --- | --- | --- |
| Extend current fixed-size native layout | Reuses code, but requires compound sizing, boundary ports, edge labels, cross-level routing and stable detail projection | Keep as fallback/reference; do not assume this is a small styling change |
| ELK Layered / elkjs | Strong match for directed nested diagrams; tiny local probe is deterministic and works in JavaScriptCore with host support | Preferred, gated by a bounded native integration and quality spike |
| Graphviz dot | Supports directed graphs and clusters; native integration is possible, but interactive compound projections still need Atlas logic | Backup to compare if ELK fails native requirements |
| Force-directed layout | Useful for some network exploration; motion and unstable placement conflict with this map's primary readability/repeatability goals | Exclude from the default architecture map |

[Graphviz dot](https://graphviz.org/docs/layouts/dot/) and [compound edges](https://graphviz.org/docs/attrs/compound/) are reference alternatives. The ELK proof is in [layout results](../../helpatlas/repo-map-research-2026-10-12/results/layout-summary.json) and [JavaScriptCore comparison](../../helpatlas/repo-map-research-2026-10-12/results/layout-jsc-summary.json).

The native spike must validate a bundled local engine in an isolated cancellable layout worker, without shipping Node or a browser UI. Send bounded graph JSON in and geometry out. Keep JavaScript execution off the main thread and outside the process owning provider sessions; a worker timeout must not stop an agent. Validate hostile/malformed graphs and termination/restart. Pin versions and include the actual dependency license/notices before distribution. Quantize geometry at the protocol boundary and check cross-engine reproducibility rather than trusting floating-point coincidence.

If this spike fails, compare a native Graphviz worker or a bounded compound extension of the current engine using the same corpus and model; do not replace the app with a web canvas. The isolated CLI prototype is not approval to embed its minimal timer pump unchanged.

## 8. Coverage expansion order

Advertise capabilities, not a binary list of “supported languages”. Every readable repository gets inventory and source structure; architecture depth depends on available declarations and implemented rules. A library, CLI, infrastructure-only repo and service system should produce different truthful diagrams. No local analyzer can guarantee complete runtime data flow for every dynamic program.

| Wave | Shared value | Concrete initial scope |
| --- | --- | --- |
| A — declarations and nested structure | Improves many stacks before deep semantics | Existing five language families; workspace/target manifests; add .NET project references and Maven declarations; literal Composer namespace/package data; Compose and concrete Kubernetes boundaries |
| B — useful system interactions | Turns selected representative maps into architecture diagrams | FastAPI route/session/config bindings; supported JS/TS route/client forms; Go/protobuf client/service bindings; Atlas native target/process/pipe/storage path where statically resolvable |
| C — next stack modules | Expands based on recorded missing capabilities | Spring routes/constructor bindings; ASP.NET endpoint/DI/storage registrations; Laravel/Rails literal routes and supported bindings; richer Rust/Go library/CLI structure |
| D — specialized contracts | Adds diagrams appropriate to more repo types | AsyncAPI/events, SQL objects, literal Terraform/IaC references, C/C++ compile-description inputs, Android/mobile, notebooks/data pipelines and supported CI/build graphs |

Each adapter ships with its own declared subset, version contract, positive/negative fixtures and incremental tests. Prioritize by demonstrated improvement in the corpus, unresolved user repositories and maintenance cost. Do not claim Wave D is required before shipping a useful first map, or that all frameworks in a language are supported by its parser.

## 9. Implementation sequence and completion gates

Work on one bounded implementation task at a time. Each source change needs affected tests, applicable build and fresh independent review under repository rules. Product/UI acceptance remains explicit. Helper spikes/corpus stay in `helpatlas`; durable product tests and code belong in Atlas when implementation begins.

| Phase | Observable deliverable | Completion checks |
| --- | --- | --- |
| M0 — prerequisite reliability | Indexing/inspection cannot stop unrelated live sessions | Repair the recorded fatal-read-timeout path first; two managed PTYs remain responsive through held inspections, late replies, cancellation, worker failure and restart. Preserve bounded admission and uncertain-mutation rules. |
| M1 — canonical architecture contract | Same input produces the same fact graph, independently of the existing source-area model | Freeze schema, identity, evidence/context and version rules; pin corpus expectations; fix timing-dependent semantic revisions; cold/warm/restart/different-path/order determinism; old schemas remain decodable. |
| M2 — nested declarations | Atlas, library/CLI, .NET/JVM and deployment examples show meaningful declared boundaries | Implement bounded Wave A slices; exact membership/reference proofs; no runtime flow invented; unknown/malformed configuration stays local to its scope; source and Git state unchanged. |
| M3 — first end-to-end architecture map | FastAPI template shows services, internal routers/assets, and evidenced configured storage connection | Concrete positive/forbidden fixtures and proof chains; source changes update the right relation; conditional/private routes and deployment variants stay truthful. Add Online Boutique and Atlas interaction slices independently. |
| M4 — native nested diagram | Main systems/components visible together; zoom reveals clear deeper structure | Complete the layout spike; integrate versioned geometry/native renderer; no node/label overlap or edge-through-node obstruction on accepted cases; arrows/ports remain attributable; keyboard/search/disclosure/minimum-window/session continuity accepted. |
| M5 — incrementality and migration | Editing/reopening yields the same final map as a clean rebuild without changing task identity | Cache invalidation for source/config/manifest/rename/delete; cold vs incremental equality; stale evidence rejected; old manual data retained without influencing canonical maps; crash/upgrade/mixed-capability tests. |
| M6 — broaden and qualify | Additional stack modules improve measured cases without false connections | Wave C/D one module at a time; extend independent ground truth before implementation; publish capability limits, performance results and tested versions. |
| M7 — release checkpoint | One accepted source-matching candidate includes the new map | Full required backend/migration gate, final user journeys, independent release review, signing/notarization/install checks. No separate release claim based only on map rendering. |

M1 can establish contracts while the release-safety repair is scoped, but enlarged live indexing and UI integration depend on M0. M4's geometry spike can use frozen M1 fixtures before all framework adapters exist. The first useful vertical slice is **declarations → FastAPI relationships → native nested map**, not every language and plugin system at once.

## 10. Evaluation: what “good” means

### Semantic correctness

Before implementing a module, manually annotate required entities, relations, conditions and forbidden relations for its pinned cases. Source evidence must be independently reviewed; do not derive the expected answers from the implementation's output. Require all designated critical facts and **zero forbidden connections** in those fixtures. Report recall for the declared subset separately from inventory coverage; edge count alone is not quality.

Add synthetic negative/mixed cases: a folder called `database` without a datastore; a dependency never called; unrelated APIs named `get`; unused proto definitions; Compose ordering without traffic; ambiguous hosts; duplicate project names; mutually exclusive profiles; dynamic imports/DI; malformed/templated config; cycles; disconnected modules; symlinks/gitlinks; Unicode/raw paths; generated/vendor inputs. Include at least one pure library, one infrastructure-only repo and one unsupported-language repo so “everything is a web app” cannot pass.

### Reproducibility

For the same analysis profile, compare completed canonical bytes and geometry over repeated cold scans, warm cache, restart, relocated clone, shuffled file/fact order and different worker schedules. Compare two edit histories converging to the same final content. Change mtimes only; result must not change. Change a manifest/profile/adapter version; the appropriate fingerprint must change. Separate runtime observations and incomplete progress from these comparisons.

### Comprehension and usability

On at least the native app, full-stack, distributed-service and library cases, ask a user to identify the main executable/application, major components and one evidenced interaction within about 30 seconds. Then ask them to locate its source proof and find hidden children without instruction. Record answers/time, not just aesthetic approval. Check small/large text, reduced motion, keyboard-only navigation, VoiceOver and the minimum window. No claim of full accessibility acceptance until tested.

### Performance targets to validate, not current promises

Use a documented Apple Silicon baseline. For a representative repository up to roughly 2,500 eligible source files/25 MiB, target a useful structural view within one second and the first completed supported architecture view within five seconds. For roughly 25,000 files/250 MiB, target structure within two seconds and continued background analysis without UI/input stalls. Establish memory/storage caps before enabling that larger profile; these sizes exceed some current scan limits and are not permission to silently remove limits.

Target 60 fps pan/zoom on the accepted visible projection, with geometry off-main-thread, viewport culling and bounded edge rendering. Measure p95 terminal/control latency with and without indexing; target less than 50 ms added latency. Proposed indexing/layout memory budgets start at 256 MiB per worker and must be measured and revised explicitly. A deterministic partial/inventory fallback is preferable to memory exhaustion or session interruption.

The current seven-repo sample is small and developer-oriented. Add a larger monorepo and representative binary/generated-heavy cases during the performance phase, when disk capacity permits. Do not claim universal coverage, large-repo acceptance or layout collision quality from the present probe.

## 11. Optional AI boundary

No AI in the initial fact extraction, grouping or layout. If measured comprehension remains poor after local capabilities improve, consider an opt-in explanation layer over already proven facts, or use AI during development to propose adapter rules that humans review and deterministic fixtures validate.

An AI-produced architectural guess cannot enter the evidence-only canonical map. Any future proposal to add inferred boundaries/edges requires revisiting the user's explicit policy. Optional summaries must be separated from source facts and cannot alter canonical layout, so turning AI off leaves a complete local product.

## 12. Research handoff and next action

The complete helper workspace is [Documents/helpatlas/repo-map-research-2026-10-12](../../helpatlas/repo-map-research-2026-10-12/). It contains six shallow public checkouts, an isolated Atlas snapshot, notes, repeatable CLI probes, original results and an illustrative SVG/PNG. About 60 MiB was used before the final preview; no unrelated files were deleted despite low free disk space.

Performed: source/design review, official-document research, 14 existing-runtime scans plus four focused repeat scans, unchanged-working-tree checks, 12 layout runs, JavaScriptCore feasibility comparison, and render/inspection of the concept illustration. Preserved both initial JavaScriptCore host failures. Not performed: new architecture extraction implementation, app build/UI launch, paid provider work, large-repo benchmarks, native layout-worker integration, migration acceptance or public release.

**Next implementation result:** contain inspection failures so indexing cannot interrupt sessions, then freeze the canonical architecture contract and the first declaration-to-diagram slice. Keep release safety work visible in [the worktable](WORKTABLE.md) and [public-release review](PUBLIC_RELEASE_REVIEW_OCT12.md). This plan is the proposed map work sequence; it does not mark those phases completed.
