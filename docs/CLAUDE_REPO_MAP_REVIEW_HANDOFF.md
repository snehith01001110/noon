# Claude handoff — review the systems-map plan before implementation

> **Historical — review delivered October 12, 2026.** See
> [the Claude review](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md) and
> [the revised execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md). Do not repeat
> this review; the instructions below record the request as it was given.

**Current task: independent plan review and revision. Implementation has not
started.** The user explicitly wants a fresh Claude chat to review the plan
thoroughly and make necessary changes before work continues. This handoff records
the conversation context; it does not assume the new chat inherits that history.
Use [WORKTABLE.md](WORKTABLE.md) for live status. Once this review is delivered,
update that status; do not repeat the review automatically in later sessions.

## User direction and scope

Latest request, October 12, 2026:

> “i want to switch to claude and have it review the plan thoroughly and make any
> necessary modifications before we continue. make sure it would have the
> necessary context”

The preceding request was further analysis followed by a plan to execute with
Sol. That plan is written; **the next action is now Claude review, not SM00
implementation**. The user authorizes direct improvements to the plan. Review it
independently, challenge its assumptions and simplify unnecessary work. Do not
merely approve the existing proposal or append a competing plan without fixing
the authoritative one. Finish this session with the revised plan and findings;
leave implementation unstarted for the user's subsequent continuation.

**Model scope:** Claude is the user's explicit choice for this plan review. No
specific Claude version/effort was selected. Record the actual selection only if
available; otherwise record it as unknown. The existing Sol / High implementation
and source-review tags do not require this documentation/planning review to use
Sol, nor a new model-confirmation question. Do not delegate the requested Claude
review back to Sol. This does not change later implementation model choices or
waive fresh source reviews for future implementation changes.

## Read in this order

1. [AGENTS.md](../AGENTS.md) and [WORKTABLE.md](WORKTABLE.md), especially the new
   current-review instruction. Preserve unrelated edits and check branch/status.
2. [Repository systems-map execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md):
   the authoritative proposed SM00–SM15 sequence to review and revise.
3. [Original research plan](REPO_SYSTEMS_MAP_PLAN.md): interview decisions,
   seven-repo baseline, technology research and primary-source citations.
4. [Product plan](PLAN.md) and the opening/current guidance in
   [graph workspace execution guide](GRAPH_WORKSPACE_IMPLEMENTATION.md).
   Older manual-grouping, agent-scan, model and campaign sequences are historical;
   they cannot override the latest interview or this review request.
5. [Public-release review](PUBLIC_RELEASE_REVIEW_OCT12.md) and
   [UI revision handoff](UI_REVISION_OCT12.md) for the safety prerequisites and
   behavior that must survive the redesign. Read deeper historical handoffs only
   when a concrete review question requires them.

Baseline before this handoff: local `main` at **`a6e5a76`** (execution-plan docs),
following `56880b8` (initial map research) and `77b9c18` (release-review docs).
Latest application implementation is **`b4e3b0e`**. The intervening map work is
planning/research only. Use `git show a6e5a76:docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md`
if you need the pre-review proposal for comparison; inspect current HEAD/status
instead of assuming the checkout has not advanced.

## Decisions already made by the user

- The first view should explain the major systems and how data flows between
  them, rather than presenting an undifferentiated collection of boxes.
- Support as many repository types and mixed stacks as possible. Research
  modular analyzers/plugins; do not assume every repo is a web application.
- Local analysis first. Optional AI may address demonstrated shortcomings later;
  it is not required where deterministic local techniques suffice.
- Only directly supported structures and relationships. Do not guess architecture
  from names/folders or turn imports/startup ordering into runtime data flow.
- Fully automatic generation, without manual grouping, naming, relationships or
  saved node placement. Identical repo inputs should give the same completed map.
- A simplified whiteboard-style architecture diagram, with systems and main
  components together, nested boxes, zoom/focus and visible signs of hidden content.
- Keep the app responsive, intuitive and native on macOS. Preserve improved
  spacing/click targets, map framing, blank-space deselection, Escape dismissal,
  chat Return/IME behavior and the IDE-like workspace.
- Project files/plans stay in **`/Users/nayak/Documents/atlas`**. Public test repos,
  helper code/documents, research notes, temporary outputs and images stay in
  **`/Users/nayak/Documents/helpatlas`**.

Do not reopen this interview routinely. Architecture/engine choices, proof rules,
phase order, estimates, performance targets and implementation complexity are
proposals to challenge. A change to the settled product requirements belongs to
the user; if genuinely necessary, ask one specific question at a time.

## Evidence available locally

Research root:
`/Users/nayak/Documents/helpatlas/repo-map-research-2026-10-12`.
Read its `README.md` and `research/followup-analysis.md` first. These are existing
local artifacts; no need to clone/install/run all inputs again.

| Artifact | What it establishes / limitation |
| --- | --- |
| `research/corpus-manifest.json`, `research/corpus-observations.md` | Exact origins/commits and source expectations for six public repos plus an isolated Atlas snapshot. |
| `repos/` | FastAPI template, Online Boutique, eShopOnWeb, Petclinic, ripgrep, Laravel and Atlas snapshot. These are disposable research inputs, not the user's active repositories. |
| `results/baseline.json` and per-repo graph JSON | Fourteen existing-runtime scans across seven cases. Low between-area edge counts are a baseline, not proof that repos lack dependencies. |
| `results/ripgrep-repeat-summary.json` | Four further unchanged scans have varying revision/coverage diagnostics but identical visible topology. This does not demonstrate changing geometry. |
| `research/proof-obligations.json` | Twenty-five exact source anchors for five manually reviewed claims. Remaining binding/condition obligations are explicit; no new extractor was implemented. |
| `results/layout-summary.json`, `results/layout-jsc-summary.json` | Small hand-curated ELK/JavaScriptCore feasibility and matching normalized geometry. Native hosting/signing/cancellation remains untested. |
| `results/layout-followup.json` | Five cases, three normalized repeat runs each; limited overlap and fit arithmetic. Not a broad quality/performance benchmark. |
| `results/layout-projection-comparison.json` | Expanded FastAPI fit shrinks 13-point labels to ~6.88 points; compact overview is 1056 × 428 and fits the 1100 × 650 reference canvas at 1:1. |
| `design/compact-overview-followup.svg` / `.png` | Rendered/inspected actual ELK coordinates with manually supplied facts and child previews. It is not a live app or automatically extracted diagram. |
| `results/followup-validation.json` | Planning link/ticket checks, matching anchors and seven unchanged fixture Git trees at that checkpoint. |

The proposed ELK version is pinned under `research/elkjs/`; it has not been
integrated into Atlas. Probe scripts are under `probes/`. Both failed initial
JavaScriptCore-host attempts and the later working shim are retained. Do not ship
the prototype timer/cancellation shim or call it native acceptance.

## Review questions that need real scrutiny

1. **Product usefulness:** will the proposed overview actually explain a new
   repository at a glance? Are four-component previews, hierarchy choice,
   hidden-child counts, focus/back navigation and large-graph behavior coherent?
   Could the proposal still produce attractive but uninformative boxes?
2. **Data flow:** do arrow types/directions distinguish calls, query requests,
   returned data, writes, messages, configuration and build dependencies clearly?
   Does the first useful slice deliver enough evidenced interaction to satisfy
   the user's goal? Review real proof chains, not only the diagram vocabulary.
3. **Breadth and proof:** are language/framework/build adapters composable and
   practical? Check the FastAPI frontend/settings validator, Traefik routing
   defaults, Skaffold image bindings and Go helper/RPC flow. Identify where the
   plan assumes bindings a local analyzer has not actually proved.
4. **Determinism:** examine identity namespaces, conditions, content/profile
   fingerprints, diagnostic timing, canonical ordering, fixed geometry bins,
   cold/incremental convergence and the distinction between map and camera state.
5. **Responsiveness and process ownership:** is the inspection-timeout prerequisite
   sufficient? Are separate indexing/layout workers justified and correctly
   bounded? Challenge cancellation, late replies, queue saturation, malformed
   outputs, control starvation and failure behavior without changing provider ownership.
6. **Migration/task context:** can architecture selection coexist with historical
   area IDs, requested scopes, prompts, drafts and workspaces without reinterpretation
   or data loss? Is a new context protocol the smallest safe solution?
7. **Native implementation:** validate the proposed JavaScriptCore/helper/ELK
   direction against actual macOS packaging, signing, cancellation and layout
   needs. It is a preferred candidate, not a final dependency commitment.
8. **Budgets, caching and safety:** are input capture, memory targets, symbolic
   configuration, redaction, partial coverage and cache invalidation mutually
   consistent? Repository imports must not execute repository code or read host
   secrets. Preserve the existing safe Git-reader and path/identity guarantees.
9. **Delivery scope:** are SM tickets small and ordered well? Can the first useful
   vertical slice arrive sooner? Remove unnecessary infrastructure/review overhead
   while retaining meaningful correctness gates. Do not silently require every
   expansion-wave adapter before the limited public release.
10. **Validation:** does independent ground truth include counterexamples and
    unsupported/library/infrastructure repos? Are performance/accessibility claims
    measurable and honest? Which remaining claims require a bounded implementation
    spike rather than more paper analysis?

Useful source entry points: `Runtime/src/graph.rs`, `graph_index.rs`,
`graph_config.rs`, `rust_index.rs`, `code_map.rs`, `review.rs`, `inspection.rs`,
`server.rs`, `task_scope.rs`; AtlasCore `RuntimeClient.swift`, `TaskScope.swift`,
`GraphProtocol.swift`, `GraphLayout.swift`, `WorkspaceState.swift`; Atlas models
`InspectionQueue.swift`, `InspectionCoordinator.swift`, `WorkspaceModel.swift`,
`WorkspaceCanvasModel.swift`, `AtlasStore.swift`; `ContentView.swift` and
`GraphAreaEditor.swift`. Check the real source and relevant tests; prior summaries
are leads, not substitutes for independent inspection.

## Boundaries and completion

- Review and edit planning/instruction documents. Bounded read-only source
  inspection, primary-source research and focused disposable probes are allowed.
  Keep new helper work under helpatlas. Do not start app implementation, launch
  apps/providers, drive the UI, touch live user repos, push or publish.
- Do not start/resume the implementation campaign or create a persistent goal
  for this review. Old "continue" and Sol bootstrap instructions are deferred.
- Prior analysis observed only ~234 MiB free. Recheck before any substantial
  probe/download; do not delete unrelated files or retained release evidence.
- Existing release blockers remain separate: fatal inspection timeout, unresolved
  real-provider launch/map failures, packaging/prerequisite/notices gaps and
  final candidate notarization/manual acceptance. A better plan fixes none of
  those by itself. No new architecture extraction, native worker, migration,
  scale or UI acceptance has passed.

Deliver these results:

1. Revise `docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md` directly, including task order,
   contracts and checks where needed. Keep one authoritative implementation plan.
2. Write `docs/REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md` with prioritized findings,
   evidence, changes made, retained tradeoffs, unresolved gates and the recommended
   first implementation result. Distinguish verified findings from proposals.
3. Reconcile affected research/product/guide pointers. Update WORKTABLE.md and its
   log so a subsequent session sees review complete and the revised next action.
   Remove/retire the pending-review instructions in AGENTS.md and CLAUDE.md when
   the review is actually delivered; retain this handoff as historical context.
4. Run documentation link/diff checks, commit the documentation locally under
   repository rules, and report the revised plan and material changes to the user.
   No build/full regression or additional implementation review is required for
   documentation-only edits. Leave implementation pending in this review session.
