# SM13.1 — refresh on change: handoff

**Result:** the map refreshes after repository changes without user action.
The app reads a project's map only when its job status changes, with no
fixed-interval map polling against current runtimes.

SM13 is split in two reviewed slices. This one is refresh on change. SM13.2
covers legacy removal (confirmed by the user on October 13), upgrade safety and
the determinism checks.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's
Opus 5.5 / high+ tag.

## Runtime

- **Watcher.** `Runtime/src/architecture/watch.rs` starts with a project's first
  refresh. It is a native watcher on the worktree and Git directory. When the
  project is removed, the watcher is dropped off the control loop.
- **Hints.**
  - Any worktree path is a hint, except Git internals and paths under
    directories the last run found ignored.
  - The worker lists those directories with `git ls-files --others --ignored
    --exclude-standard --directory` and repository-local rules only. That is at
    most 256 directories and 3 KiB; they are reported on the structure status
    line and never published or fingerprinted.
  - In the Git directory, HEAD, `index`, `config`, `packed-refs` and refs count.
    That includes a linked worktree's.
  - New source directories count immediately. A new ignored directory causes at
    most one run before it is known.
- **Scheduling.**
  - `Jobs::tick` refreshes a project 150 ms after its last hint, or 1 s into a
    burst. Hint-driven runs of a project start at most every 5 s, and every
    60 s after a failed run.
  - Reconciliation runs every 300 s, or every 60 s when the watcher could not
    start or lost events.
  - A run's start clears the hints it covers. Hints never bypass the single
    worker slot or the queue.
- **Status.** `activity.read` replies carry `architecture: {<project>:
  {generation, state}}` for every mapped project.

### Deviation from G12

G12 describes the graph index's pull-only watcher, with a forced re-read every
60 s. A map run is a whole worker process. Reconciling every project's map every
60 s would keep the one worker slot busy with several projects open. So the
interval is 300 s with a working watcher, and G12's 60 s applies once events are
lost.

## App

- `ActivityPage.architecture` is decoded when present.
- `InspectionCoordinator.adoptArchitectureStatuses` reads each map whose status
  changed (a run started, finished or failed) once, at selected priority for the
  focused project. A read the full queue refuses is retried on the next page.
- Interval reads remain only in three cases: without statuses (an older runtime,
  or after a failed activity read), for a map not yet read, and for a map whose
  last read failed.

## Checks

- Rust 248 (the new watcher test included); clippy clean. After the last
  `jobs.rs` follow-ups (hints cleared at run start; failure pacing), Rust,
  clippy, the live refresh suite (three times) and the worker suite were
  rerun and pass.
- The new live suite `scripts/test_architecture_refresh.py`, run three times
  in a row (debug interval overrides):
  - an edit, a new untracked source directory and a commit each refresh the map
    with no request;
  - churn in an ignored directory never starts a run;
  - reconciliation runs without changes;
  - removal drops the project's status and stops refreshes.
- The coordinator suite, including the new status fixture: the first status
  reads, unchanged statuses never read, each change reads once, and a missing
  status falls back to polling.
- The worker (8), protocol (6), task-context (5), scope (7) and
  inspection-shutdown (9) suites.
- The runtime suite (56).
- Core 207; the graph-shell and refresh-publication fixtures.
- The Debug build: succeeds. Not launched.

## Limits

- Hints rely on FSEvents. Missed events are caught by reconciliation.
- A new ignored directory causes one run before it is recognized, and its
  publication is identical.
- User acceptance (the map following edits in the app) is pending.

## Review

REVIEW_PENDING
