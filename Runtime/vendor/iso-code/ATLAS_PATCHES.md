# Atlas ISO provenance and maintenance

Source: ISO 0.1.1, commit `81c632cdd888ba69d8343e9a6ae7d07e7fc6d87c`, plus the existing local `.DS_Store` changes captured in `../provenance/local-iso-changes.patch`.

Atlas then applied the patches in `../provenance/atlas-safety.patch`:

- Fail on state read errors before workspace creation instead of falling back to a raw Git list.
- Persist Creating intent successfully before creating a worktree; propagate Active persistence failure.
- Never recursively remove a target after failed `git worktree add`.
- Preserve and reject corrupt JSON rather than silently replacing it with empty state.
- Fsync the containing directory after atomic state replacement.
- Update the corruption regression test to require retained bytes and an error.

G13-B recovery additionally applies `../provenance/atlas-lock-errors.patch`: preserve
permanent lock-open/write and Unix flock errors instead of disguising them as lock
contention. Only actual contention retries. A regression checks that opening a
directory as a lock file returns the I/O error immediately.

G13B-R10 additionally applies `../provenance/atlas-lock-existing.patch`: a new
`StateLock::acquire_existing` that never creates the lock's parent directory, so locking
a moved or deleted repository returns `NotFound` instead of recreating its `.git`.
`acquire` keeps creating the parent for ISO's own state directory. A regression checks
that the missing parent is not created.

The package is vendored for reproducible builds, preserving MIT/Apache licenses and tests. General-purpose ISO GC, adapters, deletion, and attachment have unresolved review findings and are not exposed by Atlas. See `../../../docs/ISO.md` (from the repository root, `docs/ISO.md`) for the restricted integration contract.

## Maintained source

L06.B3 adds the Unix-only `Manager::create_atlas` restricted entry point and
`restricted` ownership/state module. It does not run general construction/list
sweeps, setup, ports, attach or deletion. Frozen owner intent accompanies Creating
and Locked ISO metadata; failed add or post-create checks preserve intent/files.
Restricted state access is bounded to1MiB, component-by-component no-follow and
descriptor-anchored, with checked retained directory/lock identity and atomic
fsync/rename/directory-fsync writes. Future/corrupt metadata and legacy temp files
fail closed. General ISO APIs remain unexposed; explicit reconciliation/cleanup
still require their separate implementation and review.

L06.B1 adds `StateLock::acquire_existing_checked`: validate historical directory
ownership before every retry/open and after flock, before any lock payload write.
Unix lock opens refuse symlinks; payload writes require the same regular, singly
linked inode at the lock path. This closes the contended-wait replacement gap while
retaining bounded waits, permanent-error propagation and existing parent behavior.

L08.A14 separates Unix existing-file opens from exclusive first creation. A
competing creator's `EEXIST` reopens the existing file with a bounded handshake;
other I/O failures propagate. Each attempt revalidates the anchored parent and
historical ownership. Lock inode, no-follow, single-link, post-flock validation
and same-descriptor payload guarantees remain. Simultaneous first-acquirer and
independent-private-runtime creation regressions cover this macOS race.

`Runtime/vendor/iso-code` is now the supported Atlas-owned in-repository library. The patches above describe historical changes already incorporated in this source, not a prescription to overwrite later maintained edits. Preserve upstream attribution, MIT/Apache licenses and regression tests. The lifecycle contract and bounded implementation/review records live in `docs/ISO_LIFECYCLE_CONTRACT.md` and the worktable. Current general-purpose GC/setup/attach/delete remain unexposed; new cleanup requires its separate ownership/destructive-operation review.

L06.B4.A adds restricted::retained_entry for bounded read-only recovery evidence. It validates the frozen owner and existing anchored state, preserves unknown fields, and never creates a missing state home, acquires writable locks, migrates state on disk or runs generic Manager/list sweeps. Atlas persists worker Worktree identity in its own private SQLite metadata before launch; advisory inspection does not adopt legacy owners or authorize cleanup.

L06.B4.B2 adds restricted::adopt_legacy_owner: only the absent owner of an exact Locked legacy entry, under durable Atlas adoption intent and original proof with checked callbacks. It never replaces ownership, changes lifecycle/base/legacy UUID/date, sweeps, unlocks or removes. Native adoption/cleanup authority remains separate.

L06.B4.B3 adds `with_owned_creating_checked`: exact already-owned Creating entry inspection under the existing state lock, with checked caller callbacks and no ISO write/init/sweep. Atlas uses it only for an explicit durable incomplete-creation diagnostic; it confers no ownership, unlock or deletion authority.

L06.B2 removes the process-global setup apply/restore guard reproduced racing in A04. Manager create/attach supply owned `SetupEnvironment` in `SetupContext`; in-process adapters inspect the context and shell commands explicitly inherit its eleven canonical/compatibility pairs. Shell teardown retains the same call values. Direct contexts default to no environment; SetupContext is Clone rather than Copy. Atlas still disables general setup/attach, and this change does not expose hooks or resolve their separate descendant-timeout concerns.

R1 adds `with_owned_locked_files_checked`, a separate exact already-owned Locked
file-effect scope sharing the same private validation/lock implementation as the
unchanged no-effect recorder callback. Caller must hold common-before-ISO locks,
original confirmation/journal/content proof and stopped-session admission. The
callback may remove only verified original workspace file entries; ISO entry,
owner, state bytes, Git lock/registration and branches remain unchanged. No
unlock, prune, generic deletion, sweep or restart retry is exposed. See
`docs/R1_CLEANUP_HANDOFF.md` from the repository root.

CL1 (October 16, 2026) adds `forget_cleaned`: after a confirmed version 2
cleanup has removed an owned workspace's files and recorded its durable
Forgetting phase, drop exactly that owned Locked entry under the state lock
with checked callbacks. It returns false when the entry or the state home is
already gone, so an interrupted forget can be repeated explicitly; a changed
entry or state is refused and retained, and no other entry is touched. It
never sweeps, unlocks Git, removes files or initializes state. See
`docs/CLEANUP_PLAN.md` and `docs/PROTOCOL.md` (full-trace cleanup).

CL3 (October 16, 2026) adds `remove_empty_home`: with the repository's common
operation lock held, remove `atlas-iso` only when its state lists no active or
stale worktree and no port lease and the folder holds nothing but
`state.json` and `state.lock`. Anything else keeps the folder. Atlas then
removes `atlas-operation.lock`; waiters fail the lock's post-flock identity
check instead of sharing an unlinked inode, and a later Atlas recreates both.
