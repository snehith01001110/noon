# Atlas implementation plan

> Systems-map plan review complete: [revised execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) and [Claude review](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md). SM00 is complete at `2d6b37a` via the release session; the next map result is SM01. See [the worktable](WORKTABLE.md).
> before implementation. The new session should complete that review and report
> the revised plan rather than begin an implementation ticket.

> October 12 map direction: [Deterministic repository systems maps](REPO_SYSTEMS_MAP_PLAN.md) records the interview, research and measured baseline; [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md), revised by the Claude review, gives the authoritative SM00–SM13 sequence and completion checks. Automatic local evidence-backed nested maps replace the older manual-grouping/agent-scan direction for this redesign. The plan is not yet implemented; historical status below remains evidence of the existing app.

> Current release scope and execution order are in [WORKTABLE.md](WORKTABLE.md), revised from the completed user interview. Older implementation/status/next-action entries below remain historical evidence, not the active queue. User-owned UI testing and the release-first rules in [AGENTS.md](../AGENTS.md) supersede old automatic GUI and blanket repeated-gate procedures.


Atlas is a macOS agent orchestrator for developers working across repositories, technology stacks, and agent providers. Users choose the tasks and agents. Atlas manages their workspaces, sessions, visibility, and review workflow.

## Agreed product behavior

- Reuse installed agents and existing authentication. Launch sessions inside Atlas by default; connect to or resume existing sessions only where the provider supports it.
- Support simultaneous projects and agents on a shared graph workspace, with project focus and a global attention inbox. The proposed default is an overview of several projects; users can focus one without hiding other projects' agents or attention requests.
- Generate deterministic nested systems/components automatically from repository evidence, with source drill-down, semantic zoom and explicit fallback/coverage. The new map has no manual structural editing; preserve existing task/source identities and historical metadata during migration.
- Use local analysis for the systems map. Optional future AI must address a measured gap and stay separate from the evidence-only canonical graph; it is not required for indexing.
- Surface observed activity, approval requests, questions, errors, and work ready for review. Selecting an agent opens its detailed session and terminal/workspace views.
- Use ISO for isolated workspace lifecycle, after its reliability issues are fixed. ISO uses Git worktrees underneath; this is not an execution sandbox.
- Include built-in diffs and an explicit manual merge action.
- Closing a window keeps the app running. Quitting with active work offers keeping Atlas running in the background or stopping managed agents and quitting. Full application exit ends app-owned execution in the first version.
- Public release is the intended audience. Indexing must remain useful across varied repository types, with explicit language/configuration coverage and graceful fallback. Packaging and distribution require separate release validation.

## Implementation sequence

| Milestone | Deliverable | Completion check |
| --- | --- | --- |
| 1. Application foundation | Native Xcode project, navigation, labeled previews, project registration, and task drafts | Build and run locally; drafts survive relaunch |
| 2. ISO hardening | Ownership-safe creation/rollback, active workspace protection, reliable state and setup | Regression tests cover the previously reproduced failures |
| 3. First real task | Installed agent launched in an ISO workspace with a real terminal and saved session identity | Complete a task, inspect files, close and reopen its window |
| 4. Provider adapters | Claude Code, Codex, generic terminal support; then Gemini CLI, OpenCode, and compatible ACP providers | Declare and verify capabilities for each installed version |
| 5. Live logical map | Local index, optional agent grouping, editable areas, workspace changes overlaid on a shared map | Changes update the appropriate areas without constant layout movement |
| 6. Attention and review | Provider-supported replies/approvals, global inbox, real diffs, conflict checks, manual merge | Resolve attention and integrate work without affecting another session |
| 7. Recovery and validation | Concurrent project handling, output pressure, interruptions, state reconciliation | Complete the end-to-end acceptance scenario below |

The orchestration foundation is implemented: durable SQLite state, a versioned Swift–Rust bridge, restricted ISO creation, supervised PTYs, real terminals, explicit capabilities, failure attention, and crash/shutdown recovery. ISO setup/GC/deletion remain disabled pending their own hardening.

The first review workflow now includes:

- Read-only workspace changes and per-file diffs from the exact starting commit, with bounded previews and existing-session baseline recovery from ISO metadata.
- A local graph with stable source/package directory areas, bounded JavaScript import evidence, source membership drill-down, and shared session change overlays. The native graph shell supports project groups, focus/collapse, pan/zoom, saved placement, a global dock, and contextual review. Editable logical areas and primary membership are implemented with folder hierarchy context. Declared relationships and agent-assisted grouping remain planned.
- Direct Claude task submission and hook-based working/input/approval/response-finished states. The G11-C Codex implementation adds literal task submission and version-gated tool/approval/finished-turn metadata with normal hook trust review; required Astra lifecycle review is verified; installed hook execution, trust interaction and authenticated real-provider acceptance remain partial. Codex file activity is unavailable. Replies and permission choices happen in each provider’s terminal. Generic providers remain available without inferred agent status.
- Structured Git status transitions and private Trace2 command metadata for each live ISO workspace (G11-D required Astra correctness review verified). Git state stays distinct from provider reads/edits and the review diff against the creation commit; status requiring disabled content filters is unavailable. G11-E now presents Git/Codex observations in workspace cards and session history, with explicit partial-history and unavailable-state labels.
- Durable draft-to-session links for new launches, preventing accidental duplicate runs. Historical unlinked drafts are retained rather than matched by title.

The next product milestone is the unified graph workspace described below. Preserve the runtime and review foundation while replacing the separate map, agent, and changes destinations. Validate the observed Claude workflow with a real user task, including initial workspace trust, a question/approval, a follow-up, and review while another session runs. Explicit integration with conflict checks follows. Diff review and the read-only merge check (G13-A) are implemented. The explicit merge (G13-B) is implemented: a merge commit through the user's own `git merge` and hooks, journaled for crash recovery. Its first fresh-session Opus review produced fixes, including recovery waiting for a merge left running by a crash or quit. An independent review found three further issues (G13B-R5–R7): output from background hooks escaping spool limits, permanent lock errors stalling recovery, and missing leftover-lock warnings on completed recovery. Their implementation fixes now strictly cap captured output, surface lock failures without indefinite retry, and name leftover locks on completed outcomes. Fresh-session review verified the lock-error and leftover-lock fixes but found two output-capture regressions (G13B-R8/R9): collector shutdown loses buffered diagnostics, and a crash can erase capture-cutoff warnings. Both are now repaired: the runtime collects output itself without buffering, and journals the reason before closing capture early. Fresh-session review of the R5–R9 fixes is pending. Current retains the previously reviewed build; this follow-up does not update or launch it. Verified test-result reporting is not implemented.

## Workspace design revision

For file boundaries, proposed data contracts, task dependencies, model recommendations, and acceptance checks, follow [Graph workspace implementation](GRAPH_WORKSPACE_IMPLEMENTATION.md). Implement one task at a time and record its verification evidence there.

The October 2 review identified a product mismatch: folder cards, large explanatory headings, repeated task rows, and separate screens obscure simultaneous work. Atlas should let a developer see where work is happening across projects, respond to an agent, and inspect its changes without losing the map.

The execution guide records the implemented local index, shared refresh coordinator, and native graph shell, with isolated Debug acceptance evidence. Editable logical areas and primary membership are implemented; declared links and the complete acceptance milestone remain pending. The blue palette is implemented in source. The interactive concept uses illustrative connections and agent states; these must not be mistaken for repository analysis.

### Autoindexing revision — October 2

The approved implementation starts with G10-A: retained runtime graph generations, persistent file analysis, incremental invalidation and cached detail paging. Then improve actual logical boundaries (including PixelPane's Swift subsystems), add language adapters and evidence-backed connections, and integrate observed provider activity and Git state in attached workspace cards. Source graph structure, agent workspace changes, requested scope and observed reads/edits remain distinct. See the execution guide for the split tasks, model tags and acceptance checks. Do not run a repo's build/scripts implicitly to populate the map.

### Public repository coverage revision — October 3

Build indexing for varied public-use repositories. Paloma Data, PixelPane, TigerMonkey and the other connected projects are supplemental acceptance examples. **G10-H1 is complete**, with a shared fixture corpus covering web, backend/CLI, mobile, data/SQL, systems, infrastructure, docs/assets and mixed monorepos. It records useful inventory/grouping, verified relationships, forbidden connections, known gaps and resource behavior independently. **G10-H2 is complete, including its Astra / High contract review**, adding coverage reporting by language and observed configuration location, so unsupported analysis cannot be confused with a repository having no dependencies. **G10-D1 is complete, including its required Astra / High resolver review**: direct literal CommonJS inputs to exact local files, selected from the shared corpus. Review fixed format-dependent extraction-cache reuse and stale coverage descriptions; final acceptance passes 597 checks and isolated native evidence/filter/coverage checks.

Use the corpus results to select one subsequent adapter or grouping improvement. Common gaps in the existing JS/Python/Swift adapters compete with Go, Rust, JVM, .NET, C/C++, Ruby/PHP and proposed SQL/configuration/notebook support. SQL is not automatically next because one connected repository contains migrations. Keep generic fallback available, require evidence for every connection, and publish feature-level coverage rather than claiming universal semantic analysis. See [Repository indexing coverage](REPOSITORY_INDEXING_COVERAGE.md) for the matrix, delivery order and release checks; this revision supersedes earlier “next adapter” suggestions below.

The [historical baseline](REPOSITORY_INDEXING_BASELINE.md) passed 22 corpus tests within the 559-check H1 gate. Its reporting and CommonJS omissions led to H2 and G10-D1 respectively. Current corpus expectations require one exact CommonJS input each in frontend, Node and mixed profiles. Extension, directory and package searches remain outside D1: an ignored higher-priority file cannot be ruled out from eligible inventory alone. No production indexing behavior changed in H1. G10-E2 local Go package imports are now scoped and implemented. They expand the Go profile from inventory to observed same-module/explicit-workspace package inputs with located manifest/declaration proof. Required Astra / High+ resolver review is complete: five reproduced resolver defects are repaired and 629 integrated checks pass, including six actual cache-upgrade scenarios. Implementation native evidence/coverage/filter acceptance remains applicable; review did not change the UI. Other adapter candidates remain eligible as separate tasks.

### Primary workspace

- A compact toolbar contains project scope, search, global attention, and New task. Project scope changes the canvas, not which processes run. Project registration and settings live in a collapsible project rail; build documentation moves out of primary navigation.
- The main surface is a pan-and-zoom graph. Projects form named, collapsible groups. Inside each project, nodes represent logical areas such as Interface, Game rules, Billing, or Storage. At the overview scale, show project identity and activity; at normal scale, show areas; reveal files only on deliberate expansion.
- The left sidebar switches between Projects and Agents (October 3 user revision). Agents span all projects, with search, live sessions, history, drafts and recoverable removal. Each entry shows task, project, provider and observed state. Agent workspace cards attach to the map alongside source groups; verified read/edit badges remain visible even for read-only tasks.
- Selecting an area reveals its files, relationships, and agents in one contextual pane. Selecting an agent opens its terminal in that pane, with Changes as a tab. The pane can expand for focused terminal or diff work. Selecting or closing a pane never stops execution.
- Keep the canvas position, project focus, terminal screen, and scroll position stable while data updates. Use persistent session presentation state keyed by session identity, independent of SwiftUI view construction. Only explicit Stop, provider exit, or the documented application shutdown/recovery path changes process lifecycle.
- New task accepts a project and optional target areas. Requested scope and observed touched files are distinct: selecting an area is context for the agent, not an access restriction. A task can span multiple areas. Before an agent edits anything, it remains visible in the dock and at its requested scope.

### Graph meaning and readability

Project boundaries express membership; edges express relationships. Every edge must carry a type and evidence, such as a resolved import, package reference, configured service dependency, or a relationship explicitly added by the user. Clicking an edge shows that evidence. Similar names and shared technologies do not establish a cross-project dependency. Do not draw decorative connections to fill an incomplete map.

Start with package and module boundaries, then allow editable logical groups spanning directories. The optional installed-agent architecture scan proposes names and memberships for review. Local language adapters maintain supported dependencies. Unsupported or dynamic references remain unresolved; the UI must distinguish incomplete analysis from a project having no dependencies. Directory fallback remains available when no better structure is known.

Use a stable directional layout with saved positions. Aggregate file dependencies into area edges and bundle repeated relationships. Highlight the selected area's immediate neighbors; offer deeper exploration on demand. Collapse quiet projects and dense groups at lower zoom levels. Layout should change when structure changes or the user requests arrangement, not when an agent emits output. Overlap warnings must say what is observed: two sessions touching the same file is a potential conflict, not proof of an actual merge conflict.

Research supports this direction. [Obsidian's graph documentation](https://obsidian.md/help/plugins/graph) describes filtering, connection highlighting, and a local graph with adjustable depth. [Research on overview and detail in compound graphs](https://arxiv.org/abs/2408.04045) proposes preserving higher-level structure while revealing nested groups. Atlas's stable grouped workspace is a design inference from those patterns, tailored to supervising agents rather than exploring every source symbol.

### Visual direction

Use cornflower blue (`#6FA4FF`) for primary actions, selection, and active work. Pair it with a navy canvas (`#0B101A`), slate panels (`#121A27`), light text, and more legible secondary text (`#98A8C1`). Reserve amber for attention, red for failures or removed lines, and green for successful results or added lines. Always pair status color with a label or symbol.

At normal zoom, nodes show a name and one compact activity line. Paths, counters, timestamps, controls, and explanations belong in the contextual pane or tooltips. Remove repeated page titles, per-node Browse files buttons, permanent refresh timestamps, the large branded sidebar, and implementation notes from the normal workspace. Keep disconnected/error states visible when they require action. Provide keyboard selection and an equivalent searchable list of areas and agents so graph interaction is not required for access.

### Delivery and acceptance

1. Introduce the unified native shell, global agent dock, persistent terminal presentation, and contextual review pane using existing runtime data. Do not regress task creation or access to retained sessions.
2. Add a versioned graph model and cached index with stable area IDs, typed evidence-backed edges, and independent per-project loading/error states. Implement module/import analysis for an initial supported stack, with explicit fallback for others. Keep source-project structure separate from per-workspace change overlays.
3. Implement project grouping, selection, pan/zoom, saved placement, focus, and editable membership. Keep SwiftUI/AppKit and the existing terminal. Evaluate a separate layout engine against realistic graphs before adding another rendering stack. [ELK Layered](https://eclipse.dev/elk/reference/algorithms/org-eclipse-elk-layered.html) supports compound graphs, cross-hierarchy edges, and routed connections, making it a candidate for layout; its documentation does not establish that it is the best renderer for this native app.
4. Validate two projects with at least three concurrent agents: navigate and focus projects, answer one agent while another works, review changes in place, hide and reopen the pane, and close/reopen the window. Session identities and process state must survive each navigation action. Verify both ordinary terminal agents and observed Claude sessions, including actual questions and approvals.
5. Validate dense graphs, cycles, disconnected projects, unavailable indexers, stale snapshots, multiple agents touching one file, keyboard-only operation, and legibility at the minimum window size. No fabricated dependency edges or inferred provider completion states are acceptable.

The existing runtime currently supports eight concurrent sessions globally. This design must work across those sessions; increasing that limit requires separate resource and responsiveness validation.

The reported stopped tigermonkey session was journaled as stopping at 10:04:15 and stopped at 10:04:16 on October 2, during the approved application update, before the supplied 10:09 screenshots. A disposable shell session survived Agents → Code map → Changes → Agents with the same PID and in-memory marker. This rules out a general navigation-triggered stop in that test; a Claude-specific navigation issue has not been reproduced or ruled out through a real Claude run.

## Acceptance scenario

Run agents in two projects, close the window, return to an attention request, respond, review a completed task, and merge it without losing another agent's work. Repeat with a setup failure, noisy terminal output, a conflicting target branch, and an unexpected provider exit.

## Scope boundaries

Automatic task decomposition, remote execution, and an independent service that survives full Atlas termination are deferred. Public distribution is a product goal with separate packaging, signing/notarization, installation and upgrade gates. Agent and language support will expand through adapters; a public release must disclose its supported subsets and keep unsupported repositories usable through bounded inventory and grouping. Universal semantic analysis and universal session resumption are not assumed.


## Graph indexing implementation progress — October 2, 2026

G10-B source groups and editable primary membership are complete. G10-C Swift syntax relationships and opt-in imported IndexStoreDB evidence have completed the required Astra / High resolver review. Review fixes withhold uncertain nested/inherited/macro resolution and unsupported Xcode membership, and reject inconsistent compiler projections. PixelPane's final read-only scan exposes 193 files in 16 areas with 16 syntax connections backed by 175 explicit type references; these supersede the implementation's broader 30/884 counts. Coverage remains partial, with parser/target/member-lookup gaps visible. Compiler snapshots are explicitly selected and withheld when their repository baseline becomes stale. The final gate passes 427 checks plus two optional compiler-export checks; isolated native attachment, removal and restoration pass. Next is G10-D web-language resolution (Sol High+ implementation, Astra High+ review). Agent read/search/edit activity and Git workspace cards remain in G11; the live-map milestone remains incomplete. Task scope, model tags and detailed evidence are in `GRAPH_WORKSPACE_IMPLEMENTATION.md`.


G10-D web indexing and its required resolver review are complete. The user-declared GPT-6 Astra / High review fixed false connections at TypeScript configuration/package boundaries, literal workspace membership, CSS URL contexts and HTML script types. The integrated gate passes 458 checks; the final output-remapping refinement also passes all 31 runtime unit and 28 web integration tests. A separate Debug build and signature verification pass. The read-only TigerMonkey scan retains 59 files, seven areas, 12 connections and 78 references with unchanged Git status; coverage remains partial. Unsupported settings withhold affected connections explicitly. Additional language adapters (G10-E), connection presentation (G10-F), optional grouping/declared links (G10-G), and observed provider/Git activity (G11) remain pending. Continue with one selected task and its model check; the overall live-map milestone is incomplete.


## Native Mac UI polish — October 2, 2026

G09-P UI review and polish is complete on user-confirmed GPT-6.1 Sol / High. Atlas now uses a native Mac toolbar, project/area navigator, clearer agent dock, keyboard-searchable areas/tasks, persistent detail sizing and compact terminal/review presentation. Repairs include asynchronously arriving maps omitted from initial fit, expanded details collapsing during relationship navigation, low-zoom header overlap and search activating the wrong row. Native isolated acceptance preserves three simultaneous shell identities/PIDs across navigation, input, diff review and window close/reopen; a final-build shell repeats terminal-marker continuity. The integrated gate passes 458 checks and Debug/signature verification passes. The current production-identity candidate is at `build/Current/Build/Products/Debug/Atlas.app`; it was built without launching/stopping production. Detailed evidence and limits are in the G09-P handoff. G10-F connection routing and G11 observed provider/Git cards remain pending.


## Connection presentation and routing — October 3, 2026

G10-F is complete with GPT-6.1 Sol / High implementation and review. The map distinguishes imports/types/resources, filters those connections consistently with search/details, labels direction and evidence provenance, separates parallel endpoints and offers a chooser for ambiguous line clicks. Routing avoids blockers through bounded detours/search while retaining source positions; difficult connections remain inspectable in lists. The integrated gate passes 466 checks, with an isolated native filter/provenance/chooser run preserving a live shell PID and terminal marker across window reopening. Final Debug delivery is `build/Current/Build/Products/Debug/Atlas.app`; production was not relaunched. Next recommended task is G11-A activity events/attribution/gap recovery (Sol High+ implementation, Astra High+ lifecycle review), leading to observed provider/Git workspace cards. The complete live-map milestone and declared relationships remain pending.

## Activity foundation — October 3, 2026

G11-A implementation is verified on user-confirmed GPT-6.1 Sol / High; its required GPT-6 Astra / High+ lifecycle review remains pending. Atlas now has a bounded durable activity feed with explicit missed-event/restart recovery, exact file/session/project attribution and current membership checks. Historical observations do not override live session state or rearrange source topology. The integrated gate passes 481 checks, including eight isolated live terminals and PID/marker continuity during activity reads and blocked inspections. A separate Debug candidate and signature pass at `build/GraphWorkspaceG11A/Build/Products/Debug/Atlas.app`; it was not launched and the reviewed `build/Current` delivery is unchanged. Provider file observations, Git operations and attached visible workspace cards remain G11-B/C/D/E work. Detailed contracts, evidence, model provenance and unperformed acceptance are in the execution guide.

G11-A has now completed its required user-declared GPT-6 Astra / High lifecycle review. Four reproduced findings are fixed: advisory activity timeout ending the bridge, lost recovery refreshes under a full queue, provider observations missing integration/owner binding, and invalid stored cursor metadata escaping response bounds. The final integrated gate passes 486 checks; the isolated review build and updated `build/Current/Build/Products/Debug/Atlas.app` pass Debug compilation and signature verification. Neither app was launched. Next is G11-B Claude file/tool/approval observations (Sol High+ implementation or Astra High+ alternative, then Astra High+ review); provider/Git cards and the overall live-map milestone remain pending.


## Claude observed activity — October 3, 2026

G11-B implementation is verified on user-confirmed GPT-6.1 Sol / High; its required GPT-6 Astra / High+ lifecycle review remains pending. Claude's structured hooks now journal observed tool starts/results/failures, successful file reads/edits, searches and approval/input requests, with optional root/child call correlation. Exact regular paths within the session workspace may attribute files; directory, missing, symlinked, outside and ambiguous paths stay at workspace scope. The helper excludes raw prompts/content/outputs/errors and preserves provider permission decisions. Mac datagram bounds, duplicate/tracking limits and conservative pressure recovery are explicit. All 493 checks pass with a separate Debug/signature pass and isolated provider/second-shell PID and marker continuity. Real installed-Claude permission acceptance and visible agent/Git cards remain unperformed/downstream. The candidate was not launched and production delivery was not rebuilt. See the G11-B handoff and build/G11BEvidence/acceptance.json for scope, model provenance, checks and limitations.


### October 3 sidebar and live-map follow-up

The scoped G11-E Claude presentation is implemented: switchable Projects / Agents sidebar, recoverable session removal, attached workspace cards, read/edit badges and read-only agent drill-down. Compact overview presentation and automatic framing reduce crowding beside the inspector. Runtime/session ownership is preserved. The integrated gate passes 501 checks, with isolated native activity/removal/restore/terminal-continuity evidence. The production Debug candidate is staged under `build/Current`; the existing live user session was not interrupted for installation. Codex activity, structured Git operation indicators and the complete cross-provider milestone remain pending. See the G11-E handoff for evidence and limits.

### October 3 Python indexing follow-up

G10-E1 implementation is verified on user-confirmed GPT-6.1 Sol / High; the required GPT-6 Astra / High+ resolver review remains pending. Static Python imports now produce exact local regular-package/module evidence with locations, configuration/initializer proof, conservative omissions and retained incremental analysis. The integrated gate passes 520 checks, including 19 Python adapter fixtures and a live shell continuity check; a separate Debug candidate and signature pass without production relaunch. Read-only paloma-data acceptance retains all 283 files and 10 areas, resolves 173 Python references (119 within application code and 54 from tests) and preserves Git status. Automatic node grouping is unchanged. After the resolver review, refine G10-B Python package/Supabase boundaries as a separate task; optional installed-agent grouping remains G10-G.

G10-E1 has now completed its required user-declared GPT-6 Astra / High resolver review. Six reproduced cases of incorrect or unsupported resolution are repaired, and retained references share the documented budget. All 528 integrated checks and the updated `build/Current` Debug/signature checks pass. Read-only paloma-data acceptance preserves its 173 Python import references and unchanged Git status. The candidate is staged without relaunching the active app. Next is the separate G10-B boundary refinement: improve the 10 broad directory areas into useful Python/Supabase groups while preserving evidence and saved positions. Broader Python semantics and AI grouping remain pending.

### October 3 automatic grouping refinement

G10-B boundary refinement is complete on user-confirmed GPT-6.1 Sol / High for implementation and review. Python subpackages, labeled filename families in large flat Python packages, individual Supabase function/shared/test folders and SQL migrations now form useful areas. Read-only paloma-data indexing exposes 21 areas and 19 connections between areas, retaining all 283 files and all 195 verified references. Existing user overrides and cached generations survive; an actual prior-runtime cache upgrade reused all source analysis. Native acceptance also repaired a selection-framing bug that hid nodes when opening details. The final gate passes 537 checks, isolated native grouping/edit/evidence checks pass, and the updated Debug/signature-verified candidate is staged under `build/Current` without relaunching production. SQL relationships, remaining language adapters, optional AI architecture proposals and Codex/Git observations remain separate work. The public repository coverage revision's G10-H1 corpus is now complete; G10-H2 coverage reporting is next, and adapter priority follows the shared corpus findings. Detailed evidence and limits are in the G10-B refinement handoff.

### October 3 language/subproject coverage implementation

G10-H2 implementation and native acceptance are verified on GPT-6.1 Sol with last-confirmed High effort. A project information button and inspector details now explain supported static subsets, inventory-only languages, configuration locations and source-attributed omissions. Generation-bound reports preserve stale/legacy/cache behavior across all shared profiles. The gate passes 571 checks and a separate Debug/signature/native minimum-size check preserves live Shell PID, marker, baseline and unsent input. The required Astra / High+ contract review remains pending; H2 and the public-release milestone are not marked complete. Initial fixture startup timeouts remain an explicitly recorded observation. Production was not replaced or relaunched.

G10-H2 has now completed its user-confirmed GPT-6 Astra / High contract review. The report correctly handles extensionless files, executable Python configuration and versioned Swift manifests, preserves source warnings through analysis limits and enforces client/report bounds. Both actual cache upgrades reuse source analysis. All 580 integrated checks and final-source native keyboard/minimum-size/session-continuity checks pass. CommonJS remains the next shared-corpus adapter candidate; the public indexing/live-map milestone and prior startup-timeout investigation remain separate.

### October 3 Go local package inputs

G10-E2 implementation uses user-declared GPT-6.1 Sol / High, matching its inline recommendation. Literal imports name observed regular local package files within go.mod or explicit go.work use membership. Package declarations and source/target/workspace manifests remain inspectable; ambiguous modules/packages, internal ancestry violations, build/cgo/vendor/test exclusions and unsupported configuration remain explicit. Real pre-Go cache migration retains old evidence and reuses unrelated extraction; new Go inputs are read once. The required user-declared GPT-6 Astra / High resolver review is complete. Module-qualified internal access, legacy build-tag whitespace, vendored workspace roots, requirement versions and invalid string escapes are repaired. Go v2 migrates actual v1 extraction without losing historical pages or unrelated analysis. All 629 checks and the staged build/Current Debug/signature checks pass; production was not relaunched. Detailed evidence and unperformed release/accessibility checks are recorded in the execution guide handoff.


### October 3 Rust local source inputs

G10-E3 is complete for its conventional Cargo roots, file-module declarations, qualified module-prefix uses and literal local path-dependency crate inputs. Implementation used user-declared GPT-6.1 Sol / High; required resolver review used user-declared GPT-6 Astra / High, both matching their inline recommendations. Review repaired unsupported raw aliases, invalid Cargo versions and incomplete ownership walks; rust-v2 migrates the actual initial cache without losing historical pages or unrelated extraction. All 660 checks, eight actual archive upgrades, minimum-size native evidence/coverage/filter checks and Debug/signature verification pass. The reviewed build is staged in build/Current; production was not relaunched. Broader Rust semantics and G12 release acceptance remain separate. See the execution guide handoff for evidence and unperformed checks.


### October 4 Codex lifecycle review

G11-C implementation and required lifecycle review are verified on user-declared GPT-6.1 Sol / High and GPT-6 Astra / High respectively. Review repairs preserve unresolved approvals, bound correlation tracking, clean up capability-probe descendants, reject invalid launches before probes, share the bounded probe deadline and correctly label Codex waiting/ready states. All 688 integrated checks pass with nine actual archives, private native input/attention continuity and separate/staged Debug/signature verification. Installed Codex 0.160.0 discovers all seven invocation hooks as untrusted without executing them; real trust/approval/authenticated flows and additive project-hook coexistence remain unverified. The reviewed build is staged in `build/Current` without launch. Final process checks no longer find the original production PIDs; no command targeted their shutdown/relaunch and the cause is not established. G11-D Git observations are the next separate implementation candidate; the complete live-map/release milestone remains open. Detailed evidence is in the execution-guide review handoff.


### Git observation implementation — October 4, 2026

G11-D implementation is verified on user-declared GPT-6.1 Sol / High. Atlas now journals bounded structured index/worktree state and allowlisted Git command lifecycle metadata for the exact owned ISO workspace, preserving existing tracing and terminal/provider ownership. All 713 integrated checks pass with ten actual archives, private native PID/marker/unsent-input and creation-baseline continuity, and separate Debug/signature verification. Required GPT-6 Astra / High+ correctness review remains pending; Current retains the reviewed G11-C delivery. New Git workspace-card indicators, wider G11-E/F and G12 release acceptance remain separate. Scope, resource limits, evidence and unperformed checks are in the execution-guide handoff.


### Git correctness review — October 4, 2026

G11-D has completed its required user-declared GPT-6 Astra / High review. Five reproduced defects are repaired in trace-configuration preservation, lifetime bounds, repository attribution and filter-sensitive status. All 721 checks pass with ten actual archives, final native ownership/PID/marker/unsent-input/baseline continuity and separate/staged Debug/signature verification. The reviewed Current candidate was not launched. Status requiring a tracked clean/process filter is explicitly unavailable; Git metadata remains a partial observation feed. Next is the separate G11-E integration of Codex/Git observations into workspace cards, followed by G11-F and G12 acceptance. The complete live-map/release milestone remains open; detailed evidence and limitations are in the execution-guide review handoff.


### Workspace observation presentation — October 4, 2026

G11-E Codex/Git integration and its presentation review are complete on user-declared GPT-6 Astra / High. Cards distinguish authoritative session status, observed provider/Git history and changes since the creation commit; the inspector exposes bounded recent observations and missing-history/availability limits. Codex tool metadata never creates file-read/edit badges, and a clean Git file transition never claims a clean worktree. Review corrected tall-card placement without moving source nodes. All 728 integrated checks pass with ten actual archives, two final isolated native demo sessions, real Git commit/filter recovery, unsent-input/PID/baseline continuity and separate/staged Debug/signature checks. Current is staged without launch. Real provider execution, complete accessibility and release acceptance remain partial; G11-F and G12 are next separate tasks. See the execution-guide handoff for evidence and limits.


### G11-F task scope and user flows — October 4, 2026

G11-F implementation and its tagged review are complete for the bounded contract on user-declared GPT-6.1 Sol / High. New tasks accept an explicit project and optional captured areas; node actions prefill ownership, project changes clear prior selections, and requested scope remains distinct from observed reads/edits/changes. Saved drafts and sessions retain scope without a schema bump. Observed Claude/Codex prompts preserve literal instructions and append labeled context; retries match both scope and effective prompt. Keyboard search includes areas, relationships and live/ended agents; terminal, review and focused attention remain reachable.

All 740 integrated checks pass with eleven actual archive upgrades, no migration skips, and four inherited optional ISO ignores. Final native acceptance at 1120×760 uses two private source repositories, two unscoped shells and one labeled demo Claude provider; PID/marker/unsent-input, question handling, history, requested/observed separation, historical unavailable areas and creation baselines are preserved. Current is built and signature-verified without launch. G12 acceptance and its Astra / High+ architectural review remain separate, including installed-provider questions/approvals, VoiceOver and release/distribution evidence. The handoff also records the first-round transient exit alert and harness timing observations; the full milestone is not marked complete.

### October 4 G12 acceptance update

G12's Astra / High architectural review and offline/native checks are recorded in [G12 acceptance](G12_ACCEPTANCE.md). The terminal exit race and stale Live-to-History row labels are repaired; 743 integrated checks pass. Isolated native sessions preserve process identity, terminal state, baseline diffs and layout/group persistence. The 300-area/1,000-edge fixture meets its recorded CPU budgets. The full milestone remains partial: successful installed-provider interaction, complete accessibility and actual display-latency measurements are still required, and distribution readiness is separate. A disposable real-Claude test is prepared but not launched because the execution-guide starter prohibits paid-provider requests without a scoped override.

### October 5 real-provider acceptance update

The authorized installed-Claude task and read-only follow-up completed in a disposable workspace, with real question/permission observations, the exact one-line diff, two finished responses and concurrent shell continuity. It also exposed **G12-CLAUDE-DENIAL-01**: a manually denied read can leave a stale approval status that hides a later question until the turn finishes. That is the next G12 repair; the milestone remains partial. See the [installed-provider evidence](G12_ACCEPTANCE.md#installed-claude-execution--october-5). Both test sessions were stopped; production was untouched.


### October 5 denial-status repair update

G12-CLAUDE-DENIAL-01 is repaired and reviewed offline on user-declared **GPT-6 Astra / High**. The verified Claude 2.1.289 batch hook clears only exactly correlated pending tool requests, preserving concurrent/child approvals and withholding file-success claims. All **748 checks** pass, and a private native demo shows approval → input → response finished with terminal continuity. Separate and Current Debug/signature checks pass; Current was not launched. Installed-Claude denial revalidation is prepared but requires a fresh bounded paid-provider authorization. G12 remains partial, including complete accessibility, actual display latency/peak memory and separate distribution acceptance. See the [repair evidence](G12_ACCEPTANCE.md#denial-status-repair-and-review--october-5).


### October 5 revalidation authentication blocker

The user approved the real-Claude revalidation. Its initial prompt stopped at **Login expired / Please run /login** before any tool call; Atlas correctly showed Provider error and preserved both terminals. Shell identity/marker and clean source/workspaces passed, and both fixture sessions were explicitly stopped. No follow-up ran and no authentication settings changed. The 748-check code/build evidence remains unchanged. Sign Claude back in before resuming the approved acceptance scope; G12 remains partial. See [the attempt record](G12_ACCEPTANCE.md#authorized-revalidation-attempt--expired-login).


### October 5 real denial revalidation passed

After the user signed Claude back in, the authorized task and read-only follow-up passed using actual Claude 2.1.289. A one-time manual denial correctly cleared approval and exposed the next question as Needs input; both responses finished, the exact one-line baseline diff passed, and concurrent shell identity/marker stayed intact. **G12-CLAUDE-DENIAL-01 is closed for the tested contract.** Both fixture sessions stopped and the test app closed; production untouched. No source changed, so the 748-check/build evidence remains current. G12 is still partial pending full accessibility/VoiceOver, display-latency/peak-memory and separate distribution acceptance. See [the completed revalidation](G12_ACCEPTANCE.md#successful-installed-claude-revalidation-after-sign-in--october-5).

### October 5 accessibility and performance update

On user-declared **GPT-6.1 Sol / High**, G12's keyboard sweep found missing terminal accessibility text. A bounded read-only viewport now exposes Unicode output, text ranges and terminal focus while preserving emulator/process ownership. Four regressions, the standard gate and eleven explicit actual-archive replays verify **752 unique checks**; the separate signed native build confirms text, scroll, PID/marker and baseline continuity. Both test builds are closed. The preceding reviewed Debug build's observed app physical high-water is 243.64 MiB; native frame-lifetime p95 is 80.80 ms in a focused-project trace, with repeated hitches retained for investigation. Input-to-presentation/search latency and spoken VoiceOver remain unverified. **Astra / High+ review of this repair/evidence is next**, before updating Current; G12 and distribution readiness remain partial. See [the acceptance details](G12_ACCEPTANCE.md#accessibility-repair-and-native-performance-measurements--october-5).


### October 5 accessibility review completed

User-declared **GPT-6 Astra / High** matched implementation and required review. The review repaired terminal blank-cell text, invisible-cell accessibility exposure and focus release, and hardened the query size bound. **753 integrated checks**, including all eleven actual archived-runtime upgrades, pass. Two isolated native shells retain PIDs/markers, exact scroll and clean creation baselines. The reviewed Current Debug app is rebuilt and signature-verified, **not launched**; fixtures are closed. Native checking also exposed **G12-TERM-CONCEAL-01**: SwiftTerm still draws SGR 8 concealed text despite AX masking. That renderer repair is next. Full manual VoiceOver, correlated input/search latency with hitch diagnosis, and separate distribution acceptance remain open; **G12 stays partial**. See [the completed review](G12_ACCEPTANCE.md#accessibility-review-and-repairs--october-5).


### October 5 conceal-rendering implementation verified

On user-declared **GPT-6.1 Sol / High**, G12-TERM-CONCEAL-01 is repaired and implementation-verified. A documented reversible patch to the same vendored SwiftTerm 1.18.0 library hides concealed glyphs/decorations while preserving backgrounds, columns, cursor and stored emulator data. **756 integrated checks**, all eleven actual migration archives and vendor provenance verification pass. Separate signed native screenshots verify conceal/selection/reveal; two shell PIDs/markers and clean baselines survive navigation. Fixtures are closed. **Astra / High+ review is next** before replacing Current, which remains the preceding reviewed app and was not launched. Native Metal runtime, full VoiceOver, correlated latency/hitch diagnosis and separate distribution acceptance remain unperformed; **G12 stays partial**. See [implementation evidence](G12_ACCEPTANCE.md#conceal-rendering-implementation--october-5).


### October 5 conceal-rendering review passed

User-declared **GPT-6 Astra / High** completed the required review with no blocking findings or implementation changes. **G12-TERM-CONCEAL-01 is closed for Atlas's default macOS renderer.** The upstream snapshot was independently checked against its pinned Git objects; unchanged sources retain the **756-check** full gate, eleven actual migrations and native conceal/selection/reveal/continuity evidence. Current is rebuilt from the reviewed vendor source and signature-verified, **not launched**. Full manual VoiceOver/geometry, correlated native input/search latency with hitch diagnosis, native Metal runtime and separate distribution acceptance remain open; **G12 stays partial**. See [review evidence](G12_ACCEPTANCE.md#conceal-rendering-review-completed--october-5).


### October 5 integration scope

Explicit integration is now scoped as **G13-A** (read-only `merge-tree` preflight bound to exact source/target commits) and **G13-B** (explicit manual merge with compare-and-swap publication, a journaled `integrations` table and crash reconciliation). Only committed session-branch work is merged; uncommitted files are reported as excluded. Integration never stops a session, changes creation baselines, or removes ISO workspaces/branches. Potential overlap remains distinct from an actual conflict. G13-B has open user decisions on merge style, workspace commits and commit hooks. Documentation only; no code changed. See [the task definitions](GRAPH_WORKSPACE_IMPLEMENTATION.md#g13-explicit-integration-and-conflict-checks--october-5-scope).

### October 5 integration preflight implemented

G13-A's read-only merge check is implemented under an explicit user override (Opus 5.5 / High; the tag is Sol High+). An on-request **Check merge** in the Changes tab reports clean, conflicting (with Git conflict kinds), already-merged, no-commit, stale or unavailable results for the session branch's committed work, without changing any ref, index or worktree. Custom merge drivers and filtered content are refused, never run. The full gate passes and a separate Debug build succeeds (not launched). Astra / High+ review, native/visual acceptance and a `stale` race fixture remain open; merging itself (G13-B) is not implemented. See [the handoff](GRAPH_WORKSPACE_IMPLEMENTATION.md#g13-a-implementation-handoff--october-5-2026).
