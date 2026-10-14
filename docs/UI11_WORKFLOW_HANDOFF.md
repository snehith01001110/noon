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
  merged here. A merged task still removes in one click; an active one keeps
  its existing Stop and Remove alert.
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

REVIEW_PENDING
