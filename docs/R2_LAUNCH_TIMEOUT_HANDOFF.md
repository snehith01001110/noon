# R2 — task launch timeout containment: handoff

**Result:** a slow task launch no longer stops the runtime, which would take
every running agent with it. `session.start` now times out locally, as
inspection, map, activity and workspace requests already did (R2 `2d6b37a`).

- **The timeout message:** "Starting the task is taking longer than
  expected. It will appear in Agents when ready; terminal controls remain
  available."
- **Its wire slot** is kept until the late reply arrives. There is no retry.
- **Duplicates:** a second launch of the same draft (or session) is refused
  while the first is pending ("This task is still starting…"), so a repeated
  click cannot start a second agent.
- **Bounds:** at most two launches are pending at once. A launch counts
  toward the client's 32-request bound.
- **A dead runtime** is still detected: an actual exit disconnects at once,
  and a hung runtime disconnects after 120 s without answering a poll.

## Diagnosis of the October 12 GUI timeout (bounded)

- **The original failure:** `session.start` timed out after the client's
  15 s. The client then terminated the runtime, which stored "Interrupted
  system call" on the session being prepared.
- **On current main**, measured through a private release runtime with a
  disposable repository, with a map refresh queued:
  - `session.start` replies in about 95 ms;
  - workspace preparation finishes in about 0.85 s;
  - the runtime's request does no slow work before replying (validation, a
    durable record, then workspace creation in a child process).
- **The original cause is not established.** A control loop blocked by
  then-synchronous work is the likely explanation; map analysis has since
  moved off the loop (SM04/SM05). The user's real GUI launch remains the
  acceptance check.

## Checks

- Core 211, including the new `LaunchTransportTests`: local timeout,
  deduplication by draft, the two-launch bound, late-reply release, invalid
  deadlines, and an actual exit still disconnecting.
- A private Debug build (`build/SM17/DerivedData`) succeeds.
- The runtime is unchanged.

## Review

One light fresh review of `67d51f0` found the client bookkeeping correct and
two majors, both repaired:

1. **The 1 s snapshot poll still stopped the runtime.** The runtime answers
   one request at a time, so a late launch meant the next `snapshot` poll (and
   each open terminal's 100 ms `session.output` poll) hit its fatal timeout
   about a second later.
   - **Now:** `snapshot` and per-session `session.output` are polled reads,
     with a local timeout (`local_timeout`).
   - A new poll of the same key is refused (`pending`) only while a timed-out
     one still awaits its late reply, so polls cannot pile up.
   - The store's poll loop, `perform`'s refresh and the terminal's output loop
     treat these as "not answered yet": they skip a tick instead of declaring
     the runtime dead or the terminal failed.
   - **The watchdog:** a poll unanswered for 120 s (`unresponsiveAfter`) means
     the runtime has hung. Only then does the client disconnect, with that
     reason. An actual exit still disconnects at once.
2. **"Run with Claude" could still start a second agent,** because each click
   minted new draft and session IDs.
   - **Now:** `runClaudeTask` keeps the IDs per submission (project, prompt,
     scope, context) until it starts or definitively fails. A repeat while it
     is pending is refused by the client. After the late reply, the runtime
     returns the existing session, so a retry opens it.
3. **The non-blocking note:** a launch error that arrives after the local
   timeout is now reported ("The task couldn’t start: …"), and the timeout
   message says Atlas will explain if the task can't start.

**New tests,** against a fake runtime that answers strictly in order:
- a slow launch with polls queued behind it stays connected;
- a repeat poll is refused;
- an unanswered poll past the watchdog disconnects;
- a late launch error is reported.

**After:** Core 214; Terminal 25; the private Debug build succeeds.

CONFIRMATION_PENDING
