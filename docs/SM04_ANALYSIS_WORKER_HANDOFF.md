# SM04 — inventory admission and the one-shot analysis worker — October 12, 2026

Result: `atlas-runtime analyze` writes a deterministic structure-tier publication
for a repository. It holds the repository entity and inventory coverage; SM06 adds
declarations. The runtime owns, kills and verifies the worker without using the
inspection lane, and live sessions are unaffected. Ticket:
[execution plan §SM04](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md). The contract is in
[PROTOCOL.md](PROTOCOL.md), "Worker files (SM04)".

Model: session metadata reports Claude Opus 5.5 at xhigh effort, with Ultracode
off. This matches the plan's Opus 5.5 / high+ tag.

## Source

**`Runtime/src/architecture/inventory.rs`:**
- **Listing:** `git -c core.excludesFile=/dev/null ls-files` (`--stage`,
  `--others --exclude-standard` and `--deleted`), so only repository-local ignore
  rules apply.
- **Classifying, without following links:**
  - regular files;
  - symlinks, keeping their target bytes;
  - gitlinks, by index mode 160000 or as an untracked nested repository listed as
    `dir/`;
  - other entries.
- **Reading:** each file is read once through `openat(O_NOFOLLOW)` on every
  component from the root descriptor, and checked against its `lstat` dev/inode.
  - Files over 16 MiB are not read; their digest covers their size only.
  - The kept set goes to adapters: files of at most 1 MiB, declarations first, up
    to 25 MiB in total, chosen by size before any read.
- **Re-check:** HEAD, the `--stage` bytes, the path list and every stamp are
  compared again after reading; a difference is reported as `Changing`.
- **Fingerprint:** frames the profile, limits, ignore rule and each entry's path,
  kind and content identity.

**`worker.rs`:**
- `analyze` reads one input line, validates the repository identity and sweeps
  leftover `.tmp` files.
- It captures, builds the structure publication, validates it, writes it
  atomically and prints one status line.
- Its debug-only test hooks are `abort`, `hang`, `allocate`, `malformed` and
  `partial` (`ATLAS_ARCHITECTURE_WORKER_HOOK`), plus a capture pause
  (`ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS`). Release builds compile them out.

**`files.rs`:** descriptor-relative publication files. It writes temp + fsync +
`renameat` + directory fsync, then reads with a checksum check and full
validation. It also sweeps, prunes and finds the latest generation.

**`jobs.rs`:**
- `Job` owns the child in its own process group, and `drop` SIGKILLs the group.
- A reader thread verifies the run off the control loop: the status line, file
  name, checksum, validation, generation and project, then HEAD and the index.
- `Jobs` handles refresh and queueing, the deadline (120 s; debug override
  `ATLAS_ARCHITECTURE_DEADLINE_MS`), retries (up to 3 attempts, 250 ms apart,
  each a new generation), cleanup of stale reports, pruning to two generations,
  and shutdown.

**`server.rs`:**
- `Message::Architecture`, `tick` in the control loop, and shutdown in both
  shutdown paths.
- `project.architecture.refresh` (`{id}`), which is served but **not
  advertised**.

**`main.rs`:** the `analyze` subcommand.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 178 passed (180 after the repairs) |
| `cargo clippy --all-targets -D warnings`, `cargo fmt --check` | Clean |
| Architecture unit tests (6 new in `worker.rs`) | Pass |
| `scripts/test_architecture_worker.py` (new, 7 tests after the review) | 3 consecutive passing runs, before and after the repairs |
| `scripts/test_runtime.py`, `scripts/test_inspection_shutdown.py` (affected by the server change) | Both OK; `test_inspection_shutdown.py` has 1 existing conditional skip |

The new unit tests cover:
- identical canonical bytes across reruns, changed mtimes, a relocated copy, and
  a configured `core.excludesFile` that would hide fixture files;
- distinct fingerprints after an edit, a rename, a delete and a `.gitignore`
  change;
- classification of in-repo and outside symlinks, a submodule gitlink, an
  untracked nested repository (never entered), a binary, a 16 MiB + 1 byte file,
  a Unicode name and a name containing a newline;
- an edit, an added file or a staging change during capture, each reported as
  `Changing`;
- the declarations-first budget;
- publication file round-trip, damage rejection and naming.

The live tests:
- verified publication and pruning;
- each hook (abort, allocation failure, malformed status, crash after write,
  hang past the deadline) leaving no publication file while two live sessions
  keep taking input, resizing and stopping, with `hello` still under 2 s;
- an edit during capture retried under a new generation;
- shutdown killing a running worker, and a second refresh queueing behind it;
- a `pre-commit` hook, `postinstall` script and `build.rs` that never run.

## Review

One light fresh review of `1d1aa66`, limited to blockers and majors at the user's
request. It confirmed:
- no inspection-lane use;
- off-loop verification;
- no partial files from failed runs;
- unaffected sessions.

It found no blockers and three majors, all repaired:
1. **A worker could outlive a killed runtime and write, or replace, a final
   publication.** Its stdin was closed after the input line. Its Git children ran
   in groups of their own. A restarted runtime trusted any final file.
   - The worker now writes only `.<generation>.<run_id>.pending`.
   - The control loop promotes a staging file only for the current run, and
     sweeps leftovers on first use and after each completion.
   - The runtime holds stdin open as a lifeline, and the worker `_exit`s on end
     of input.
   - In the worker only, `CommandChild` keeps Git in the worker's group and
     terminates it by PID. Every other caller behaves as before; `review.rs` now
     leaves the group choice to `CommandChild`.
2. **A crafted index naming `../outside` made the worker read outside the root.**
   Listed paths are now checked with `is_safe_relative` (shared with the SM03
   path codec) before any filesystem access, and an unsafe path fails the run.
3. **A tracked directory replaced by a symlink made every run report
   `repository_changing`.** That state is now a stable `other` exclusion, and the
   re-check confirms it.

New tests:
- unit tests for the symlinked parent and the unsafe-path rule;
- a live test with the reviewer's crafted `../` index, which yields no
  publication;
- a live test where SIGKILLing the runtime mid-capture makes the worker exit.
  Nothing is published, and a restarted runtime publishes generation 1 with no
  staging leftovers.

The live suite (7 tests) passed three consecutive runs after the repairs.

**Confirmation** (the same reviewer, short): **PASS.** Its probes were re-run:
- **Symlinked parent:** `ok`, with the same sha256 on both runs.
- **SIGKILL during capture:** the worker exits immediately and leaves no file.
- **Orphan collision:** the verified file's inode is unchanged.
- **Crafted index:** refused before any outside read.

It confirmed that the `CommandChild` change is a no-op for every caller except
the worker, and that the lifeline cannot end a healthy worker.

Two minor notes are left for later tickets:
- `promote`'s directory fsync runs on the control loop, a small latency cost.
- On a case-sensitive volume, an untracked path with a `.GIT` component fails
  the run instead of being excluded.

**Regression after the repairs:**

| Suite | Result |
| --- | --- |
| `cargo test` | 180 passed |
| `test_runtime.py` | OK |
| `test_inspection_shutdown.py` | OK (1 existing skip) |
| `test_workspace_inspection.py` | OK (2 existing skips) |
| `test_graph.py` | OK |

## Limits and notes

- **Not in scope:** the publication store, cache and methods other than
  `refresh` are SM05; adapters are SM06+. The 48 MiB budget has no records to
  omit yet.
- **Over 50,000 paths:** the worker fails, and the runtime reports
  `worker_failed`. SM05 should surface this as `budget_exceeded`.
- **Unicode names:** macOS Git precomposes them (`core.precomposeunicode`,
  repository-local), so NFD names are listed in NFC. Raw non-UTF-8 paths cannot
  be created on APFS, so they are covered by the SM03 path codec tests, not by a
  working-tree fixture.
- **Oversized files:** files over 16 MiB change the fingerprint only when their
  size changes.
- No app build was needed: no app target changed. No app launch, push or
  publication.
