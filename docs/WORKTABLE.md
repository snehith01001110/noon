# Atlas worktable — release first

This is the authoritative backlog and resume point. It replaces the old all-features campaign queue. [AGENTS.md](../AGENTS.md) defines execution rules; [release status](RELEASE_STATUS.md) separates available behavior from release acceptance. Historical tasks/evidence remain in the [campaign archive](WORKTABLE_CAMPAIGN_ARCHIVE.md), original handoffs and [work log](WORKTABLE_LOG.md). Do not replay their old next actions.

## Confirmed release scope

The sequential scope interview is complete. Target: a public, limited-feature release, likely used by friends first. Release as soon as the required gates below pass; no unsupported readiness percentage or date.

| Decision | User answer / scope |
| --- | --- |
| Audience | Q1 B: public release; unfinished optional features can wait. |
| Cleanup | Q2 B: safe manual cleanup of finished agent workspaces must ship. |
| Providers | Q3 B: officially support Claude Code and Codex. Gemini CLI/OpenCode remain experimental terminal options. |
| Hardware | Q4 A: Apple Silicon only. Intel is deferred. |
| Deletion | Q5 B: permanent workspace deletion after explicit confirmation; no recovery copy. Refuse running agents, unmerged changes and unsaved files. |
| Distribution | Q6 A: signed, notarized direct download. Mac App Store is deferred. |
| Signing access | Q7 A: user reports Apple Developer membership and working signing/notarization on this Mac. Final artifact is not yet verified. |
| macOS | Q8 A + future versions: current Mac baseline, observed `27.0.1` via `sw_vers`; maintain compatibility with future versions as they become available. Older releases are deferred. Future versions are not pre-verified. |
| Responsibilities | Agent owns backend development/builds. October 12 user authorized a bounded agent release/UI test pass, handing blocked checks to them; no GUI test-framework work or production interruption. |

Keep the existing project/task/terminal/diff/merge/map features. The October 12 user request now authorizes a thorough UI revision, including layout, typography, map/keyboard interactions and actionable errors; it supersedes the earlier visual-polish deferral. Add no further diagram analysis or provider features for v1. Fix actual blockers and the user's reported UI defects. Preserve the native app, Rust runtime, ISO, terminal and existing identities/baselines.

## Now

- **Active October 12 UI revision:** user requests proper button margins/hit targets, automatic All Projects framing, intuitive legacy project recovery, blank-map deselection, Escape dismissal, Return submission, and a cohesive native IDE presentation. Observable result: these flows work in a reviewed private build with retained task text and unchanged repository/session ownership. Checks: affected Core/model/identity tests, native composer keyboard probe, app build, bounded private UI pass and fresh independent Sol / High review. Standing campaign override applies; parent model/effort unverified. Publication/notarization stays deferred until this source is accepted.

- **Phase:** R1 cleanup implementation/review is integrated; final source-bound backend checks passed; notarization and manual acceptance remain. The user resumed after pausing; the goal tool still reports `paused` with no agent resume action, so do not claim its status changed or duplicate it.
- **Checkout:** local `main`, reviewed backend source `907484b` includes R1/C2/R2/R3; reviewed mouse-wheel UI fix `e0ff5c9` is integrated. Xcode `atlas → My Mac` / Cmd-R builds this checkout into `build/XcodePlay`. Completed R1 task branch removed; no push, app launch or production interruption.
- **Next action:** user checks physical wheel zoom on current Xcode main; collect UI feedback, then rebuild the signed Release candidate to include reviewed `e0ff5c9` before notarization. Older ZIP lacks the fix. Hand over the observed private GUI session.start timeout to the user for a current-Xcode/disposable-project retry; no successful real provider conversation was accepted. See [UI test handoff](R5_UI_ACCEPTANCE_HANDOFF.md). The docs-refreshed candidate and independent artifact review are complete. Await the saved notarytool Keychain profile name, then submit the rebuilt reviewed candidate. The source-bound R5 gate passed; do not repeat backend tests or rebuild the frozen package for backlog/checklist documentation. Notarize/staple/repackage the rebuilt reviewed candidate once the saved Keychain profile name arrives. Then obtain the user's manual UI/provider/install acceptance. Do not resume old GUI procedures or repeat unchanged slice suites.
- **R1 result:** accepted external-writer boundary A, fixed-manifest permanent file cleanup, durable interruption status and File → Workspace Cleanup control passed fresh combined review at `907484b`. Review found and required an administration/index/operation proof repair; original failure and passing repair probe are preserved. Eight repaired embedded-runtime checks, 159 full Rust runtime tests, private build/signature and earlier scoped Core/ISO controls passed. See [R1 handoff](R1_CLEANUP_HANDOFF.md). User usability acceptance is pending.
- **Integrated repairs:** R2 `820d4d4` / merge `53e1b3a` restores expired relationship evidence; R3 `41809ce` supports current Codex literal-prompt managed terminal fallback. Fresh source reviews passed; real-provider/UI acceptance stays user-owned. Old A22 evidence/branch retained.
- **Artifacts:** prior reviewed signed candidate (predates wheel fix; refresh required before notarization) is `build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`, SHA256 `4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`, frozen artifact source `8944784` / shipping code `907484b`. `package-docs.json` and the final R5 artifact addendum confirm 86-entry extraction, signatures, current bundled docs and unchanged runtime CDHash. Gatekeeper exit 3 / stapler exit 65 remain exact-artifact notarization blockers. Earlier ZIPs remain preserved. Private Debug app is `build/R1Private/Build/Products/Debug/Atlas.app`; `build/Current` remains older accepted A21. Nothing was launched/promoted.
- **Release prep:** draft 0.1.0 release notes are in [the user guide](RELEASE_USER_GUIDE.md); final download/checksum/support details await acceptance and publication instruction. Packaging guidance now points to the already-reviewed frozen candidate. No source change or repeated backend gate was needed.
- **Morning checks:** [short checklist](MORNING_RELEASE_CHECKLIST.md) gives exact fixture folders and prompts. Separate clean Claude/Codex repos with several map groups are prepared under `build/ReleaseAcceptance`; the read-only cleanup repo remains under `build/R1ManualFixtures`. No real provider or app was launched.
- **Mouse-wheel fix:** `e0ff5c9` routes non-precise mouse wheel to cursor-anchored zoom, retaining precise trackpad pan/Command-scroll/pinch. Private build/signature and fresh independent source review PASS; computer-use precise scroll panned at unchanged93%. Physical wheel test belongs to user. Prior Debug app preserved; latest private app includes fix. [Handoff](MOUSE_WHEEL_ZOOM_HANDOFF.md).
- **Agent UI results:** user explicitly authorized running the checks and handing over blocked tests. Bounded private-app pass exercised inactive chat/project removal, full-row click, context menu, scroll over cards, dragging at 93%/47%, zoom, keyboard focus and incomplete-workspace cleanup refusal. Real Claude session.start timed out; restart recovered, failed-chat removal passed. Three focused synthetic backend tests passed. Actual provider/merge/eligible deletion, physical pinch, minimum-window resize and downloaded install remain pending. Own app/runtime closed; [details](R5_UI_ACCEPTANCE_HANDOFF.md).
- **UI follow-up plan:** user requested a quick plan before returning to their laptop. The checklist now orders UI1–UI6: chat/project removal, composer, click/menu targets, map gestures/spacing, narrow-window/keyboard/session continuity, then cleanup clarity. Existing fixes are integrated but manual acceptance is pending. Fix demonstrated functional defects first, then small labels/focus/clipping issues; no speculative redesign or agent UI testing.
- **Housekeeping:** finished R1 task branch removed; reclaimed about 1.1 GiB by deleting only the closed arm64 Debug compiler incremental cache after verifying no build/compiler was running. Source, binaries, workspaces, historical worktrees/evidence and Current preserved. Last observed free space about 1.5 GiB.

## Ordered release backlog

One implementation task at a time. These R IDs are release-sized slices of the existing L01–L11 campaign, retaining its standing user-declared GPT-6.1 Sol / High override and fresh independent source-review requirement. Never record the parent's unobserved model/effort as verified.

| Order | Task / legacy owner | Status | Required result |
| --- | --- | --- | --- |
| R0 | Scope and workflow / L01 | Done | Eight decisions recorded; backend-first execution, user-owned UI testing, deferred list and concrete release gates replace the old queue. |
| R1 | Safe permanent workspace cleanup / L06–L07 | Backend/control reviewed and integrated; user acceptance pending | User can explicitly reclaim an eligible stopped workspace; active, dirty, unmerged, unrelated or changed targets are refused; interruptions never cause unowned deletion. |
| R2 | Close existing backend blockers / L08, L05.C2 | Matching R5 backend gate passed; private GUI launch timeout awaits reproduction/disposition | Integrate the existing A22 recovery repair with current main; preserve session/process ownership and C2 removal semantics. No known reproducible data-loss, wrong-repository, lost-input or core-workflow blocker remains. |
| R3 | Claude Code + Codex release support / L09 | Current CLI contracts/fallback reviewed and integrated; authenticated acceptance pending | Document tested CLI versions; validate task submission, interactive input/approvals, output, stop/exit, changes and isolation. Missing tools/authentication produce actionable results. |
| R4 | Installable public candidate / L10 | Matching signed candidate built; notarization/profile and acceptance pending | Apple Silicon Release artifact, existing signing credentials verified, notarization/stapling and package integrity checked; install/upgrade preserves history and data. |
| R5 | Final verification + user acceptance / L09, L11 | Backend/migration gate passed; notarization and user acceptance pending | One matching final backend regression, migrations, embedded-runtime checks, independent release review and the user's manual UI/real-provider checks; no open release blocker. |
| R6 | Publish the accepted artifact / L10 | Await explicit user release instruction after R5 | Publish the exact accepted download/checksum/release notes only when instructed. A public-release target is not itself permission to push or publish now. |

### R1 — cleanup: three bounded deliverables

1. **R1.1 — settle the mechanism.** Read the current decision and failed-design findings in [L07.A2](L07A2_HANDOFF.md). Reproduce the relevant late-file/configuration/identity races in disposable fixtures. Select the smallest implementation that enforces the chosen refusal policy; do not resurrect the rejected trusted-status-helper proposal merely because its earlier journal slice passed. One focused independent safety review; if a genuine unresolved product tradeoff remains, report it precisely and work on independent release tasks.
2. **R1.2 — implement deletion and interrupted-operation handling.** Bind explicit confirmation to the original workspace, owner and expected Git state; revalidate during the actual operation. Cover live/racing operations, modified/staged/untracked/ignored files, unmerged commits, replacement paths/symlinks, missing paths, permission errors, cancellation, process failure and restart. Preserve source repositories, branches, session identity/history/output and creation baselines. No force-delete fallback, automatic cleanup, branch deletion or deletion based on PID age. Internal recovery records do not imply a user-facing recovery copy or restore feature.
3. **R1.3 — expose a minimal usable control.** Preview/refusal reason → explicit confirmation → truthful result. Workspaces retained after removing a chat/project must still be discoverable for storage cleanup, without bringing back a Removed/deactivated-agents list. Build the UI needed to use the backend; the user tests it. Do not claim space reclaimed until deletion succeeds.

Done means targeted destructive-safety/restart tests and independent review pass, the operation is callable through the app, and user acceptance is recorded. Existing A1 preview and A2.1 journal work stay completed; do not rewrite them without a demonstrated defect.

### R2 — finish repairs, do not restart audits

- Completed source repair: [R2 handoff](R2_EVIDENCE_RECOVERY_HANDOFF.md), frozen `820d4d4`, fresh review `build/R2Review/review.md`, integrated by `53e1b3a`. A22 source was reused without its GUI pipeline. The remaining checks below are candidate obligations, not instructions to repeat the completed transplant.
- Completed A22 transplant: repaired coordinator/inspector source matches frozen `dd981744`; relevant selection/removal/cache/retry regressions and combined source review passed on current C2. Historical 24/33-project UI evidence is retained; new UI acceptance belongs to the user. No Shell34 driver repair or replay is an automatic prerequisite under the new policy.
- Preserve current C2 behavior: removed chats stay out of the UI; only preparing/running/stopping tasks block project removal; stopped history and source/workspace files remain intact; re-add preserves referenced project identity. Correct protocol/support docs as behavior changes.
- Use existing session, PTY, Git, migration and recovery fixtures for affected paths. A newly reproduced safety/core-workflow defect enters this release queue; cosmetic, speculative or unsupported-feature improvements go to the deferred list. Historical unexplained failures remain visible and require disposition if they affect the chosen candidate; do not call them resolved merely because a later run passed.

### R3 — support two providers well

Test existing integration contracts and supported versions, not every historical/provider version. Verify literal prompt delivery, environment/path discovery, working directory, permissions/approval handling, output, stop/exit and session isolation. Atlas must not claim a turn finished means tests passed, infer structured activity from terminal text or change provider permissions silently. Reliable terminal/process fallback is acceptable when structured activity is unavailable and the UI labels it honestly. Do not require new deep telemetry/adapters for launch.

Current implementation: [R3 handoff](R3_CODEX_TERMINAL_HANDOFF.md), reviewed/integrated `41809ce`; installed metadata Claude Code 2.1.296 and Codex 0.162.0. Supported managed Codex terminal mode submits the initial literal prompt without structured activity claims. [Provider contract](PROVIDER_RELEASE_CONTRACT.md) records exact capability/version gates and limitations.

Automated CLI/adapter checks use disposable repositories and synthetic fixtures. The user performs an authenticated real task with each provider as part of R5's manual pass. Missing credentials/billing access is a concrete human dependency, not a reason to start a new automation project.

### R4–R5 — one candidate, honest support

Reuse existing build/package tooling and fixtures. Produce a signed/notarized direct-download Release artifact for Apple Silicon and the current macOS baseline; validate the package and embedded executables. Reviewed R4 settings now make Release arm64/macOS 27.0 and disable injected debugging entitlements; Debug is unchanged. The tested host is 27.0.1. Developer ID signing is verified for the prepared artifact, but notarization is not. Follow the [packaging procedure](RELEASE_PACKAGING.md) and [R4 handoff](R4_RELEASE_HANDOFF.md). The post-R1 build, resource refresh and independent artifact review are complete; use the frozen reviewed ZIP for notarization. Do not claim future-OS acceptance before testing it.

Check package extraction, installation, first launch, provider discovery, upgrade from a preserved copy of prior app data, session/history/baseline retention and recovery from failed setup. Agent checks CLI/data/artifacts; the user performs app/OS UI checks including the downloaded app's launch. Use private fixtures, never change real user repositories as acceptance work. Publish concise install/provider requirements, supported features/limitations, data-retention/cleanup behavior, privacy disclosures based on actual behavior, release notes and a support route.

On the frozen final candidate run the full backend/CLI suite, relevant Terminal/Core/model checks that do not drive the app UI, required hash-verified migration archives, formatting/static checks and embedded-runtime integration. Inventory UI-driven checks separately for the user rather than silently skipping them or running the old blanket UI gate. Reuse one source-bound passing result across parent/reviewer where appropriate; independent review checks evidence and focused safety concerns. Fix candidate failures and re-run affected checks; source changes that invalidate the final full gate require a new matching gate.

## User manual acceptance checklist

Provide one candidate and this short checklist, with disposable cleanup fixtures prepared by the agent:

- Install/open the downloaded app and upgrade a prior installation without losing project/session history.
- Run a real task with Claude Code and with Codex; exercise approval/input, review changes and an explicit merge in a test repository.
- Switch projects/panes while a task runs; confirm terminal interaction survives. Check window close/reopen and explicit stop/quit behavior.
- Remove a chat and a project with only finished chats; removed items stay gone, source files remain, retained workspaces remain available to cleanup.
- Clean an eligible disposable workspace and see disk-space removal; active/dirty/unmerged fixtures refuse without losing files.
- Check the bottom composer, full-row clicks, map panning over cards, dragging, gap compaction and relationship-evidence Retry. Report concrete blockers/tweaks; agents implement them and run affected code checks, user retests UI.

Essential controls must remain usable and keyboard-accessible. Record accessibility limitations honestly; a separate broad accessibility certification/performance research campaign is not required to complete every historical experiment before this release. A reported inability to use a core control is still a launch defect. The user explicitly authorized the October 12 bounded agent test pass, with blocked checks handed over; no GUI test-framework work is authorized.

## Deferred until after release

- Intel, older macOS compatibility, Mac App Store distribution. Future macOS compatibility is ongoing maintenance when versions are available, not an unlimited pre-release test matrix.
- Official Gemini/OpenCode support, more adapters, deeper activity telemetry, automatic provider installation or provider conversation attachment/resumption.
- Further architecture inference/language expansion, another diagram redesign, general docking and unrequested visual polish. Keep the existing map and fix demonstrated launch defects.
- Automatic/background cleanup, bulk cleanup, deleting unmerged/unsaved work, recovery-copy/restore features, branch cleanup, ISO setup/ports or GC.
- Execution after Atlas fully quits, remote execution, automatic task decomposition and verified test-result ingestion.
- Automatic app updating, billing/accounts and a marketing-site build. A usable download/release-notes page is sufficient for distribution.
- GUI automation frameworks, screenshot campaigns, open-ended performance traces, new evidence-sealing systems and promotion-helper projects. Investigate performance only for a demonstrated blocker, with bounded measurements.
- G13 diagnostic-wording/durability enhancements that are not demonstrated safety/correctness blockers. Keep existing merge recovery; do not waive a reproduced unsafe outcome.

## How to resume

1. Read this worktable and AGENTS.md; check branch/status and preserve unrelated edits. Start from current main, not the old A22 checkout. The scope interview is complete.
2. Follow Now: R1 boundary A and reviewed cleanup are integrated, so do not re-ask that settled question or restart its implementation. The matching R5 backend gate and exact artifact review already passed; use the frozen reviewed ZIP and complete R4 notarization when its saved profile name is available, then user-owned manual acceptance. R1–R3 slice tests and R4 settings review are reusable within their recorded scope. Use linked handoffs; this worktable and current user instructions override historical queues and GUI procedures.
3. Work toward one observable result. Run affected automated checks; get a fresh no-history independent source review using the standing Sol / High override before integrating implementation locally. Documentation-only updates use link/diff checks and do not need another build or implementation review.
4. If tooling repeats the same failure twice without a new finding, change approach or checkpoint the precise blocker and continue independent eligible work. Report when roughly an hour yields no completed fix or concrete diagnosis; do not burn the session building a test framework. Preserve failures and safety gates.
5. Commit the finished slice, merge reviewed implementation locally, update Now/status/next action and append one short log entry. Do not push, publish, launch production or interrupt user sessions without explicit instruction. Build/verify a candidate separately from the running Xcode product.
6. A continuation resumes this narrowed release plan, not every legacy L ticket. Keep going through eligible work without routine permission questions. Ask only for a necessary product decision, credential/human dependency or release authorization.

## Persistent-goal bootstrap

The user previously authorized the overnight continuation scaffold. On explicit continuation, inspect the existing goal before creating anything; do not create a duplicate or silently replace an unfinished goal. If no unfinished goal exists and a goal is appropriate to that continuation, use the following narrowed objective without a token budget. The narrowed goal was created on the prior continuation; after the user paused and requested continuation again, the goal tool still reports `paused` and exposes no agent resume action; do not duplicate it or restore the archived all-features objective. Documentation-only scope interviews do not activate a goal. Existing tool-managed paused/status constraints still apply.

> Prepare Atlas's agreed public v1 for release: implement and independently review safe confirmed permanent cleanup, finish existing backend blockers, support Claude Code and Codex on Apple Silicon/current macOS, build and verify the signed/notarized direct-download candidate, pass the final backend/migration checks and obtain the user's manual UI acceptance. Preserve source/session/workspace identity and data safety; no automated UI testing, unrequested feature expansion, production interruption or publication without explicit instruction. Follow R1–R5 in docs/WORKTABLE.md and report concrete progress/blockers. Future macOS support is ongoing maintenance, not a claim of pre-verification.

## Waiting on the user

R1 boundary answer **A** accepted on 2026-10-11: external editors, terminals and other processes using the workspace must stay closed until cleanup finishes. Atlas still refuses active agents, dirty/staged/untracked/ignored files, unmerged work and changed identities. This does not waive mechanism/restart review. [R1.1 findings](R11_CLEANUP_BOUNDARY.md) preserve the demonstrated external-writer limitation.

R4 also needs the name of the existing notarization Keychain profile; do not request passwords or secrets in chat. A valid Developer ID identity was verified, but a metadata-only default-service lookup did not identify a profile and does not prove none exists. The profile-name question has now been asked and is pending. R5 needs user-owned UI/real-provider/install acceptance on the final candidate; R6 requires explicit publication instruction. The eight release-scope decisions remain settled.

## Morning handoff

R1 `907484b` is reviewed/integrated on main, including the required intermediate-parent and administrative/index/operation evidence repairs. Original review failures remain preserved, and the repaired independent probes pass. R2 recovery, R3 provider contracts and R4 Release settings remain integrated. See the handoffs for exact tests, failures and limits; the user-declared Sol / High override applies while parent selection remains unverified.

Current candidate is built/signed/packaged from `907484b`. R5 full Rust159 and Core123 (no skips) passed; 20 historical runtime archives were hash-verified. The Release-runtime Python gate passed: 616 tests across 29 scripts, no skips/failures. ISO249 passed with four opt-in vendor stress cases ignored; four model CLI scripts and one pure Terminal transport check passed. Fresh candidate review confirmed the exact package and archives and found no blocker within backend/source/artifact scope. Evidence is under `build/R5Evidence` and `build/R5Review`; no UI automation/app launch. Public readiness still requires notarization and manual acceptance.

The user has returned; manual acceptance and the notarization profile name remain pending. The notarization profile-name question is pending; the private GUI session.start timeout now needs reproduction/disposition before acceptance. Final notarization/staple, user UI/real-provider/install acceptance and explicit publication instruction remain. Use [the morning checklist](MORNING_RELEASE_CHECKLIST.md); do not create new features or repeat passing gates while waiting. Disposable manual cleanup source repo: `build/R1ManualFixtures/atlas-cleanup-demo` (add it in Atlas; run a read-only task, then use File → Workspace Cleanup after it stops; source README and history must remain). No real user data was removed or modified, no user session interrupted, and no production/Current launch, push or publication occurred. Goal tool still reports paused despite explicit continuation, with no agent resume action; do not duplicate it.
