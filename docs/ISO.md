# ISO integration

Atlas creates and removes task workspaces through `iso-code` 0.2.0 from the
open-source ISO repository (github.com/snehith01001110/ISO-Framework, local
checkout `~/Documents/ISO`), pinned to commit `8f950bb` (WL1: the owned profile has no
worktree count limit, and `forget_owned`; on ISO's branch
`owned-no-count-limit`) in
`Runtime/Cargo.toml` and `Runtime/Cargo.lock`. ISO is the source of truth and
Atlas carries no copy; the safety fixes and the owned-worktree profile
(`Manager::create_owned`, the `restricted` module) that Atlas used to vendor
are in ISO's history. Atlas builds it with `default-features = false`, so
`attach`, `delete`, `gc` and the built-in setup adapters aren't compiled in.
The first build on a new machine fetches it from GitHub.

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
   device and inode for the root and the common directory; the same path and
   inode are the same directory, whatever the volume's device number after a
   restart, RID1). A replaced or moved repository is refused, never
   re-created or silently re-bound.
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

**A task's copies of other projects (XP6)** are session records of their
own, each with its own id, so `OwnerIntent`, the workspace path and branch,
and every check re-deriving them hold unchanged; nothing in iso-code knows
about copies.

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
cleanup finishes. There is no recovery copy. The runtime frees a merged
workspace by itself once its agent has ended (Settings → Workspaces), through
this same version 2 commit and proof (`auto_free.rs`); see PROTOCOL's "Freeing
merged workspaces automatically". Removing a task needs no such proof, because
the user confirmed what is lost: `workspace_discard.rs` deletes the folder, the
registration, the entry (`forget_owned`) and the branch; see "Removing a task".

## Hardening in iso-code 0.2.0

- No recursive path deletion after a failed `git worktree add`.
- Creating and Active persistence errors propagate.
- The worktree list doesn't fall back to raw Git when state is unreadable.
- Corrupt JSON is preserved unchanged.
- State writes fsync the containing directory after an atomic rename.
- Permanent lock I/O errors are reported; only real contention is retried.
- Setup environment is passed per call instead of through process globals.

ISO's own suite runs in the ISO repository; four stress tests are opt-in.
Atlas adds black-box tests with temporary repositories. Passing them covers
the restricted integration, not every ISO feature.

The on-disk names Atlas relies on (`atlas-iso`, `atlas-operation.lock`, the
`atlas_owner` record, `atlas/<id>` branches, the `Atlas` creator and the lock
reason) are fixed in ISO's owned-worktree profile because existing
repositories already hold them.

## Changing iso-code

1. Change, test (`cargo test --workspace`, `cargo clippy --workspace
   --all-targets -- -D warnings`, `cargo fmt --all --check`) and commit in
   `~/Documents/ISO`, with a review like any Atlas change.
2. The user pushes it. Merge into ISO's `main` by merge commit or
   fast-forward, never squash or rebase, so pinned commits stay reachable.
3. In Atlas, set `rev` in `Runtime/Cargo.toml`, run `cargo update -p iso-code
   --manifest-path Runtime/Cargo.toml`, run the checks below, and commit the
   manifest and lock together.

The checks, against disposable repositories and private app data:

- `cargo test --locked --manifest-path Runtime/Cargo.toml`, then
  `cargo build --locked --offline` after one online fetch (the pin builds
  from cache);
- under `scripts/`: `test_runtime.py`, `test_workspace_ownership.py`,
  `test_workspace_reconciliation.py`, `test_workspace_adoption.py`,
  `test_workspace_incomplete.py`, `test_workspace_cleanup_preview.py`,
  `test_workspace_cleanup_commit.py`, `test_workspace_cleanup_full.py`,
  `test_repository_renumbering.py`, `test_integration.py` and
  `test_operation_lock.py`;
- `python3 scripts/generate-notices.py --check` and a private Debug build;
- one fresh review, as AGENTS.md requires.

Publishing iso-code to crates.io (so Atlas could depend on
`iso-code = { version = "0.2", default-features = false }`) is optional and
after release; the user runs `cargo publish`. Keep the Git pin until a
published crate holds the owned-worktree API and the safety fixes.

To try an unpushed ISO change, use an uncommitted `Runtime/.cargo/config.toml`:

```toml
[patch."https://github.com/snehith01001110/ISO-Framework.git"]
iso-code = { path = "../../ISO/iso-code" }  # your ISO-Framework checkout
```
