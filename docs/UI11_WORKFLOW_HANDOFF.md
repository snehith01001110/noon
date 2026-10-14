# UI11 — workflow safety and guidance: handoff

From a fresh end-to-end UI audit (findings 1, 2, 8, 13 and 14).

**Result:** a task's work can't be lost to a stray click, and a merge that
can't go ahead says what to do.

- **Uncommitted work:** when a merge check finds no commits, or excludes
  uncommitted files, it now says "Only committed work can be merged. Ask the
  agent in its terminal to commit its changes, then click Check Again."
  Agents often leave their work uncommitted, and Atlas has no commit action.
- **Removing a finished task:** removing a task whose work hasn't been
  merged into a target now asks first. The task can't be reopened in Atlas,
  and its unmerged changes stay on disk but can no longer be reviewed or
  merged here. A task merged into a target (by Atlas, in any run) still removes in one
  click; an active one keeps its existing Stop and Remove alert.
- **Stop Task…:** asks first ("…its conversation can’t be continued. Its
  workspace and changes are kept."), like Quit and Stop and Remove.
- **The composer after More Options…:** when New Task starts the composer's
  own prompt, the composer clears, so Return can't start the same task again.
  `AtlasStore.startedTask` signals each start.
- **Custom executable:** choosing it in the draft launch sheet clears the
  previous agent's path and opens Advanced, so it can't silently run that
  agent.

## Checks

The private Debug build succeeds.

## User checks (pending)

- Remove a finished, unmerged task (it asks) and a merged one (it doesn't).
- Stop Task… asks first.
- A merge check on uncommitted work shows the commit guidance.
- Start a composer prompt through More Options…, and the composer clears.

## Review

One light fresh review of `928c271` found 1 major, repaired at the stack's
tip (after UI13).

- **The major:** the commit guidance always said to ask the agent, but every
  stopped task's agent is gone, and every task from an earlier run is
  stopped.
  - **Now:** a running task says "Ask the agent in its terminal to commit…".
    A stopped one says "Commit the changes in the task’s workspace (task
    actions → Open Workspace), then click Check Again." The help guide says
    the same.
- **Minor findings, also fixed:**
  - no commit guidance on unavailable results (such as a detached checkout);
  - Stop Task… checks connection and busy state before its alert, so a
    confirmed stop is never silently dropped;
  - "Remove Task…" has its ellipsis, since it may ask;
  - choosing a provider again after Custom closes Advanced.
- **Confirmed fine:**
  - `integratedTargets` is rebuilt from every snapshot's merge journal, so
    tasks merged in an earlier run don't ask. Tasks merged outside Atlas do
    ask, which is conservative.
  - There is no other unconfirmed Stop.
  - `startedTask` can't clear a prompt that wasn't started.

**After:** the private Debug build succeeds.

**Confirmation round 1** (`7afebce`): the original major and all four minors
are fixed. It found one regression from the Custom repair: closing Advanced
on an agent choice could hide custom arguments that are still sent.
- **Now:** choosing an agent resets its arguments to the defaults (`[]`) as
  well, so what is sent is what is shown.

**Confirmation round 2** (`1bb08ba`): **PASS**, with no majors remaining.

**Integrated:** merge `MERGE_UI_AUDIT`.
