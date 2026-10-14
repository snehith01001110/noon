# Atlas agent instructions

## Worktable

[docs/WORKTABLE.md](docs/WORKTABLE.md) tracks the current task, phase, next action and what is waiting on the user. When the user says "keep working", "continue" or similar without further instructions, follow its **How to resume** steps. Update it before ending each chat.

## Systems-map plan — reviewed

Two October 12 plan reviews are delivered. The authoritative plan is
[the execution plan](docs/REPO_SYSTEMS_MAP_EXECUTION_PLAN.md), rewritten by the
[second review](docs/REPO_SYSTEMS_MAP_REVIEW_2.md) as Opus-sized tickets SM00–SM18
with verified ground truth; the [first review](docs/REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md)
and [handoff](docs/CLAUDE_REPO_MAP_REVIEW_HANDOFF.md) are historical context. Do not
repeat either review. SM00 is complete at `2d6b37a`. SM01 (`a7d1305`), SM02
(`4a99614`), SM03 (`a05273e`), SM04 (`55680d9`), SM05 (`6997ced`), SM06.0 (`3f6e583`), SM06.1 (`4265d03`), SM06.2 (`f613a25`), SM06.3 (`b0a8fbe`), SM07 (`86e9341`), SM08 (SM08.1 `d9d4d64`, SM08.2 `a33615d`), SM09 (`07002ad`), SM10.1 (`a453e29`), SM10.2 (`f109062`) SM11 (`62fe9de`), SM12 (`07bb71a`), SM13 (SM13.1 `72d9e2a`, SM13.2 `edbab80`) SM14.1 (`98c2247`), SM14.2 (`2260b94`), SM14.3 (`13d87a9`), SM14.4 (`28f3834`), SM15.1 (`9818b52`), SM16.1 (`fd3ea93`), SM16.2 (`2008ec2`) and SM17 (`MERGE_SM17`) are complete (Checkpoints A, B and C automated work and SM17's measurements; SM15.2 deferred by the user; the user's map acceptance is pending). Continue with the worktable's release queue, then SM18, under the plan's **Claude Opus 5.5 / high** tags
(implementation and fresh independent review; this supersedes the Sol tags for
map work only) and the release-first rules below. The user has answered the
plan's product questions; the map is redesigned in place, the legacy editor is
removed at SM13 after confirmation, and the v1 release waits for Checkpoint C.

## Release-first execution — current user direction

The user selected a **public release with a limited feature set**, initially likely used by friends, and asked to reduce long sessions spent on workflow overhead. The release scope is now settled by eight user answers and recorded in the worktable: Apple Silicon/current macOS plus future compatibility maintenance, Claude Code/Codex, confirmed permanent cleanup of stopped/merged/clean workspaces, and signed/notarized direct download. This section supersedes conflicting older campaign procedures; the older campaign remains historical scope, not a requirement to finish every feature before shipping.

- **Backend ownership:** agents implement backend work and run meaningful automated checks. The user tests the UI and supplies UI tweaks. Do not launch apps for UI acceptance, automate clicks, capture UI screenshots or build/repair GUI testing infrastructure unless the user explicitly reauthorizes it. Record manual acceptance as pending; never invent a pass.
- **Small deliverables:** define one observable result and its completion checks before implementing. Work on one implementation task at a time. Put unrelated discoveries in the backlog unless they threaten data, process ownership, security or the current result.
- **Proportional verification:** run the affected unit/integration suites and a build when applicable. For Git, persistence and process-lifecycle changes, include relevant data-preservation, concurrency and interruption/restart cases. A passing check is reusable for unchanged source/artifacts and equivalent conditions; record that scope. Failures must be resolved or explicitly retained as blockers.
- **One review per implementation change:** keep a fresh independent source review before local integration. Documentation-only updates need link/diff checks, not another build or implementation review. Reviewers inspect the diff and relevant evidence and run targeted probes as needed; they do not automatically duplicate the parent's full suite, rebuild every artifact or repeat unchanged checks. Independent re-execution remains appropriate for a concrete safety concern or unreliable evidence.
- **Full regression at release checkpoints:** run the full backend/CLI regression and required migration checks on the frozen release candidate. Run broader checks earlier only when cross-cutting changes or findings justify them. UI-driven checks stay with the user. Re-run checks invalidated by a repair; do not repeat all gates for documentation, unchanged helper inputs or a narrow unrelated change. This replaces blanket full-suite-per-slice requirements in older handoffs.
- **Bound investigations:** after two attempts at the same tooling/test failure without a new finding, change approach using existing tools or checkpoint the precise blocker and move to independent eligible work. Do not turn a small product fix into a new test framework or audit pipeline. Report when roughly an hour yields no completed fix or concrete new diagnosis; state what consumed the time and the smallest next action. This is a progress control, not permission to conceal failures or abandon required correctness work.
- **Concise evidence:** keep commit, command, exit status, focused results, review and unperformed checks in one handoff. Preserve existing evidence, but do not add recursive evidence hashing, custom promotion tooling or repeated evidence-method reviews unless an identified integrity/safety problem requires them. Use existing build/signature/package commands where they suffice.
- **Finish on main:** after required review, integrate the bounded change locally and update the worktable. Do not let unreviewed work, known data-loss bugs or unverified release claims slip through. No push, publication, production launch or interruption is authorized by this workflow revision.

The standing campaign model override and independent-review delegation apply to the narrowed R1–R5 slices of the existing L01–L11 campaign. The scope interview is complete. Follow the current release queue on continuation; do not restore the old all-features goal. Ask any further genuinely necessary scope questions one at a time.

**October 12 testing override:** the user explicitly requested agents run the
current release checks, including the UI checklist, and move on when a particular
check gets blocked so they can finish it. This authorizes a bounded pass in an
isolated test app with disposable sources; it does not authorize a GUI testing
framework, production interruption or repeated stalled attempts. Record partial
results and specific handoffs in the worktable. This overrides the earlier
user-owned-only UI restriction for the requested checks.

## Original launch campaign — retained authority and historical scope

The user previously authorized autonomous continuation with **"continue"**. That execution authority remains, narrowed to the current R1–R5 release queue in the worktable. The old S0–S4/L01–L11 campaign contract and detailed history are archived in docs/WORKTABLE_CAMPAIGN_ARCHIVE.md. They do not require finishing deferred features or replaying GUI acceptance. Continue eligible approved release tasks without stopping after one ticket or repeatedly asking permission.

- **Model override:** the user selected **GPT-6.1 Sol / High** for campaign execution and explicitly overrode model recommendations. This standing override covers G13B-R15 review, its necessary repairs, L01–L11, their subtickets and all implementation/design/review phases in this campaign across resumed sessions. Do not ask for model/effort confirmation or switch models to satisfy historical tags. Record the declared setup and override; only describe model/effort as observed when session metadata establishes them. The planning session was user-declared Astra; no planning effort was declared.
- **Continuation:** when invoked with "continue", follow the worktable's persistent-goal bootstrap if supported, then inspect, implement, test, review, checkpoint and take the next eligible task. The user asked for this overnight continuation scaffolding; do not start the campaign during the documentation-only setup session.
- **Independent reviews:** for this campaign, delegate required independent reviews to a **fresh subagent with no inherited conversation** that did not implement the change. Use GPT-6.1 Sol / High, supply the frozen commit, task contract, evidence location and repository instructions, and ask it to inspect the source independently. This instruction authorizes review delegation, not multiple implementation agents editing the shared checkout. The parent owns integration and worktable updates; reviewers write only isolated evidence and report findings. If this capability is unavailable, retain the review gate and continue independent eligible tasks.
- **Verification:** preserve existing behavior and verify changes under the release-first policy above. Historical L11/native requirements are subject to the current user-owned UI acceptance and proportional automated checks. Compilation or aggregate test counts alone do not establish acceptance.
- **Boundaries:** work within the Atlas project; use isolated bundles, private app data and disposable fixtures. Normal tools/SDKs may be used. Do not touch other project checkouts, interrupt user sessions, launch production, push or publish. Existing human/credential restrictions remain.

This campaign-specific model override takes precedence over the warning procedure below and historical execution-guide tags for the covered work. Fresh review and acceptance gates remain required. Outside this campaign, the normal model-check procedure applies.

## Autonomy

The user asked (October 9, 2026) that agents work without asking for approval and contact them only when needed. This applies to every session in this repository.

- Do without asking: reading, building, automated backend/CLI testing and probes in disposable repositories with private data, writing evidence and handoffs, updating the worktable, committing finished phases on a task branch, merging a branch into local `main` after its fresh-session review passes, updating `build/Current` after a passing review, and moving on to the next action or eligible task.
- Contact the user only when blocked: the model check below warns (mismatch or unknown model/effort), a product or scope decision belongs to them (for example accepting a finding instead of fixing it), something needs credentials or a human (such as listening to spoken VoiceOver), or the next step is outside these rules.
- Still require the user's explicit instruction: pushing to any remote, launching or relaunching the production app or `build/Current`, stopping or interrupting a user session, and any operation in a real user repository.
- Never ask "should I proceed?" between steps. Report progress briefly and keep going.

## Implementation entry point

Read [the product plan](docs/PLAN.md) and [the graph workspace execution guide](docs/GRAPH_WORKSPACE_IMPLEMENTATION.md) before starting the graph redesign. Use the guide for existing task contracts and source evidence; current priority/dependencies and verification ownership come from the worktable R1–R5 queue and release-first rules above. Work on one implementation task at a time while continuing through the user-authorized campaign.

## Model check before each task

The user requested a warning before proceeding with an implementation item on a model that is not suggested for it. Apply this check before implementation edits, task-specific execution, or a tagged review phase. Reading the code and planning the task may proceed first. Documentation-only edits, including updating these tags, do not require this check.

1. Read the selected task's inline model tags in the execution guide. These are authoritative; the sequence table is a summary. Select the implementation, scoped UI, or review tag that applies to the actual work.
2. Establish the active model and effort only from explicit current-session metadata or the user's current statement. A model list, configuration default, previous assistant claim, or your apparent abilities do not establish the active selection. Do not search private logs, credentials, or unrelated conversations to guess it. If either value is unavailable, mark it unknown.
3. A match requires the suggested model or an explicitly listed alternative and the tagged effort. `high+` accepts `high`, `xhigh` (Extra High), `max`, or `ultra` if supported by that model. Higher effort does not make an unlisted model a match. Display-name capitalization and punctuation may be normalized; different model versions must not be silently equated. A scoped UI allowance applies only to the limited component named in the task, never to the full implementation.
4. On a match, state the task and matched model/effort in one short progress update and proceed. Do not request confirmation for a match.
5. On a mismatch or unknown selection, warn before proceeding and offer switching to the suggested setup or continuing with an explicit override. Pause the affected implementation/review until the user chooses. Use a question tool when available. Link this file and quote the rule: **"On a mismatch or unknown selection, warn before proceeding."** Explain that this check was requested by the user, not that the client rejected the operation.
6. Honor an existing explicit override for its stated task, phase, model, and effort without asking again. A generic earlier "continue" is not an override of a warning that has not yet been shown. Recheck when moving to the next task, entering a differently tagged review phase, broadening a scoped UI change, or receiving evidence that the active model/effort changed. Honor a broader override if the user explicitly grants one.
7. Record the declared/observed model and effort, check result, and any override in the task handoff. Never record an unknown model as verified. Do not change global model settings, relaunch yourself, or spawn another agent just to satisfy a tag.

Example warning:

> G13-B recommends Claude Opus 5.5 at High or above. The current selection is Claude Sonnet 5.5 / High. This task writes to a user's branch and needs careful crash-consistency reasoning. Switch models, or continue with Sonnet for G13-B?

Tagged reviews also expect a fresh session that did not implement the task; say so when the review would run in the implementing session.

For an unknown selection, say "I can't verify the current model/effort" instead of claiming a mismatch. Explain how the user can confirm their selection or override the check. Elapsed time is not an override.

This is an instruction-based warning for agents reading this repository, not a model-picker hook or an enforced client-side check. Start new implementation sessions in this repository; when entering it from another project, explicitly read this file. Tags specify recommendations, not guaranteed model performance.

## Preserve the application foundation

- Navigation, project focus, and inspector changes must never stop or interrupt sessions.
- Preserve ISO workspaces, session identities, creation baselines, provider permissions, and existing runtime ownership.
- Use isolated fixture repositories and separate application data for acceptance work. Do not stop an active user session to test a build.
- Keep sample graphs and provider activity labeled as demos. Production connections require evidence.
- Follow each task's relevant verification checks. Update task status with actual evidence, including unperformed checks; do not mark the full milestone complete because the view renders.
