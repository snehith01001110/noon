# ISO integration

Atlas creates and removes task workspaces through `iso-code`, vendored in
`Runtime/vendor/iso-code`. It started as ISO 0.1.1 (commit
`81c632cdd888ba69d8343e9a6ae7d07e7fc6d87c`) and carries Atlas's safety fixes
and an owned-worktree profile; licenses, tests and provenance patches are kept
beside it. The [ISO dependency plan](ISO_DEPENDENCY_PLAN.md) moves those
changes upstream so that Atlas can depend on a pinned ISO commit instead.

## Who owns what

- **Atlas** owns the session ID, the project's registered identity, the
  private data directory, the workspace path and `atlas/<uuid>` branch, the
  creation baseline, provider permissions, the supervisor and PTY, and the
  task's history and lifecycle.
- **ISO** owns worktree creation, its state file and locking.
- **Git** owns the worktree registration and refs.

All three must agree before anything is written. Metadata alone never grants
deletion authority, and neither does a dead PID, a session's age or a stale
timestamp.

## What Atlas uses

Atlas uses only a restricted profile. ISO's general setup hooks, port
leasing, attach, generic delete and garbage collection can't be reached
through the Atlas protocol. Those APIs have known unresolved issues: GC
dry-run, stale-owner bookkeeping, setup timeouts, port checks and forced
deletion of locked worktrees. Don't expose them by adding RPC methods; fix
and test them first.

**Creation:**
1. Discover Git's root and common directory, including linked worktrees.
2. Validate the project's stored registered identity (canonical paths plus
   device and inode for the root and the common directory). A replaced or
   moved repository is refused, never re-created or silently re-bound.
3. Take `<git-common-dir>/atlas-operation.lock`. It is acquired without ever
   creating a missing repository directory.
4. Persist Atlas's launch intent, then ISO's Creating state, before
   `git worktree add`. Any persistence failure is a failure, and files
   already created are kept.
5. Create the unique path and branch, lock the worktree through Git, and
   record versioned Atlas owner metadata beside ISO's own.
6. Preparation runs in a separate process with a 45-second deadline.
   Timeouts and cancellation keep partial files.

The creation baseline comes from the exact creation commit and is persisted
before the provider starts. It is never recovered from a moving HEAD.

**Merge and recovery** validate the same registered identity before any lock
write or Git command. Each merge journals the repository identity it used,
and restart recovery checks against that identity. A replaced repository is
reported as needing attention and is never treated as recovered.

**Reconciliation, adoption and incomplete-creation marking** are explicit,
separately confirmed, non-destructive operations. Missing or contradictory
evidence means "unknown": the files are kept and the reason is shown.
Navigation, polling and startup never perform them.

## Cleanup

Cleanup removes only an eligible workspace: one whose task is stopped,
exited, failed or interrupted, with no runner, preparation or merge. The
workspace must also be clean, with its HEAD merged into the named target
commit, and its Git registration, owner metadata, branch and path must match
exactly. The confirmation binds the exact snapshot it showed. The commit step
rechecks every guard under the operation lock and records Deleting before any
effect. An interrupted cleanup is retried only for that workspace and never
deletes unknown replacement files.

Full-trace cleanup (request version 2) removes the workspace's files,
including ignored ones, then its worktree registration, its exact ISO entry
(`forget_cleaned`) and its merged branch. When no workspace or unfinished
cleanup is left, `remove_empty_home` and the runtime remove `atlas-iso` and
`atlas-operation.lock` from `.git`. Version 1 requests keep the older
files-only behavior. External editors and terminals must stay closed until
cleanup finishes. There is no automatic cleanup, GC or recovery copy.

## Hardening carried in the vendored copy

- No recursive path deletion after a failed `git worktree add`.
- Creating and Active persistence errors propagate.
- The worktree list doesn't fall back to raw Git when state is unreadable.
- Corrupt JSON is preserved unchanged.
- State writes fsync the containing directory after an atomic rename.
- Permanent lock I/O errors are reported; only real contention is retried.
- Setup environment is passed per call instead of through process globals.

The vendored ISO suite runs in `scripts/verify.sh`; four stress tests are
opt-in. Atlas adds black-box tests with temporary repositories. Passing them
covers the restricted integration, not every ISO feature.
