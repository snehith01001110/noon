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
| Responsibilities | Agent owns backend development, builds and automated checks. User owns UI testing and supplies UI tweaks. No agent-run UI automation, screenshot acceptance or GUI test-tool development. |

Keep the existing project/task/terminal/diff/merge/map features. Add no further diagram analysis, provider features or broad visual redesign for v1. Fix actual blockers and the user's reported UI defects. Preserve the native app, Rust runtime, ISO, terminal and existing identities/baselines.

## Now

- **Phase:** release backlog revised; implementation has not resumed during the interview.
- **Checkout:** local `main`; latest application source is reviewed C2 `277949b`, integrated before these documentation updates. Xcode `atlas → My Mac` builds the checked-out source into `build/XcodePlay`. No push, app launch or production interruption.
- **Next implementation action:** on explicit continuation, start **R1.1** from current main on a task branch: resolve the known cleanup deletion hazards with the smallest safe mechanism and disposable regression fixtures. Reuse the existing ownership/preview/journal code. Do not start another UI driver or resume the old Shell34 procedure.
- **Main open risk:** permanent cleanup is required, but the old effectful deletion design did not pass review. Q5 settles the product policy, not the mechanism's safety findings. Stop-only/merged-only/clean-only eligibility must be enforced at the actual operation, not inferred from an old preview.
- **Existing unfinished change:** A22 expired-evidence recovery remains unmerged on `launch-l08a22-evidence-recovery`. Its source/model and extensive historical automated checks passed; final integration is R2. Preserve its evidence and bring the product repair onto current main without reverting C2 or this release policy.
- **Artifacts:** `build/Current` is older accepted A21, not the new release candidate. C2's private signed Debug app is `build/L05C1Private/`. Final public candidate will be created under R4/R5.

## Ordered release backlog

One implementation task at a time. These R IDs are release-sized slices of the existing L01–L11 campaign, retaining its standing user-declared GPT-6.1 Sol / High override and fresh independent source-review requirement. Never record the parent's unobserved model/effort as verified.

| Order | Task / legacy owner | Status | Required result |
| --- | --- | --- | --- |
| R0 | Scope and workflow / L01 | Done | Eight decisions recorded; backend-first execution, user-owned UI testing, deferred list and concrete release gates replace the old queue. |
| R1 | Safe permanent workspace cleanup / L06–L07 | Queued — next, largest implementation risk | User can explicitly reclaim an eligible stopped workspace; active, dirty, unmerged, unrelated or changed targets are refused; interruptions never cause unowned deletion. |
| R2 | Close existing backend blockers / L08, L05.C2 | Queued | Integrate the existing A22 recovery repair with current main; preserve session/process ownership and C2 removal semantics. No known reproducible data-loss, wrong-repository, lost-input or core-workflow blocker remains. |
| R3 | Claude Code + Codex release support / L09 | Queued | Document tested CLI versions; validate task submission, interactive input/approvals, output, stop/exit, changes and isolation. Missing tools/authentication produce actionable results. |
| R4 | Installable public candidate / L10 | Queued; preparations may proceed if R1–R3 are blocked | Apple Silicon Release artifact, existing signing credentials verified, notarization/stapling and package integrity checked; install/upgrade preserves history and data. |
| R5 | Final verification + user acceptance / L09, L11 | Queued; requires R1–R4 candidate | One matching final backend regression, migrations, embedded-runtime checks, independent release review and the user's manual UI/real-provider checks; no open release blocker. |
| R6 | Publish the accepted artifact / L10 | Await explicit user release instruction after R5 | Publish the exact accepted download/checksum/release notes only when instructed. A public-release target is not itself permission to push or publish now. |

### R1 — cleanup: three bounded deliverables

1. **R1.1 — settle the mechanism.** Read the current decision and failed-design findings in [L07.A2](L07A2_HANDOFF.md). Reproduce the relevant late-file/configuration/identity races in disposable fixtures. Select the smallest implementation that enforces the chosen refusal policy; do not resurrect the rejected trusted-status-helper proposal merely because its earlier journal slice passed. One focused independent safety review; if a genuine unresolved product tradeoff remains, report it precisely and work on independent release tasks.
2. **R1.2 — implement deletion and interrupted-operation handling.** Bind explicit confirmation to the original workspace, owner and expected Git state; revalidate during the actual operation. Cover live/racing operations, modified/staged/untracked/ignored files, unmerged commits, replacement paths/symlinks, missing paths, permission errors, cancellation, process failure and restart. Preserve source repositories, branches, session identity/history/output and creation baselines. No force-delete fallback, automatic cleanup, branch deletion or deletion based on PID age. Internal recovery records do not imply a user-facing recovery copy or restore feature.
3. **R1.3 — expose a minimal usable control.** Preview/refusal reason → explicit confirmation → truthful result. Workspaces retained after removing a chat/project must still be discoverable for storage cleanup, without bringing back a Removed/deactivated-agents list. Build the UI needed to use the backend; the user tests it. Do not claim space reclaimed until deletion succeeds.

Done means targeted destructive-safety/restart tests and independent review pass, the operation is callable through the app, and user acceptance is recorded. Existing A1 preview and A2.1 journal work stay completed; do not rewrite them without a demonstrated defect.

### R2 — finish repairs, do not restart audits

- Reuse A22 frozen `dd981744` and its repaired coordinator/inspector tests. Integrate with current main on a task branch and review the actual combined diff. Relevant selection/removal/cache/retry regressions must pass. Historical 24/33-project UI evidence is retained; new UI acceptance belongs to the user. No Shell34 driver repair or replay is an automatic prerequisite under the new policy.
- Preserve current C2 behavior: removed chats stay out of the UI; only preparing/running/stopping tasks block project removal; stopped history and source/workspace files remain intact; re-add preserves referenced project identity. Correct protocol/support docs as behavior changes.
- Use existing session, PTY, Git, migration and recovery fixtures for affected paths. A newly reproduced safety/core-workflow defect enters this release queue; cosmetic, speculative or unsupported-feature improvements go to the deferred list. Historical unexplained failures remain visible and require disposition if they affect the chosen candidate; do not call them resolved merely because a later run passed.

### R3 — support two providers well

Test existing integration contracts and supported versions, not every historical/provider version. Verify literal prompt delivery, environment/path discovery, working directory, permissions/approval handling, output, stop/exit and session isolation. Atlas must not claim a turn finished means tests passed, infer structured activity from terminal text or change provider permissions silently. Reliable terminal/process fallback is acceptable when structured activity is unavailable and the UI labels it honestly. Do not require new deep telemetry/adapters for launch.

Automated CLI/adapter checks use disposable repositories and synthetic fixtures. The user performs an authenticated real task with each provider as part of R5's manual pass. Missing credentials/billing access is a concrete human dependency, not a reason to start a new automation project.

### R4–R5 — one candidate, honest support

Reuse existing build/package tooling and fixtures. Produce a signed/notarized direct-download Release artifact for Apple Silicon and the current macOS baseline; validate the package and embedded executables. Existing deployment settings still say macOS 14 and development signing is ad hoc: neither proves the new public support/signing contract. Align final metadata/documentation and record the tested version; do not claim future-OS acceptance before testing it.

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

Essential controls must remain usable and keyboard-accessible. Record accessibility limitations honestly; a separate broad accessibility certification/performance research campaign is not required to complete every historical experiment before this release. A reported inability to use a core control is still a launch defect. No automated UI testing unless the user explicitly changes that instruction.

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
2. Follow the next eligible R task, beginning R1.1. Use its linked handoff for facts and source-specific evidence; this worktable and the current user instruction override historical queues and GUI procedures.
3. Work toward one observable result. Run affected automated checks; get a fresh no-history independent source review using the standing Sol / High override before integrating implementation locally. Documentation-only updates use link/diff checks and do not need another build or implementation review.
4. If tooling repeats the same failure twice without a new finding, change approach or checkpoint the precise blocker and continue independent eligible work. Report when roughly an hour yields no completed fix or concrete diagnosis; do not burn the session building a test framework. Preserve failures and safety gates.
5. Commit the finished slice, merge reviewed implementation locally, update Now/status/next action and append one short log entry. Do not push, publish, launch production or interrupt user sessions without explicit instruction. Build/verify a candidate separately from the running Xcode product.
6. A continuation resumes this narrowed release plan, not every legacy L ticket. Keep going through eligible work without routine permission questions. Ask only for a necessary product decision, credential/human dependency or release authorization.

## Persistent-goal bootstrap

The user previously authorized the overnight continuation scaffold. On explicit continuation, inspect the existing goal before creating anything; do not create a duplicate or silently replace an unfinished goal. If no unfinished goal exists and a goal is appropriate to that continuation, use the following narrowed objective without a token budget. Do not activate a goal during this planning-only turn, and do not restore the archived all-features objective. Existing tool-managed paused/status constraints still apply.

> Prepare Atlas's agreed public v1 for release: implement and independently review safe confirmed permanent cleanup, finish existing backend blockers, support Claude Code and Codex on Apple Silicon/current macOS, build and verify the signed/notarized direct-download candidate, pass the final backend/migration checks and obtain the user's manual UI acceptance. Preserve source/session/workspace identity and data safety; no automated UI testing, unrequested feature expansion, production interruption or publication without explicit instruction. Follow R1–R5 in docs/WORKTABLE.md and report concrete progress/blockers. Future macOS support is ongoing maintenance, not a claim of pre-verification.

## Waiting on the user

No further scope answer is required to create this backlog. Signing setup is reported available; access is checked when R4 needs it, without requesting secrets in chat. R5 needs the user's manual UI/real-provider/install acceptance. R6 needs an explicit publication instruction. Only a newly demonstrated unavoidable cleanup tradeoff should reopen its product decision.

## Morning handoff

Backlog revision complete; no backend implementation, tests, credential inspection, app launch or release upload in this planning turn. Host OS observed as 27.0.1; existing public artifact is not release-ready. Next authorized implementation on continuation: R1.1. C2 is on main; A22 and historical evidence remain preserved. Goal was not created or resumed. Historical completed slices and detailed failures remain in the archive/handoffs; they are not new work merely because their old text says pending.
