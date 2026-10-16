# Background subagents and "Response finished"

**Date:** October 16, 2026. **Status:** Claude Code fix integrated, after a
fresh review PASS (`build/BackgroundSubagent/review.md`); Codex is a follow-up (§5).

## 1. The defect

When an Atlas task's agent starts a subagent that keeps working in the
background, Atlas showed **Response finished**, with attention and a
notification, while the subagent was still reading and editing the
workspace.

## 2. Why it happened

- Atlas never reads terminal text. Its session-only plugin forwards Claude
  Code's hooks, and the runtime reduces them to one state per task
  (`ClaudeObserver::reduce`, `Runtime/src/provider.rs`).
- `review`, shown as "Response finished", came from one place: the root
  `Stop` hook. Root means the payload has no `agent_id`.
- Claude Code fires the root `Stop` when the **main** agent finishes its
  reply. With a background subagent, that is the moment the main agent
  says "I'll tell you when it's done". The subagent's own events carry its
  `agent_id`. The reducer used that only to keep approvals apart, so they
  never moved the task back to working.
- When the subagent ends, Claude wakes the main agent. The label then went
  back to Working and ended with a second "Response finished". So the label
  was wrong for exactly as long as the background work ran.

## 3. What a real run shows

A hook probe on installed Claude Code 2.1.301 logged every hook payload of
one task that started a background subagent and replied at once:

```
UserPromptSubmit
PreToolUse Agent / SubagentStart ad385d0b… / PostToolUse Agent
Stop            background_tasks=[{id: ad385d0b…, type: subagent, status: running}]
PreToolUse/PostToolUse (agent_id ad385d0b…) Bash, Monitor, Read
SubagentStop ad385d0b…   (it still lists itself as running)
UserPromptSubmit         (Claude waking the main agent)
Stop            background_tasks=[two shell tasks]
…
Stop            background_tasks=[]
```

- **The root Stop** lists running background work. Claude Code documents
  this field as telling "session is done" apart from "session is paused
  waiting for background work".
- **A woken main agent** starts with a root `UserPromptSubmit`. Its own
  Stop reports what is still running.
- **SubagentStop** still lists the finishing agent as running, so it can't
  mark the end. SubagentStop also fires for Claude's internal agents
  (prompt suggestions, `/btw`).
- **Background shells** appear in the same list.

## 4. The fix (Claude Code)

The result: **a turn that ends while an agent it started is still running
in the background shows Working, with no attention or notification. The
first reply that ends with none left shows Response finished, once.**

- **The forwarder.** On a root `Stop`, `forward_hook` counts the
  `background_tasks` entries of type `subagent` or `workflow` whose status
  is `running` or `pending` (`background_agents`). It sends only that
  count as the packet's `background` field: no ids, descriptions or
  commands. The field is omitted when 0, so ordinary packets keep their
  form. `valid_packet` accepts it only on a root `Stop`.
- **What doesn't count.** Shells, monitors and teammates don't count, so a
  dev server left running never pins a task to Working.
- **The reducer.**
  - A root `Stop` with `background > 0` sets `working`. It settles only the
    root's own requests and keeps background agents' approvals and
    questions, which still win over Working.
  - The next root `UserPromptSubmit` keeps those requests too, because it
    is usually Claude waking the main agent.
  - Without background agents, a prompt clears every request as before,
    including after an interrupt. Until a root Stop reports none left, any
    root prompt keeps background agents' requests, also one typed after an
    interrupted wake turn.
  - A root `Stop` with no background agents gives `review` exactly as
    before. `StopFailure` still wins.
- **Compatibility.** No new hooks are registered. Older Claude Code without
  `background_tasks` sends 0 and keeps the earlier behavior.

**Limits:**
- Hook delivery is best effort. If the main agent is never woken, for
  example because Claude Code exits, the task shows Working until the next
  prompt or the process ends.
- A background agent's stale request could last until the next root Stop
  with nothing in the background. So could overflow attention (256 or more
  pending requests), which the background Stop and prompt don't clear.
- While a turn has failed, events are ignored until the next prompt (as
  before), so a background agent's approval asked then is missed.
- "Response finished" is still not a claim that the task succeeded.

**Plan changes after the probe:** the approved plan proposed registering
SubagentStart and SubagentStop and tracking live children. The probe showed
that SubagentStop can't mark an agent's end, and that the root Stop already
carries the authoritative list. The fix uses that list, adds no hooks, and
leaves out the planned `subagent_started`/`subagent_stopped` activity kinds.

## 5. Codex (follow-up, not done)

- `codex.rs` also sets `review` on the root Stop. Codex's Stop input
  (`StopCommandInput`, rust-v0.162.1) has no background list.
- Codex 0.162.1 does have SubagentStart and SubagentStop hooks with
  `agent_id` and `agent_type`. Pairing them would need:
  - adding both to `EVENTS`, which changes Atlas's hook definitions, so
    the user trusts them once more, and `check_codex_hooks_installed.py`
    expects seven hooks;
  - checking whether a Codex subagent's hooks carry the parent's
    `session_id` or its own thread's, since the observer binds one thread;
  - observing whether Codex subagents outlive the parent's turn at all.
- Until that is done and reviewed, the provider contract records that a
  Codex task may show "Response finished" while a subagent still works.

## 6. Checks

- **Rust:** 365 + 1 tests pass. Five new provider tests cover:
  - counting from the observed payload;
  - wire validity, and the field omitted when 0;
  - Working until the last agent ends, with one and two agents;
  - background requests surviving the Stop and the wake prompt;
  - prompts still clearing without background work, and failure winning.

  Clippy passes with `-D warnings`, and `provider.rs` is formatted.
- **Runtime suite:** 58 pass. The live Claude observer test now covers a
  background subagent, a background shell that doesn't count, and no
  secret text reaching the activity journal.
- **The Resume test's fixture** read the terminal size into a 4-byte buffer
  and failed on Python 3.14. It now uses 8 bytes.
- **Other suites using Claude hooks:** repository identity 17, task scope
  7, task context 5 and workspace ownership 15 pass, each with 1 skip.
- **Logs:** `build/BackgroundSubagent/`.
- **User-owned (pending):** the checklist's "Background subagents" item,
  with a real Claude Code task.
