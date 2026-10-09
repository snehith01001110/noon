# Atlas worktable

The single place that says what we are working on. A new chat reads this and continues without the user pasting instructions. The [execution guide](GRAPH_WORKSPACE_IMPLEMENTATION.md) remains the detailed record of G-series tasks. The launch tickets below track the newly requested production, systems-diagram, UI and ISO work without duplicating those tasks.

## Campaign contract — say "continue" to execute

**Authorized October 9:** the user requested autonomous overnight execution using **GPT-6.1 Sol / High**, with Astra used for this planning session. The earlier full execution prompt is incorporated into these instructions and tickets; no second prompt is needed. The model override is standing across this campaign's tasks, phases and resumed sessions, including reviews and repairs of existing G-series prerequisites. Record it as user-declared/override, not an observed match to historical Opus tags. No model/effort question is needed.

**Outcome:** a thoroughly tested, release-ready native Atlas with understandable evidence-backed systems diagrams, an attractive minimal UI using familiar Mac/IDE conventions, user-controlled pane visibility/sizing/focus and saved layouts, and an Atlas-focused ISO library with safe explicit cleanup. Inspect the full platform and implement the necessary fixes. Aesthetic work, semantics, reliability and release packaging all need evidence; neither a large test count nor a polished screen proves the whole outcome.

**Execution:** complete bounded tickets, run the application in isolation, fix failures, obtain independent reviews, commit completed phases, and continue to the next eligible item without waiting for a new user message. Make routine reversible implementation/design choices autonomously. Keep optional feature expansion below launch requirements. Do not silently accept unresolved risks or claim unavailable human checks passed.

**Scope:** project edits, generated artifacts, fixtures, private test data, scratch checkouts and build outputs stay inside `/Users/nayak/Documents/atlas`. Preserve the existing SwiftUI/AppKit, Rust, SQLite, SwiftTerm and ISO foundation and all user sessions. Normal installed tools/SDKs may be used. Keep temporary artifacts in ignored `build/` directories. Do not push, publish, modify other project checkouts, or launch/stop the production app. The separate ISO checkout is outside scope; maintain the library inside Atlas.

**Current execution state:** campaign active. S0 independent R15 review passed at frozen `ffd01e1` and was locally integrated. L11.A original-code baseline passed; L11.A.1 added coverage and L04 audit/design independently passed. L02 independently reviewed and passed. L03.A independently passed at `f4d1fe7` and locally integrated into main `294ee46`; full844-check gate, signed isolated native/embedded acceptance passed. Current rebuilt/signature verified without launch. L03.B independently passed at `acd26fa`, locally integrated in main `a33e49f`; Current rebuilt/strict signature verified without launch. L05.A independently passed at `c3479a6`, locally integrated main `96e34d8`; Current rebuilt/deep strict signature verified without launch; `build/L05A4Evidence/current-*`. L05.B implementation active.

## Persistent-goal bootstrap

The user's request is to set up continuing overnight work that starts with "continue". On that invocation, explicitly start the following campaign goal with the available native goal tool; this is the campaign's requested continuation mechanism. Do not activate it merely while answering status questions or editing this scaffold.

> Complete Atlas launch campaign S0–S4 and tickets L01–L11 in docs/WORKTABLE.md: implement and independently review the systems diagram, minimal configurable native UI, ISO lifecycle/cleanup and verified production fixes; thoroughly test existing and new behavior; run isolated native acceptance and release/install/upgrade validation. Preserve sessions, identities, baselines and user data, keep project work inside Atlas, and record evidence and the exact next action after each phase. Continue eligible work without routine confirmation using the standing GPT-6.1 Sol / High override. Complete the goal only when every required campaign acceptance gate passes; if remaining work truly requires human input or unavailable access, record it and follow the goal tool's blocked-state rules rather than claiming release readiness.

1. Inspect the thread's existing goal first. Reuse the same active campaign goal; do not replace an unrelated unfinished goal or create duplicates. Honor the tool's lifecycle rules for paused/blocked/budget-limited goals.
2. If no unfinished goal exists, create this goal. No token budget was requested: omit it and respect any existing client/account limits. Record the returned status in **Morning handoff**; a Markdown entry alone is not an active goal.
3. If goal tools are unavailable, say so once and continue useful work in the active turn. Do not invent a scheduler, launch an uncontrolled CLI loop or claim automatic continuation exists.
4. Use the native continuation mechanism across turns. A ticket/sprint handoff is a checkpoint, not a reason to stop an active campaign. Do not mark the goal complete for reaching a time/usage limit or encountering one blocked task; work on independent eligible tickets first.

Goals are thread-scoped, so a new chat must actually activate its own goal. Client interruption, access/usage limits and the availability of the local Mac can stop execution; these files cannot override them. See [official OpenAI Goals documentation](https://developers.openai.com/cookbook/examples/codex/using_goals_in_codex).

## How to resume

When the user says "keep working", "continue", "next" or similar:

1. Read [AGENTS.md](../AGENTS.md), this campaign contract, **Now**, and its named handoff. Inspect the current branch/working tree before editing. Preserve unrelated changes and resume actual progress rather than resetting to the start of a sprint.
2. Apply the standing **GPT-6.1 Sol / High override**, then perform the persistent-goal bootstrap. Do not ask the user to repeat the setup or paste a prompt.
3. Check review independence. A new chat may review work it did not implement; otherwise delegate to a fresh reviewer as instructed in AGENTS.md. Freeze the reviewed commit and identify the reviewer in the handoff. If no reviewer is available, leave the gate pending and take independent work.
4. Do the exact next action, verify it, checkpoint and take the first eligible item in **Sprint board** order. One implementation ticket is active at a time. Blocking data-loss/security/session-interruption defects take priority. Dependency completion means required review also passed. Do not stop simply because an audit, one ticket or a sprint has finished.
5. At each handoff update **Now**, the affected ticket/sprint status, **Waiting on the user**, **Morning handoff**, and one concise log entry for the chat. Preserve the command/evidence needed to resume interrupted work. Final messages during an active goal should summarize progress without claiming the campaign is complete.

## Now

- **Sprint/task:** Priority A12 / L06.B1 persistent repository identity across registration/launch/merge/recovery, ahead of paused L05.B. [model:gpt-6.1-sol] [effort:high], standing user-declared override; parent metadata not independently observed.
- **Phase:** L06.A contract fresh `/root/l06a2_review` PASS at frozen `8bf5aba`, no required design findings; first review4e474ca required R1–R3, all repaired. Source/evidence `docs/ISO_LIFECYCLE_CONTRACT.md`, `docs/L06A_HANDOFF.md`, `build/L06A2ReviewEvidence/`. B UI checkpoint `ea39926` remains isolated/unreviewed, first-run857 gate passed/247 source match but native/review unperformed. L06.B1 implementation next; no code fix claimed yet.
- **State:** L03.B fresh `/root/l03b_review` PASS at `acd26fa`, no open required findings: independent first-run full844 gate, clean native build/strict signature,26 embedded merge fixtures,13 verified archives/no migration skips. Parent signed/native minimum/dense/role/conflict/legacy/live Shell continuity accepted with exact B2/B3 attribution. Standing user-declared GPT-6.1 Sol / High override; parent setup not independently observed.
- **Baseline:** pristine `ffd01e1` copy in `build/L11Evidence/baseline-source`; private native smoke in `build/L11Evidence/native`. 836 original-code checks passed, four inherited opt-in ISO stress ignores, 13 verified archives/no migration skips. Failed runs retained: ISO process-environment race, nested-fixture Git-discovery assumptions, known Codex timing assertion. Native task/terminal/diff/merge/history/continuity passed with owned fixture processes absent after quit. This is the pre-campaign application baseline.
- **Next action:** Integrate reviewed L06.A docs locally, implement bounded A12 binding/legacy registration/worker/supervisor/merge/journal/recovery, protect every Git mutation including post-hook restore/quit. Preserve initial probes and add failure-before/pass-after/compatibility/concurrency checks, full L11, signed isolated native/embedded acceptance and fresh correctness review before main/Current. Resume B only after ownership prerequisite.




## Sprint board / queue

Sprints are ordered deliverables, not promises that all work fits into one night. Finish one coherent implementation slice before starting another; the L11 verification ticket spans every sprint. For every new implementation/review subticket use `[model:gpt-6.1-sol] [effort:high]` under the standing override. Do not rewrite historical evidence as if it used this model.

| Sprint | Status | Ordered work | Exit evidence |
| --- | --- | --- | --- |
| S0 — Reviewed starting point | done | R15 independent review → necessary repairs/re-review → local merge and Current build | Passed review at recorded commit, signature/required checks, Current not launched |
| S1 — Existing app baseline and concrete design | done | L11.A baseline → L01 full-platform audit → L02 systems-diagram design → L04 UI audit/design | Existing-code test results, native before screenshots, reproducible prioritized findings, inspected-area coverage, implementation-ready diagram/UI decisions |
| S2 — Understandable diagram and configurable UI | in progress | L03.A semantics/grouping → L03.B native diagram → L05.A pane controls → L05.B visual/interaction polish; L11.B throughout | Real-data before/after evidence, persistence and session-continuity checks, regressions and independent reviews |
| S3 — ISO lifecycle and explicit cleanup | in progress (priority A12) | L06.A maintained contract → L06.B lifecycle/ownership fixes → L07.A cleanup safety → L07.B native cleanup flow; L11.B throughout | Failure/concurrency/recovery fixtures, retained history/baselines, isolated cleanup acceptance and independent reviews |
| S4 — Release verification | queued | remaining L08 repairs → L09 end-to-end acceptance → L10 release candidate → L11.C final regression on candidate | Actual native/provider/performance/accessibility results, package/install/upgrade evidence, final independent review and explicit release blockers |

**Selection rule:** the earliest eligible unfinished row/slice wins. L08 critical repairs interrupt this order. If a prerequisite or human check blocks a row, record it and take independent work from a later row (for example ISO contract inspection or packaging preparation). Audit/design tickets must produce actionable decisions and flow into implementation; do not spend the run repeatedly replanning. Optional G10-E4–E7/AI grouping stay deferred unless a specific launch need is demonstrated. Existing G-series work/evidence is reused.

## Review and checkpoint loop

1. Before an implementation slice, record its observable change, files/contracts, dependencies and tests. Split broad slices into smaller `Lxx.n` tickets only when needed; preserve the parent acceptance.
2. Implement → targeted tests → required regression gate → isolated native inspection for affected flows → commit/checkpoint. Build tests in a clean task-specific target inside `build/`; do not reuse artifacts across mutated source copies.
3. Use one fresh reviewer at a time for required reviews: GPT-6.1 Sol / High, no inherited conversation, immutable commit and its own disposable checkout/data/target under `build/`. The reviewer reads repository instructions and source, reproduces concerns, runs relevant checks and reports evidence. It does not edit the implementation checkout, merge branches, update Current or drive the GUI concurrently. Record its identity and reviewed commit. This review delegation is explicitly instructed by AGENTS.md for the campaign.
4. Repair reproduced findings in a bounded change, then independently re-review affected behavior. Evidence-backed reviews must not grow into unrelated feature requests. Reopen already-passed checks only when new changes or findings justify it; never hide a failing run behind a retry.
5. The parent records review outcome and tests, merges locally only after the applicable review passes, updates Current when eligible without launching it, and moves to the next slice. Keep work on independent branches if a prerequisite review is pending. Never claim a child that helped implement the change is independent.

## Morning handoff

- **Last checkpoint:** reviewed L05.A source frozen `c3479a6`, locally integrated main `96e34d8`; Current rebuilt/deep strict signature verified without launch. Active contract branch `launch-l06a`; unreviewed B implementation checkpoint `ea39926` on `launch-l05b` paused for A12. S1 branch `launch-s1-baseline`, L02 design independently passed at `67e18c4`; L11.A.1/L04 independently passed at `f3e5e1f`. S0 locally integrated into main `d8fba3b`; Current built from reviewed source, signature/hashes in `build/G13BR15ReviewEvidence/`, never launched.
- **Goal:** native campaign goal **active** in this thread; no token budget requested.
- **Declared execution setup:** GPT-6.1 Sol / High standing override; parent observed model/effort not established by metadata. Reviewers explicitly configured with no inherited conversation. Planning user-declared Astra, effort unknown.
- **Completed tonight:** R15 independent review/local integration/Current rebuild; original-code 836-check baseline and private native task/terminal/diff/merge/history/continuity; initial audit and reviewed diagram contract; concrete native UI/layout audit/design.
- **Verification:** all 13 archive hashes verified, no migration skips, four inherited optional ISO stress ignores. Baseline-summary and behavior-to-test matrix in `build/L11Evidence/`; earlier failures retained. New test-only L11.A.1 original seed passed full 837-check gate; review required a nonempty committed diff fixture, repaired targeted and full grouping18/18 passed independently. Evidence `build/L11A1ReviewEvidence/`, initial finding/failing repair retained. L03.A independently passed at `f4d1fe7` and locally integrated into main `294ee46`; full844-check gate, signed isolated native/embedded acceptance passed. Current rebuilt/signature verified without launch. L03.B independently passed at `acd26fa`, locally integrated in main `a33e49f`; Current rebuilt/strict signature verified without launch. L05.A independently passed at `c3479a6`, locally integrated main `96e34d8`; Current rebuilt/deep strict signature verified without launch; `build/L05A4Evidence/current-*`. L05.B implementation active.
- **Pending reviews/human gates:** L11.A.1/L04 fresh review passed; L03.A source review passed at `f4d1fe7`; B fresh independent review PASS at `acd26fa`, full844/native/embedded checks passed. Spoken VoiceOver, installed authenticated providers, measured native latency and distribution remain unverified. A04/A05 test race/timing investigations retained.
- **Exact next action:** Implement/verify/fresh-review priority L06.B1 under passed8bf5aba contract (registration/worker/supervisor/all merge/journal/recovery identity and legacy compatibility). Preserve B checkpoint ea39926/B1 full857 result, no native/review. Current remains strict signed reviewed A/never launched. Later human/provider/performance/release gates remain.

- **Readiness:** not established; S2/S3 implementation and S4 candidate acceptance remain.

## Launch tickets — October 9, 2026

User-requested scope: thorough production-readiness work, an understandable systems diagram, a polished minimal UI with IDE-style visibility/layout controls, ISO improvements tailored to Atlas, and thorough testing of both existing and newly written code. The campaign contract above is the execution instruction. All L01–L11 implementation/review phases use the standing **GPT-6.1 Sol / High** override; no separate prompt or model declaration is needed.

**Tracking:** statuses are `queued`, `in progress`, `awaiting review`, `blocked`, `done`, or `deferred`. Update the selected ticket and **Now** at each handoff with branch/commit, exact next action, evidence path and unmet checks. Add bounded subtickets for distinct findings; do not collect unrelated repairs in one change. A ticket is done only when its acceptance and required independent review pass. Keep temporary artifacts in ignored `build/<Ticket>Evidence/` and use existing documentation for durable findings. No fixed launch date or readiness percentage is implied.

### L01 — Whole-platform audit and launch definition

- **Status:** in progress; initial triage/release scope independently passed at `67e18c4`; [LAUNCH_AUDIT.md](LAUNCH_AUDIT.md) records full-platform findings and unverified provider/human/distribution areas. Audit remains in progress until findings/checks are reconciled. **Depends on:** none for inspection; preserve the pending R15 review.
- **Work:** inspect the Swift/AppKit UI, Rust runtime/bridge, terminal, providers, ISO, persistence/migrations, indexing, Git writes/recovery, permissions/privacy, dependency maintenance, performance, accessibility and distribution. Reconcile stale status summaries against actual source and evidence. Define a bounded first release and distinguish launch requirements from later enhancements.
- **Acceptance:** a prioritized finding list with concrete reproduction/evidence, impact, affected code, ticket, dependencies and measurable completion checks. Record inspected areas with no findings and unverified areas. Assign known G12/G13 gaps and product decisions explicitly; do not silently accept risk. Set the exact next task. Keep recommendations proportional to demonstrated problems.

### L02 — Systems-diagram meaning and design

- **Status:** done; [SYSTEMS_DIAGRAM_DESIGN.md](SYSTEMS_DIAGRAM_DESIGN.md) independently passed at `67e18c4` by `/root/s1_design_review`; 17/17 fresh grouping regressions, no open required findings. Evidence `build/L02ReviewEvidence/`. **Depends on:** L01 initial triage. **Related:** G10-B/F/H, selected G10-G scope.
- **Work:** trace the complete inventory → grouping → relationship evidence → layout → presentation pipeline. Explain why current boxes lack meaning. Design familiar architecture views showing applications, services, modules, storage and external dependencies only where source/configuration evidence or explicit user declarations support them. Use Atlas and disposable varied-stack fixtures inside this repository.
- **Acceptance:** documented node/edge meanings, labeled relationship direction where established, grouping and drill-down rules, evidence access, unsupported/unknown states, and a concrete native prototype or inspectable design. A user can answer what a box is, what it contains, what connects to it and why. Imports must not be presented as proven runtime calls or data flow. Select the smallest useful implementation and its fixtures; no decorative or guessed connections.

### L03 — Implement the systems diagram

- **Status:** done for the reviewed bounded diagram contract; later integrated performance/provider/release gates remain L09–L11. **Depends on:** reviewed L02; required contract/design reviews before dependent implementation.
- **Slices:** `L03.A` done, independently passed at `f4d1fe7` — grouping/meaning/evidence contracts and fixture-backed runtime changes; `L03.B` done, fresh independent PASS at `acd26fa`, full844/native/embedded checks passed — native labels, hierarchy, routing, selection and drill-down. Each slice has its own relevant tests and review; do not require a whole graph rewrite to deliver a useful improvement.
- **Work:** implement the selected grouping, labels, hierarchy, relationship presentation and navigation using existing indexing and graph infrastructure. Add only the analysis needed to support the agreed meanings; preserve clear source structure versus agent/workspace activity. Keep unsupported repositories useful.
- **Acceptance:** real indexed data explains each visible node/edge; meaningful overview, readable selected-neighbor relationships and file/evidence drill-down work across representative fixtures. Verify cycles, dense/disconnected graphs, mixed stacks, stale/missing evidence, minimum window size, stable layout and concurrent terminal responsiveness. Record before/after native screenshots, regression results and independent correctness review.

### L04 — Complete UI and interaction audit

- **Status:** done for audit/design; independently passed at `f3e5e1f` by fresh `/root/s1_coverage_ui_review`, with future native/release checks explicit; [UI_WORKSPACE_DESIGN.md](UI_WORKSPACE_DESIGN.md) has native observations, prioritized fixes and concrete L05 contract. Evidence `build/L04Evidence/` plus L11 native sweep; minimum geometry/human/provider/failure sweep limitations explicit. **Depends on:** L01 initial triage; coordinate with L02.
- **Work:** run the isolated app and inspect onboarding/project registration, task creation, Projects/Agents navigation, graph, terminal, attention, changes/diffs, merge, history, settings and failure/recovery states. Aim for a polished, attractive, minimal native Mac application using familiar developer and IDE conventions. Review typography, spacing, contrast, hierarchy, empty/loading/error states, discoverability and keyboard access.
- **Acceptance:** prioritized usability findings with screenshots and concrete fixes; an implementation-ready layout/interaction plan. Define resizable/hideable sidebar and inspector, focus/restore actions, useful graph/activity filters, sensible defaults, persisted preferences and Reset Layout. Users can control what they see without losing access to sessions/actions. Specify any further layout flexibility based on demonstrated need; avoid an unnecessary general docking framework.

### L05 — Implement UI polish and configurable workspace

- **Status:** in progress. **Depends on:** L04; coordinate graph presentation with L03.
- **Slices:** `L05.A` done, fresh independent PASS at `c3479a6`, first-run independent857/native/signature/26 embedded plus parent native acceptance passed — pane show/hide/resize/focus/reset and persistence; `L05.B` in progress, checkpointed/paused on `launch-l05b` for priority A12; reviewed A and L03.B dependencies satisfied — visual hierarchy, typography/spacing, empty/error states, navigation and keyboard/accessibility polish. Verify familiar behavior across the entire app, not just the diagram.
- **Work:** implement the UI audit's essential fixes and IDE-style visibility/layout controls. Reduce repeated labels, explanatory clutter and competing controls; keep primary actions discoverable. Persist appropriate workspace preferences and provide an obvious reset. Preserve the native SwiftUI/AppKit foundation.
- **Acceptance:** users can resize/show/hide relevant panes, focus their work, choose diagram detail/filters and restore defaults. Preferences survive relaunch; narrow windows and unusual saved sizes recover gracefully. Native before/after evidence covers core flows, empty/error states, keyboard navigation, accessibility labels and contrast. Changing layout, focus or project never stops sessions, loses terminal input/scroll position or hides attention irretrievably. Independent UI review and relevant checks pass.

### L06 — Make ISO a maintained Atlas-focused library

- **Status:** in progress, prioritized for reproduced A12. **Depends on:** L01; review Git-write/ownership changes independently.
- **Slices:** `L06.A` done, fresh independent `/root/l06a2_review` PASS at `8bf5aba`; [L06A_HANDOFF.md](L06A_HANDOFF.md) — reconcile maintained source, patches/provenance and Atlas/ISO responsibility contract; `L06.B` in progress: B1 priority A12, then broader ownership/reconciliation and A04 setup environment; depends on reviewed A — fix demonstrated lifecycle/ownership/reconciliation gaps with regressions. Preserve code already correct rather than rewriting solely to remove provenance files.
- **Work:** the user owns ISO and reports no other users. Treat `Runtime/vendor/iso-code` as the maintained in-repository library for this work; incorporate existing safety fixes into its supported contract and simplify Atlas integration where justified. Make workspace identity, ownership, creation failure, locking and crash reconciliation explicit, with Atlas owning session lifecycle. Keep licenses and accurate historical provenance. Do not edit or inspect a separate ISO checkout outside Atlas.
- **Acceptance:** one clear in-repository source of truth, documented Atlas/ISO responsibilities and direct library integration. Regressions cover failed creation without deleting unrelated files, corrupt state retention, persistence failures, lock contention versus permanent errors, missing/moved repositories without recreation, concurrent creation and restart reconciliation. Existing workspace/session identities and baselines migrate safely. Setup scripts, ports and attachment remain disabled unless a separately justified task hardens them.

### L07 — Safe explicit cleanup of finished workspaces

- **Status:** queued. **Depends on:** reviewed L06 ownership contract.
- **Slices:** `L07.A` queued — library/runtime cleanup protocol, revalidation and interruption recovery; `L07.B` queued, depends on reviewed A — native preview/confirmation/result flow and history state. The UI may expose cleanup only after the destructive-operation contract passes review.
- **Work:** implement an explicit, reviewable cleanup action in ISO and Atlas. Revalidate workspace/repository identity, live session ownership, dirty/untracked state, unmerged commits and locks immediately before removal; make interrupted cleanup recoverable. Keep historical session identity, output and creation baseline available, with removed workspace state clearly represented.
- **Acceptance:** disposable fixtures prove that active, unrelated, dirty or unmerged work is refused by the safe default path; PID age alone never authorizes removal. Cover concurrent operations, missing/moved paths, symlinks, locked workspaces, dry-run accuracy and interruption/relaunch. Native UI explains exactly what will be removed. No unattended garbage collection or broad force-delete path. Independent destructive-operation review passes before exposure.

### L08 — Fix verified production blockers

- **Status:** in progress for A12, owned by priority L06.B1 to avoid a duplicate implementation ticket. **Depends on:** a concrete L01 or later acceptance finding; urgent blockers outrank feature tickets.
- **Work:** create one bounded `L08.n` subticket per distinct reliability, security, privacy, provider, migration, resource or correctness finding, with reproduction and acceptance. Fold existing G-series repairs into their current task instead of duplicating them. Triage the existing merge-recovery decisions explicitly.
- **Acceptance:** each blocker has a failing-before/passing-after regression where practical, appropriate integration/native evidence and required review. No outstanding launch blocker is hidden behind aggregate test counts. Human/product decisions remain explicit; optional improvements move to the deferred backlog.

### L09 — Integrated native, performance and accessibility acceptance

- **Status:** queued. **Depends on:** relevant implementations L03/L05/L06/L07/L08; baseline checks may start earlier. **Related:** G12, G11 installed-provider gaps, G13 acceptance.
- **Work:** build and actually run isolated Atlas bundles with private data and disposable repositories under Atlas. Exercise project → task → provider/terminal → attention → diff → merge → cleanup, simultaneous sessions, navigation/layout changes, window close/reopen, crash/relaunch, setup failure, output pressure and conflicts. Test supported installed-provider contracts where existing access permits.
- **Acceptance:** record exact builds and versions, screenshots, automated results and manual checks. Set and measure startup/indexing/interaction/memory budgets on representative and dense fixtures; diagnose failed budgets. Verify session/PID continuity and no source-repository changes. Complete keyboard/AX checks; keep spoken VoiceOver and unavailable authenticated provider checks explicitly pending for a human. No test of a demo counts as real-provider evidence.

### L10 — Release build, distribution and final readiness

- **Status:** queued. **Depends on:** L01 release scope; final pass depends on L09 and required independent reviews.
- **Work:** prepare and validate the Release build, declared architectures/macOS support, signing, entitlements, packaging, notarization prerequisites, installation and upgrade/recovery. Publish an accurate support/limitations matrix in existing project docs. Use local isolated installations and data; identify credentials or external release actions that require the user.
- **Acceptance:** tested release artifact with hashes, repeatable build/package procedure, installation/upgrade evidence and explicit signing/notarization status. A final checklist names every remaining blocker, deferred feature and human action; production-ready requires all agreed launch gates to pass. Keep local signing distinct from notarization. Do not publish, push, or launch the production app as an incidental release check.

### L11 — Thorough verification of existing and new code

- **Status:** in progress; required across S1–S4. **Model:** `[model:gpt-6.1-sol] [effort:high]`. **Depends on:** no implementation for baseline; final regression depends on the actual release candidate. This is an explicit user requirement, not optional polish.
- **L11.A — Existing-code baseline (done):** before campaign application edits, inspect the existing suites and run the full `scripts/verify.sh` gate through the current archive-verifying launcher with every required archive enabled. Cover Runtime, vendored ISO, Core, Terminal, compiled app/model checks, graph/index/language corpus, Git/provider integration and actual migration archives. Record exact source/command/toolchain, exit status, passes/failures/skips and artifact identities. Run an isolated native smoke of current project/task/terminal/graph/diff/merge flows. Reuse exact-commit checks from S0 only where equivalent and identify them explicitly. Inventory coverage gaps in previously implemented code, then add targeted behavioral tests for risky untested paths; do not limit the audit to tonight's diff.
- **L11.B — Per-change verification (in progress; repeats for every slice):** link each code change to observable acceptance and its tests. For bug fixes, reproduce the failure before and verify after where practical. For new behavior, cover success, failure, invalid input, persistence/relaunch and relevant concurrency/cancellation paths. Preserve existing behavior with regression coverage. New indexing must test both valid relationships and forbidden false edges; workspace/Git changes must test ownership/data preservation and interrupted operations; UI/layout changes must test saved state, narrow windows, keyboard access and live-session continuity. Inspect native rendered output for every affected visual flow. Use meaningful unit/integration tests; avoid tests that merely restate implementation details.
- **L11.C — Final candidate verification (queued):** run the full integrated suite, formatting, strict lint/static checks and required archive upgrades on the final candidate; verify the built app's embedded runtime with relevant integration fixtures. Repeat changed end-to-end paths against the actual isolated candidate, including concurrent sessions, recovery, graph responsiveness and layout persistence. Independently review coverage of both old and new behavior. Record final commit/build hashes, reproducible commands, representative native evidence and every unmet acceptance item.
- **Failure policy:** classify pre-existing versus introduced failures from evidence; preserve the first failing log. Investigate flakes under the triggering conditions. An isolated retry passing does not erase an unexplained full-suite failure. Do not weaken assertions, delete tests or silently skip coverage to obtain green results. Fixture defects may be corrected with explanation and review. Required unavailable tests remain blocked/unverified; optional stress skips must be named and justified. Stop dependent changes on introduced regressions and repair them.
- **Evidence:** `build/L11Evidence/` holds baseline/final logs and a compact behavior-to-test matrix (area, scenario, existing/new, command, result, evidence, open ticket). Changed-ticket evidence is linked rather than copied. Durable conclusions live here and in the existing relevant acceptance/handoff documents.
- **Done when:** baseline and final coverage are accounted for, all required automated gates pass on the candidate, affected native flows are verified, independent review passes, and no required test is misrepresented as complete. Human/provider checks still awaiting access remain explicit launch blockers in L09/L10; L11's automated completion cannot close them.

## Waiting on the user

- **Spoken VoiceOver** for the merge sheet and outcome needs a person listening (not blocking).
- **Open G13-B decisions** (product choices; not blocking): (a) make `hook_timeout`/`output_capture_failed` crash-durable; (b) accept the 5 s bounded recovery lock (now applies only to `merging` rows); (c) a clearer message for a dangling `atlas-operation.lock` symlink (reported as `repository_missing`; nothing merged).
- **Potential L09/L10 human dependencies:** unavailable provider authentication, spoken accessibility checks, signing/notarization credentials or release authorization. Record an actual blocker when encountered; continue independent local work.

## Standing rules

These come from AGENTS.md, the guide and the user's earlier instructions:

- **Work without asking for approval** (user instruction, October 9, 2026; see AGENTS.md § Autonomy). Contact the user only when blocked on something only they can provide. The campaign's model/effort override is already granted and must not become a startup question.
- **Launch-work scope:** keep project edits, task-created fixtures, private app data, scratch checkouts, build outputs and evidence inside `/Users/nayak/Documents/atlas`. Do not work in other project folders, including the separate ISO repository. Keep generated artifacts in ignored build directories; preserve existing user changes. Installed tools/SDKs may be used normally.

- Never merge in a real user repository, stop or interrupt a user session, or launch or relaunch the production app (`build/Current`, bundle `dev.thenoonlight.atlas`) without the user's explicit request. Isolated test bundles with private data and disposable repositories may be built and launched without asking.
- Don't update `build/Current` until the phase's fresh-session review passes.
- Disposable repositories and private runtime data only. Build any binary you test in a clean `CARGO_TARGET_DIR` in the session scratchpad. Never reuse a target directory across mutated source copies.
- Verify archives against the manifest's SHA-256 before using them (`run_verify.py` does this).
- Record checks actually run, failures included, and checks not run. Never record an unknown model or effort as verified.
- Commit each finished phase on a task branch (for example `g13b-r13`) without asking. After a phase's fresh-session review passes, merge the branch into local `main` (fast-forward when possible) without asking. Never push without the user's instruction.

## Procedures

**Review** (fresh session or campaign-authorized fresh independent subagent):
- Read the implementation handoff and `git diff`/`git show` for the change. Look for write-path, crash-consistency and process-ownership bugs, and confirm PROTOCOL.md matches the behavior.
- Check provenance patches where vendored code changed.
- Reproduce every finding in disposable repositories with probes. Show that it fails on the reviewed runtime, and on the previous runtime where relevant.
- Run the unit tests, the merge integration fixtures with verified archives, fmt and strict Clippy.
- Put evidence in `build/<Task><Phase>ReviewEvidence/`. Add a "fresh-session review handoff" to the guide and update the status row.
- Pass only with no open findings, or with findings the user explicitly accepts.

**Implementation:**
- Fix within the task's scope. Add regressions that fail on the reviewed runtime and pass after.
- Run the full gate: `python3 build/<Evidence>/run_verify.py`, a copy of the latest one together with its `archives.json`.
- Do a separate signed Debug build: `xcodebuild … -derivedDataPath build/<Name> PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.<name> build`, then `codesign --verify --deep --strict`. Don't launch it.
- Run the merge fixtures against that build's embedded runtime.
- Write the implementation handoff and update the status row. The next phase is a fresh-session review.

The above gate/build instructions describe the existing G13-B repair workflow. For launch tickets, use the relevant task's tests and required regression gate; native acceptance explicitly includes launching the isolated test bundle. Do not launch `build/Current` or interrupt user sessions. Keep a reviewed prerequisite pending rather than claiming the implementing session supplied an independent review.

**Update Current** (after a passing review only):
- Build the production identity: `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Current build`, using the default bundle identifier.
- Verify the signature and record the hashes. Don't launch or relaunch it.

## Log

One line per chat, newest last.

- 2026-10-08 — R10–R12 fresh-session review at `afead74`: R10–R12 verified, found R13 (not passed). Same chat then implemented R13: 833-check gate exit 0, signed Debug build `dev.thenoonlight.atlas.g13br13`, 26/26 embedded merge fixtures. Added this worktable and CLAUDE.md. User said to commit: committed on branch `g13b-r13`, not pushed. This chat is not fresh for the R13 review.
- 2026-10-09 — R13 fresh-session review at `7d8d720` (Opus 5.5 / High, match): passed, no findings. 26/26 merge fixtures, 2/2 archive migrations, fmt/Clippy, before/after on `afead74`/`7e7ce7b`, busy-lock probe. Current rebuilt from `7d8d720`, signed, not launched. Evidence `build/G13BR13ReviewEvidence/`. User said to commit to `main` and to stop asking for approval of routine actions: added AGENTS.md § Autonomy and updated the standing rules; committed and fast-forwarded `main` to `g13b-r13`.
- 2026-10-09 — Native acceptance (Opus 5.5 / High): GUI merge, both quit-dialog choices during a running merge and relaunch recovery passed; the real 300 s deadline failed → G13B-R14 (macOS metadata change blocked `reset --merge`). Same chat implemented R14: 835-check gate exit 0, signed build `g13br14`, 26/26 fixtures, GUI deadline now restores. Committed on `g13b-r14`. Not fresh for the R14 review.
- 2026-10-09 — R14 fresh-session review at `a6fa5a8` (Opus 5.5 / High, match): repair verified (regressions fail on `94b19b5`, 121 units, 26/26 merge fixtures with 13 verified archives, fmt/Clippy, Git probes A–D). Found R15 (low: PROTOCOL/detail overstated never-overwrite; staged changes are discarded): not passed. Same chat started R15 on `g13b-r15`; paused at the user's request mid-gate (uncommitted; gate rerun needed). Added `/pause` skill. Not fresh for the R15 review.
- 2026-10-09 — Resumed R15 implementation (Opus 5.5 / High, match). The first gate rerun failed on the known codex timing test under load (passed 5/5 alone, kept); rerun 836 checks, exit 0. Signed `g13br15` build, not launched, 26/26 embedded merge fixtures. Handoff written; committed on `g13b-r15` along with the `/pause` skill. Not fresh for the R15 review.
- 2026-10-09 — Status-only chat: explained current merge-safety review and launch readiness from the worktable, guide and G12 acceptance record. No implementation or tagged review performed; Now, Queue and Waiting on the user remain unchanged. Public release still needs accessibility/performance acceptance and distribution validation.
- 2026-10-09 — ISO explanation only: verified the local Cargo dependency and direct library calls for workspace creation, state and repository locks. No implementation or review; Now, Queue and Waiting on the user remain unchanged.
- 2026-10-09 — User clarified they own ISO, it has no other users, and it can be tailored to Atlas. Recommended consolidating Atlas's safety patches into ISO, explicit Atlas-controlled workspace ownership/recovery, and safe reviewed cleanup; setup/port features remain lower priority. Advisory inspection only, no implementation or tagged review; Now, Queue and Waiting on the user remain unchanged.
- 2026-10-09 — Tracking assessment only: resume is explicit, but the post-R15 queue mixes release acceptance and feature expansion; recommended a launch-prioritized queue and separately scoped ISO tasks. ISO suggestions are recorded above, not scheduled implementation items. No workflow rules changed; Now, Queue and Waiting on the user remain unchanged.
- 2026-10-09 — At the user's request, created L01–L10 with dependencies and acceptance for a full launch audit, systems diagram, thorough UI audit/polish and IDE-style layout controls, Atlas-focused ISO/cleanup, blocker repairs, native acceptance and distribution. Replaced the ambiguous next-task queue with launch priorities; preserved R15 as Now. Drafted a new-session execution prompt with the requested model override. Documentation only; no application code, review or launch performed.
- 2026-10-09 — User requested that a new-session "continue" start the whole overnight campaign, declared GPT-6.1 Sol / High for execution and Astra for planning, and explicitly required thorough testing of existing and new code. Incorporated the prompt as the standing campaign contract; added S0–S4, bounded implementation slices, goal bootstrap, independent reviewer delegation, L11 baseline/per-change/final verification and Morning handoff. Updated AGENTS.md and the guide to honor the campaign override without repeated model questions. Planning effort remains unknown; documentation-only setup, no goal/application/test run activated.

- 2026-10-09 — Campaign activated on continue; native goal active. Fresh `/root/r15_review` GPT-6.1 Sol / High review passed at `ffd01e1`, closing R14/R15 (122 runtime, 41 integration, archives/lint/Git probes). Parent began isolated L11 baseline and native task/terminal/diff/merge smoke; baseline failures retained for investigation. Standing model override honored without repeated confirmation.

- 2026-10-09 — S1: fresh initial audit/L02 design review passed at `67e18c4` (17/17 grouping). Original-code baseline 836 checks; added L11.A.1 corrupt authoritative configuration/history/output/review coverage, targeted pass and 837-check full gate exit 0. L04 private native audit/layout contract ready for review; no app source changed, all owned fixture apps quit. Earlier environment/Git-fixture/timing failures and remaining human/provider/release gates retained.

- 2026-10-09 — Fresh `/root/s1_coverage_ui_review` required nonempty baseline diff coverage; repaired at `f3e5e1f`, independent18/18 grouping and L04 design PASS, no open required findings. S1 design/baseline checkpoint done with later native/human gates explicit; L03.A started under standing GPT-6.1 Sol / High override (not an observed setup match).

- 2026-10-09 — L03.A implemented truthful grouping basis/closed explicit area roles with capability negotiation, canonical ownership, strict downgrade preservation and immutable generation projection. Full844 gate exit0 (13 archives, no migration skips, four optional ISO stress ignores), signed isolated l03a build and26 embedded merge fixtures passed; native role-preserving rename/live-shell unsent-input continuity passed, owned fixture apps quit. Source review pending; evidence `build/L03A2Evidence/`.

- 2026-10-09 — Fresh `/root/l03a_review` PASS at `f4d1fe7`, no open findings:277 suite checks,4 independent runtime probes, separate decoder probe,13 verified archives/no migration skips;264 source files matched parent844 gate. L03.A ready for local integration/Current build without launch; proceeding native B.

- 2026-10-09 — L03.A independently reviewed source integrated into local main `294ee46`; Current rebuild/signature/hashes passed without launch. L03.B implemented native meaning/count/activity separation, explicit guarded role picker, evidence strip and reproduced panned-header repair. Clean signed B3/native/26 embedded merge checks passed; full regression running, review pending. Private Shell identity/input/baseline/layout/source continuity and actual legacy capability UI verified, owned apps quit. First pre-change scratch build and launcher/probe errors retained/excluded.

- 2026-10-09 — Fresh `/root/l03b_review` PASS at `acd26fa`, no required findings: first-run independent844 gate, signed clean native build,26 embedded fixtures,13 verified archives/no migration skips; own processes absent. Diagram slice complete; local integration/Current build without launch then L05.A. Disposable pre-change probe confirms ordinary focus overwrites malformed graph-layout bytes; repair selected under standing override.

- 2026-10-09 — L05.A implemented private bounded pane/filter preferences, resize/AX/keys, retained hide/show selection, transient focus/restore/reset and malformed-layout preservation. Reproduced graph-filter regression retained/repaired with original assertion; first-run final857 gate, strict signed native,26 embedded fixtures and native minimum/default/private persistence/invalid-byte/PID/input/scroll continuity passed. All owned apps/Shell quit; copied-bundle automation duplicate and probe/shutdown races retained/excluded. Fresh review next; standing override honored.

- 2026-10-09 — Fresh `/root/l05a_review` PASS at `c3479a6`, no required findings: independent first-run857 gate, signed native/deep strict signature,26 embedded merge fixtures,13 archives/no migration skips/four optional stress ignores;247 exact source inputs and extra persistence/width probes. Parent native evidence independently inspected/attributed; all owned processes absent. Local integration/Current rebuild without launch then L05.B, including reproduced existing narrow-map controls clipping. Read-only ISO preparation retained under `build/L06AInspection/`.

- 2026-10-09 — L05.A integrated local main `96e34d8`; Current rebuilt/deep strict signature/default identity verified, never launched. B UI checkpoint/full gate started, then read-only ISO probe reproduced A12: same-path replacement repository accepts a launch/creation base from the replacement. Both disposable sources clean and owned runtime exited. Priority ownership contract/repair interrupts B; source/evidence retained.

- 2026-10-09 — L06.A initial4e474ca review independently reproduced R1 stored-root replacement, R2 pre-validation provider probes and R3 same-path-copy merge/recovery, five isolated probes/alias1/1/all own processes exited. Contract repaired39b8a9d/8bf5aba; fresh `/root/l06a2_review` PASS,247/79 exact source/hash/signature proof and no required findings. Code remains unchanged. Priority L06.B1 implements all launch/merge/recovery identity gates before resuming checkpointed B.
