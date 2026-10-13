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
  refresh in a runtime. It is a native watcher on the worktree and Git
  directory. When the project is removed, the watcher and its classifier stop
  off the control loop.
- **Worktree hints.** A path counts unless the repository's own ignore rules
  ignore it (`.gitignore` files and `info/exclude`, not global excludes, the
  same rules the inventory uses).
  - A classifier thread runs `git check-ignore` on new paths and their parent
    directories. It runs outside the control loop, on the hardened, identity-
    checked `GitReader` (`check_ignore`), and caches each answer by exact path.
  - Ignored directories with no tracked file under them silence everything
    below them.
  - A `.gitignore`, `info/exclude`, index or HEAD change clears what was
    learned.
  - The classifier is bounded: 4,096 pending paths (overflow counts as a
    change), a 16,384-entry cache, 4,096 learned directories, 1 MiB per query
    and a 10 s Git deadline. A failed classification counts as a change.
- **Git-directory hints.** This checkout's HEAD and index count (a linked
  worktree's own), plus `config`, `packed-refs` and the checked-out branch's
  ref. Other branches (each Atlas session has one), remote refs, objects, logs
  and other worktrees do not.
- **Scheduling.** `Jobs::tick` first starts waiting projects, then:
  - refreshes a project 150 ms after its last hint, or 1 s into a burst;
  - starts change-driven runs at least 5 s after the project's last run ended,
    and 60 s after a failed run;
  - reconciles 300 s after the last run ended, or 60 s when the watcher could
    not start or lost events since that run began.
  A run's start clears the hints it covers and the lost flag.
- **Removal.** Removal kills the job and stops the watch. The project keeps its
  generation counter and retained publications and is no longer listed. A
  re-add continues numbering and shows the last map at once.
- **Status.** `activity.read` replies carry `architecture: {<project>:
  {generation, state}}` for every project refreshed in this runtime and not
  removed.

### Deviation from G12

G12 describes the graph index's pull-only watcher, with a forced re-read every
60 s. A map run is a whole worker process, so reconciling every project's map
every 60 s would keep the one worker slot busy with several projects open. The
interval is 300 s with a working watcher; G12's 60 s applies once events are
lost.

## App

- **Statuses.** `ActivityPage.architecture` is decoded when present.
  `InspectionCoordinator.adoptArchitectureStatuses` reads each map whose status
  changed once, at selected priority for the focused project. A read that the
  full queue refuses is retried on the next page.
- **Fallback polling.** Interval reads remain only in three cases: without
  statuses (an older runtime, or after a failed activity read), for a map not
  yet read, and for a map whose last read failed.
- **Refresh once per connection.** `AtlasStore` refreshes each project once per
  runtime connection, and again after a re-add. That maps new projects, catches
  changes made while Atlas was closed, and starts the runtime watching.

## Checks

- Rust 248 (the classifier test runs real Git: ignored logs, journals, ignored
  directories and folders of ignored files; source beside them, in new
  directories and force-added into ignored ones; rule changes; Git-directory
  rules). Clippy is clean.
- `scripts/test_architecture_refresh.py` (5 tests, three passes in a row,
  debug interval overrides):
  - **Changes refresh the map with no request:** an edit, a new untracked
    source directory and a commit.
  - **Ignored output never runs:** churn in an ignored directory, an ignored log
    and a transient SQLite journal written for 3 s. Saving beside an ignored
    swap file refreshes.
  - **Timed-out runs aren't restarted by hints:** a run that hangs is killed at
    its deadline, and edits don't restart it at the debug pace.
  - **Restart:** the map is restored but not listed until one refresh; edits
    then refresh it.
  - **Session branches:** a session's own branch doesn't start a run.
  - **Removal:** remove and re-add keep the last map and the numbering.
  - **Reconciliation:** it runs without changes, and removal drops the status.
- The coordinator suite, including the status fixture.
- After the repairs:
  - Live suites: worker (8), protocol (6), task context (5), inspection
    shutdown (9), runtime (56), cleanup boundary (4) and workspace adoption
    (58). These cover the `GitReader` change.
  - Core 207. The Debug build succeeds; the app was not launched.

## Limits

- Hints rely on FSEvents. Missed events are caught by reconciliation.
- A path whose name starts with `:` isn't classified (pathspec magic) and
  counts as a change.
- **Commits to a checkout's branch from another worktree:** these move the ref,
  and the ref counts.
- **Nested repositories:** a folder that turns into a nested repository after
  it was mapped is noticed by reconciliation, not by hints (see Review).
- User acceptance (the map following edits in the app) is pending.

## Review

One light fresh review of `f0b1469` found five majors and no blockers:

1. **Restart.** Maps restored after a runtime restart were never watched or
   reconciled.
2. **Folders of ignored files.** The worker's ignored listing included every
   folder whose contents were all ignored, which silenced real source.
3. **Ignored files.** Ignored files outside ignored folders (logs, journals)
   restarted the map every 5 s.
4. **Pacing.** Pacing counted from a run's start. The `lost` flag never
   cleared, and change-driven runs jumped ahead of waiting projects.
5. **Removal.** Removal dropped the generation counter and retained maps. A
   re-add could reuse a killed run's generation.

Repairs:
- Majors 2 and 3: the classifier replaces the worker's listing, which is
  removed with its status-line field.
- Major 4: pacing counts from the end of the last run. A run's start clears
  `lost`, and waiting projects start first.
- Major 5: removal leaves a tombstone.
- Major 1: the app refreshes once per connection.
- Minors:
  - Git-directory rules are narrowed to this checkout. Session branches no
    longer trigger runs, and `info/exclude` counts.
  - Restored projects aren't listed until refreshed.
  - A failed second `watch()` retires off the loop.

**Confirmation round 1** (`ffa4927`) confirmed all five majors fixed and found
one more major.

- **The major:** `git check-ignore` fails a whole batch on any path inside a
  submodule. Writes inside a submodule, its ignored output included, restarted
  the map every few seconds.
- **The repair:** paths below a nested repository (a parent directory holding
  `.git`) are not changes and are never asked about, matching the inventory,
  which never looks inside gitlinks.
  - The roots are learned and silenced in the callback.
  - A root counts again once its `.git` is gone.
  - An index or HEAD change clears the learned roots.
- **Minors fixed:**
  - A worker that fails to start sets `finished`, so pacing holds the retry.
  - A rules epoch drops classification answers computed across a rule change.
  - A `.gitignore` inside an ignored or nested directory is no longer a rule
    change.
- **New tests:**
  - The submodule case in the Rust classifier test.
  - A live test: 3 s of writes inside a submodule beside an ignored top-level
    log cause no run, and an edit outside refreshes.
- **Checks rerun:**
  - The live refresh suite (6 tests, three passes in a row).
  - Rust 248, clippy, and the worker, protocol and task-context suites.
  - This round changed only `watch.rs` and one `jobs.rs` error path, so the
    earlier app, Core and runtime results still apply.

**Confirmation round 2** (`f14fbfc`): **PASS, no blockers or majors.** The
reviewer reran the submodule probe (generation stays at 1), the swap-file
probe (refreshes) and the ignored-log probe (no run).

Two rare edge cases remain as minors; reconciliation (300 s) catches both:
- A tracked folder that later gains its own `.git` (`git init pkg`): edits to
  its tracked files are dropped.
- `git init` inside an untracked folder changes the inventory, but only
  `dir/.git/...` events arrive, and those are dropped.
