# R2 — task launch timeout containment: handoff

**Result:** a slow or busy runtime no longer gets stopped by the app, which
would take every running agent with it.
- `session.start`, the session list and terminal polls, terminal input and
  every other control request now time out locally, as inspection, map,
  activity and workspace requests already did (R2 `2d6b37a`).
- Only a runtime that answers nothing for 120 s, or actually exits, is
  disconnected.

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

**Confirmation round 1** (`fd68e35`): both majors are fixed. The same failure
remained through the terminal controls: `session.input` and `session.resize`,
and the merge tracker's `session.integration.status` poll, queued behind a
slow launch and hit their fatal timeouts.

**Now, systematically:**
- **No ordinary request timeout stops the runtime.** Every control-loop
  request except the `hello` handshake times out locally (`local_timeout`).
  The runtime still applies it, in order, and nothing is resent.
- **The only hang detector** is the 120 s watchdog. It covers any unanswered
  control request, not just polls. An actual exit still disconnects at once.
- **Lanes:** inspections, map reads, workspace operations and activity keep
  their own lanes. A handshake that doesn't answer still means a failed
  start.
- **The merge status** is a polled read per request.
- **Callers:** the terminal's input and resize continue past a late reply,
  and the merge tracker keeps tracking.
- **Remembered launch IDs** are dropped once their session appears in a
  snapshot (the reviewer's non-blocking note).

**New test:** typing, resizing, stopping and a merge poll sent during a slow
launch on an in-order runtime all time out locally, and the runtime is still
the same process afterwards.

**After:**
- Core 215, also with the live tests against the real runtime and helper.
- Terminal 25.
- The private Debug build succeeds.

**Confirmation round 2** (`9539d48`): **PASS**, with no remaining majors.

Two of its non-blocking notes were applied after it:
- `shutdown()` closes the connection in a `defer`, so a late shutdown reply
  still ends it.
- The full-bound refusal carries the `pending` code, so polls skip a tick
  instead of treating a busy runtime as dead.

Its third note goes to the backlog: after a long stall, about 32 replies come
back to back through the runtime's 16-slot reply channel, which shuts down
when full. Not reproduced; watch for it if a disconnect follows a stall.

**Integrated:** merge `MERGE_R2L`.
