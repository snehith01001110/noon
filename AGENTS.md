# Atlas agent instructions

## Worktable

[docs/WORKTABLE.md](docs/WORKTABLE.md) tracks the current task, phase, next action and what is waiting on the user. When the user says "keep working", "continue" or similar without further instructions, follow its **How to resume** steps. Update it before ending each chat.

## Autonomy

The user asked (October 9, 2026) that agents work without asking for approval and contact them only when needed. This applies to every session in this repository.

- Do without asking: reading, building, testing, probes in disposable repositories, building and launching isolated test bundles with private data, writing evidence and handoffs, updating the worktable, committing finished phases on a task branch, merging a branch into local `main` after its fresh-session review passes, updating `build/Current` after a passing review, and moving on to the next action or eligible task.
- Contact the user only when blocked: the model check below warns (mismatch or unknown model/effort), a product or scope decision belongs to them (for example accepting a finding instead of fixing it), something needs credentials or a human (such as listening to spoken VoiceOver), or the next step is outside these rules.
- Still require the user's explicit instruction: pushing to any remote, launching or relaunching the production app or `build/Current`, stopping or interrupting a user session, and any operation in a real user repository.
- Never ask "should I proceed?" between steps. Report progress briefly and keep going.

## Implementation entry point

Read [the product plan](docs/PLAN.md) and [the graph workspace execution guide](docs/GRAPH_WORKSPACE_IMPLEMENTATION.md) before starting the graph redesign. Use the task IDs G01–G12, their dependencies, and their acceptance checks. Work on one task at a time unless the user explicitly requests a broader scope.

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
