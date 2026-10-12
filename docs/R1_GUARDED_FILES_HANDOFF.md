# R1.1 — fixed-manifest file removal

The user accepted boundary A: external editors, terminals and other workspace
users remain closed throughout cleanup. This slice adds an internal primitive,
not a wire method or usable cleanup control. It does not complete R1 or accept
real user-data deletion. Existing preview/journal/ISO ownership are unchanged.

## Mechanism and limits

`workspace_cleanup_files::Tree` captures a bounded original manifest with raw
SHA256 file contents, file metadata and directory identities. Absolute ancestors
and relative children are opened with `openat`/`O_NOFOLLOW`; symlinks, hardlinked
files, special files and filesystem crossings refuse. All files and names are
checked again before effects. Only named manifest entries are unlinked through
verified directory descriptors; directory removal requires emptiness. Unexpected
entries stop removal rather than being swept. Parent directories are synced.
The linked `.git` pointer is removed last. Branches and Git administration are
outside this primitive's target.

Caller must hold original repository/ISO ownership and stopped-session admission,
persist intent before effects, and use the per-entry validator for journal/lock/
administrative checks. Deadline/cancellation is polled throughout. Failure can
leave a partial original workspace; neither automatic retry nor recovery authority
is provided. The digest is original evidence, not permission to reconstruct an
operation. No recursive `remove_dir_all`, Git worktree-removal command, filter,
hook or configured program executes.

Limits: 20,000 entries, 128 directory depth, 4 MiB total names, 1 GiB raw content
per full verification, caller deadline. Directory timestamps/link count change
with our own removals and are excluded from identity comparison. An arbitrary
external writer can still write between the final check and unlink; accepted A
requires external users to remain closed. Source/session/ISO preservation and
restart acceptance require the later caller integration; pure file tests do not
establish those contracts.

## Checks and model

- Focused Rust fixtures: 7/7 passed, exit 0; `build/R1FilesEvidence/tests.log`.
  Tests cover positive bounded removal with unrelated sentinel preservation,
  ignored late files, changed same-size bytes, replacement roots/subdirectories,
  symlink/hardlink/special-file/ancestor refusal, late entries during effects and
  interruption retaining remaining files.
- First positive fixture had an incorrect expected byte sum (31 instead of 32),
  with six other fixtures passing; corrected the assertion and reran the focused
  checks. This was a test expectation error, not a shipping deletion failure.
- Strict Clippy all targets: exit 0; `build/R1FilesEvidence/clippy.log`.
- Formatting/diff checks: passing. No UI testing, app build/launch, paid provider,
  real repository operation, Current promotion, push or publication.

Standing user-declared GPT-6.1 Sol / High campaign override applies; parent
selection remains unverified. Fresh no-history source review is required before
local integration. Continue R1.2 journal/wire admission and interruption handling,
then R1.3 minimal discoverable control; do not expose the primitive alone.

## Independent finding and repair

The fresh reviewer reproduced an intermediate-parent identity defect in frozen
`8db413a`: a caller callback could rename/replace a nested directory after hashing;
the old descriptor could then unlink an original file through the detached parent
before a later refusal. Original finding/probe remain in `build/R1FilesReview`.
This is not waived by boundary A. The repair reopens and checks the saved complete
relative parent chain after the callback, then uses that fresh descriptor for the
exact unlink. Added a failing-before regression retaining both moved original and
replacement data. Repaired focused tests: 8/8, exit 0;
`build/R1FilesEvidence/repaired-tests.log`. Fresh independent repair review passed
at `0c58e28`, including the saved reproducer. Combined caller review subsequently
passed at `907484b`; see [R1 handoff](R1_CLEANUP_HANDOFF.md).

The per-entry validator now receives whether the manifest still includes the
original `.git` pointer, so the future journal caller can require that pointer
until its removal and absence afterwards. This does not confer new authority.
