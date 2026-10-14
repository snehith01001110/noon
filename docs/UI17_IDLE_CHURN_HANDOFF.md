# UI17 — no redraws when nothing changed; a lazy file list

A third audit (October 14) measured the UI at realistic scale: 15 projects,
300 tasks and a task with 2,000 changed files. Two majors stacked:
- the whole window redrew about 7 times a second while idle;
- on each redraw, a narrow Changes tab rebuilt a menu of every changed file
  (69 ms at 2,000 files).

This change fixes both, and one smaller per-redraw cost.

## Result

- **Only real changes are published.** These parent models forward every
  child change to the whole window, and they no longer write values that
  didn't change:
  - **Every second:** the store's refresh assigns projects, drafts,
    `projectsLoaded`, folder confirmations and merge targets only when they
    differ. `TaskDraft` is now `Equatable`.
  - **Every 500 ms:** the activity poll applies the page to a copy and
    publishes the timeline (and rebuilds its targets) only when it changed.
    `ActivityTimeline` is now `Equatable`. `activityError` is written only
    when it changes.
  - **Every 3 s per task:** the changes and diff reads publish nothing when
    the files and commits are the same, whenever observed
    (`WorkspaceChanges.sameContent`, `FileDiff.sameContent`). A failure
    message that repeats is not republished. After a merge check newer than
    the stored observation, an unchanged read still publishes once. A branch
    that moved and came back between polls therefore still shows as moved,
    because `sourceMoved` needs an observation newer than the check.
- **The Changes tab:**
  - when the inspector is narrow (the default 440 pt), the file menu is
    replaced by the same lazy list used when wide, about 160 pt tall above
    the preview;
  - list rows have VoiceOver labels and a selected trait.
- **Drafts in the Tasks list:** the check of which drafts have already
  started is computed once per redraw (`WorkspaceQueries.launchedDraftIDs`).
  Before, every draft was checked against every task.

## Checks

- Core 226, including the new same-content test.
- The inspection-coordinator, session-inspector, graph-shell,
  layout-workspace and map-controller harnesses pass.
- The private Debug build succeeds.

## Not in this change

- UI18: the leftover graph and membership polling and the attribution
  rebuilds.
- UI19: decoding off the main actor, pausing while no window is visible,
  terminal scrollback.

## User-owned checks (pending)

- With a running task, the window stays smooth while typing.
- A narrow Changes tab shows a scrollable list of files above the preview.

## Review

One light fresh review of `391f9dc`: **PASS**, with no blockers or majors.

**Its one-line minor, applied at the stack's tip:**
- **The case:** a branch that moved and returned to the same commit within
  one poll kept the older observation. The merge check could then show
  Merge… for the commit the branch left. The runtime would still refuse that
  merge (`source_moved`).
- **Now:** an unchanged read publishes once after a newer check.

**For the user check:** the narrow file list is navigated like the wide one,
by clicking, or by Tab and Space with Full Keyboard Access. The old menu's
arrow keys are gone.

**Integrated:** merge `MERGE_UI17_19`.
