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
- **A dead runtime** is still detected: an actual exit disconnects, and the
  app's other requests keep their fatal timeouts.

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

REVIEW_PENDING
