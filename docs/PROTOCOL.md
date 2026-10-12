# Local runtime protocol v1

Launch `atlas-runtime serve --data-dir /absolute/private/directory`. Only one owner may serve a directory. One JSON object per line, UTF-8, maximum request frame 64 KiB including newline. Stdout contains responses only; diagnostics go to stderr. This is Atlas's versioned RPC format, not a JSON-RPC 2.0 endpoint.

```json
{"version":1,"id":"request-uuid","method":"hello","params":{}}
{"version":1,"id":"request-uuid","result":{"protocol_version":1}}
```

Failures have `error: {"code":"operation_failed","message":"..."}` instead of a result. Unknown protocol versions and methods are rejected. Malformed JSON receives an error with an empty ID; oversized/truncated frames close the connection and trigger cleanup. The app treats an unexpected disconnect or deadline as a failure and retains local data.

Removed retained projects reject `draft.save` and `session.start` until explicitly re-added. `project.remove` is presentation/registration removal, not filesystem cleanup. Existing archived session records remain in snapshots for ownership/history; the app excludes them from chat, search and attention presentation.

| Method | Parameters | Behavior |
| --- | --- | --- |
| `hello` | `{}` | Protocol/runtime versions, capabilities, maximum sessions |
| `snapshot` | `{}` | Visible projects/drafts and retained session records, including archived sessions |
| `providers` | `{}` | Known executables and honest capability descriptors |
| `project.add` | `path` | Explicit canonical Git registration and historical filesystem binding; returns stable `id`. Re-adding a retained removed project restores its visibility, not removed chats |
| `project.remove` | `id` | Refuses preparing/running/stopping tasks. Unregisters unreferenced projects; otherwise hides the project/drafts and archives inactive sessions. Preserves source files, workspaces and referenced history |
| `draft.save` | UUID `id`, `project_id`, `title`, `provider`, optional `requested_scope` | Atomic draft/context insert; repeated ID must match project, literal instructions, provider and scope |
| `draft.remove` | `id` | Remove draft metadata only |
| `session.start` | UUID `id`, `project_id`, `title`, `provider`, absolute `program`, string array `args`, optional `draft_id`, optional `integration: "claude_hooks" \| "codex_hooks" \| "codex_terminal"`, optional `requested_scope` | Persist intent, asynchronously create a locked ISO workspace, then spawn a PTY; repeated identical ID does not run twice |
| `session.workspace.inspect` | `id` | Explicit read-only recovery inspection on the two-slot worker pool; never creates, adopts, reconciles, unlocks, removes or restarts a workspace |
| `session.workspace.reconcile` | `id` | Explicit non-destructive recovery of an already-owned stopped workspace; durable original proof/base/intent, exact Locked Git validation, no legacy adoption or cleanup |
| `session.workspace.adopt` | `id` | Explicit stopped Locked ownerless legacy adoption; separate durable intent, preserved original baseline/history, no launch or cleanup |
| `session.workspace.cleanup.preview` | `id`, exact local `target_ref` (`refs/heads/…`) | Advisory stopped owned workspace eligibility; negotiate `workspace_cleanup_preview_v1`; never authorizes or performs removal |
| `project.map` | project `id` | Actual tracked and non-ignored files grouped by folder/package; read-only |
| `project.graph` | project `id` | Versioned overview with stable areas, revision, coverage, and diagnostics |
| `project.graph.files` | `id`, `revision`, `area_id`, optional `cursor`, `limit` | Revision-bound, byte-safe paginated area membership |
| `project.graph.evidence` | `id`, `revision`, `edge_id`, optional `cursor`, `limit` | Revision-bound dependency evidence; no valid edge exists in inventory-only coverage |
| `project.graph.configuration` | project `id` | Authoritative grouping revision, logical areas and file overrides |
| `project.graph.configure` | `id`, `expected_revision`, `edit` | Transactional grouping mutation; rejects stale configuration |
| `session.changes` | session `id` | Starting commit, current HEAD, changed-file records, observation time |
| `session.diff` | session `id`, opaque `file_id` from changes | Bounded text preview, binary/truncation flags, observation time |
| `session.integration.preflight` | session `id`, optional `target_ref` (local branch name or `refs/heads/…`) | Read-only merge check of the session branch's committed work against a local branch; negotiate `integration_preflight_v1` |
| `session.integration.merge` | session `id`, `target_ref`, `expected_source`, `expected_target` (full OIDs from a clean check), UUID `request_id`, optional `skip_hooks` (default false) | Journals and starts an explicit merge on the merge worker; returns the attempt row at once. A repeated `request_id` returns the first attempt; negotiate `integration_merge_v1` |
| `session.integration.status` | `request_id` | The attempt row, including bounded Git/hook `output` |
| `session.input` | `id`, base64 `data` | Queue up to 4096 bytes; no shell interpolation or automatic retry |
| `session.resize` | `id`, `rows`, `cols` | Dimensions 1–500 |
| `session.interrupt` | `id` | Send ETX through the terminal |
| `session.stop` | `id` | Stop owned processes; preserve workspace |
| `session.output` | `id`, integer `after` (default 0) | Up to 32 chunks with `seq`/base64 `data`, `first_available`, `retention_bytes`, and `truncated` |
| `activity.read` | optional opaque `cursor`, `limit` (default 128, range 1–128) | Activity v1 page; negotiate `activity_stream_v1` before polling |
| `session.acknowledge` | `id` | Clear observed attention without changing lifecycle |
| `session.archive` | `id`, `archived` (Boolean) | Recoverably remove/restore a session. Removing an active process is rejected; explicitly stop it first. Retains identity, ISO workspace, baseline, output and activity history. |
| `legacy.import` | `projects`, `drafts` arrays | Transactional, one-time preferences migration |
| `shutdown` | `{}` | Cancel/reap owned read-only diagnostics, stop sessions, drain exits, flush response, release owner lock |

Session/draft timestamps are Unix milliseconds. Output cursors are database-wide sequence numbers, but queries and truncation markers are scoped to a session. Persisted lifecycle events are available for diagnostics in SQLite. Snapshot polling is currently used instead of a push subscription.

`workspace_inspection_v1` adds `session.workspace.inspect`. Its version1 reply is
bounded to32KiB and includes session_id, kind, reason, message, base_commit,
filesystem_identity_verified, owned, mutation_performed(false), observed_at and,
when available, creation_base_commit. Kinds: preparing, retained, materialized,
incomplete, legacy, conflict, unavailable. Retained requires exact Session/private
workspace/branch/base, registered repository, Atlas owner, actual locked Git
registration and historical workspace root/Git-admin filesystem identity. New
launches save that existing worker identity in the additive metadata key
worktree_identity:{SessionUUID}, atomically with their creation baseline before
supervisor/provider startup. Old runtimes retain the key without gaining the new
safety contract. Unknown/corrupt/future/oversized bindings remain unchanged.

An older owner or workspace with no historical directory proof reports legacy,
requiring separately explicit reconciliation/adoption; inspection never captures
today's directory as historical proof or fills an absent session baseline from
moving HEAD. Matching Creating materialization and partial/missing creation are
reported without changing lifecycle, metadata or files. Reports are advisory,
not cleanup or adoption authority. Inspection neither writes lock payloads nor
initializes a missing ISO state directory, runs general Manager sweeps/setup,
launches providers, prunes/removes files/refs or interrupts a running session.

`workspace_reconciliation_v1` adds explicit `session.workspace.reconcile` for
stopped/exited/failed/interrupted Sessions with an existing version1 Atlas owner.
It reserves that exact Session, uses the two-slot owned worker pool and refuses
concurrent merge/recovery or duplicate reconciliation. Other live input/Stop
remains available. The registered repository, private data identity, exact
Session path/branch, original baseline, ISO entry and actual Locked Git
registration must agree. Existing historical workspace proof is never replaced;
missing proof is captured only by this explicit action under the existing owner.
Legacy owner adoption, missing materialization annotation and cleanup are
separate slices, unavailable through this method.

Recovery also requires the original runtime's named SQLite main/WAL/SHM files
to retain their startup identities throughout the action; replacements, missing
files and symlinks refuse. The runtime pins these transient identities rather than
recapturing them in a worker. Retained sidecars survive normal close, including
refusal, so SQLite does not unlink a named replacement during shutdown. A later
runtime startup can own a legitimately restored original family. Before SQLite
opens existing data, an invalid/truncated main header or an empty/missing main
with retained sidecar data refuses and preserves the family. Genuinely new empty
or absent databases without retained sidecar data continue to initialize.
Nonempty retained WAL headers and committed-frame checksums are verified read-only
before SQLite opens them. A duplicated/checksummed matching index can identify
the original committed boundary, including damaged markers or salts. Incomplete
trailing frames and verified later rollback/reset tails retain normal recovery
behavior. A missing/torn index permits fully valid WAL data but cannot authorize
discarding an ambiguous bad complete or old-salt tail; preserve it as unavailable.
The streaming scan has a five-second budget and holds at most one64KiB page.

Before changing ISO, a FULL-synchronous SQLite transaction commits any missing
original baseline, workspace proof and bounded version1 prepared intent in
`workspace_reconciliation:{SessionUUID}` together. The baseline comes from exact
ISO creation metadata and a valid commit, never moving HEAD. Session lifecycle,
output, events and unknown Session fields are retained. Exact Creating can then
become Locked through the restricted atomic store; its legacy ISO UUID/date/base
and unknown fields stay intact. A second transaction completes the intent.
Failure leaves visible retained proof/intent/artifacts. Restart never applies it
automatically; an explicit retry validates the original proof and completes only
the same intent. Corrupt/future/oversized or contradictory intent remains intact.
Already valid retained work returns a nonmutating no-op. Replies include version,
session_id, kind(retained), mutation_performed and base_commit. Diagnostics are
bounded; Git inspection has a shared30-second recovery deadline and each lock a
five-second acquisition bound. An owned operation permit drains before runtime
ownership is released and ends before reply delivery. This action never starts
a provider, unlocks Git, changes source/ref content, removes files or grants
cleanup authority. Native recovery controls remain separate pending work.

Read-only inspection jobs have separate internal identities, even when request
IDs repeat. Their transient Git processes are owned until reaped and pipes drain.
Preflight decodes the bounded historical repository record on controls; all
filesystem/Git validation runs inside its owned inspection job before the check.
Graceful shutdown, parent EOF, SIGINT/SIGTERM and control/response errors cancel
all admitted diagnostic scopes and prevent later child admission before serve
exits. Cancellation targets only those unreaped diagnostic groups; session and
merge ownership stay under their existing contracts. Shutdown cancellation does
not adopt or alter workspace/history/baseline metadata.

The Swift bridge treats deadlines for `project.map`, `project.graph`,
`project.graph.files`, `project.graph.evidence`, `session.changes`, `session.diff`
and `session.integration.preflight` as local inspection failures. They do not
close the runtime or stop sessions. At most two of these requests are outstanding
on the wire, with duplicate method/parameter requests refused. A local deadline
retains both reservations and global admission accounting until the response
arrives; a late reply is discarded and releases its slot. Parameters are encoded
with sorted object keys for duplicate detection. Deadlines must be finite and
positive. Activity/workspace reservations retain their existing separate limits.
EOF, protocol/write failure and ordinary control/handshake timeouts still close
the bridge. No operation is cancelled, retried or repeated by this policy.

At most eight sessions prepare/run at once. Workspace creation has a 45-second deadline. Request handling rejects a full control queue rather than allocating indefinitely. Runtime mutation methods are not a public plugin API and should remain reachable only over the app-owned pipes.

Project records in `snapshot` include the additive `requires_folder_confirmation` boolean.
It is true only when no `repository_identity:<id>` metadata record exists; false does not
claim that an existing binding has passed validation. Older runtimes may omit the field.
The UI exposes explicit original-folder confirmation before launch, using `project.add`;
there is no automatic binding or change to identity validation, journals or schema.

## Historical repository identity (L06.B1)

Explicit `project.add` persists a bounded version-1 private `metadata` record containing
canonical registered root/common paths and both directory device/inode identities.
Subfolder, symlink and linked-worktree aliases retain the existing registered tuple.
A bound same-path replacement is refused; it cannot rebind retained project/session IDs.
Missing, malformed, oversized or future bindings remain intact. A legacy project has
no historical filesystem proof: explicitly select its original folder with Confirm project folder (or Add Project) to bind it
explicitly after available retained workspace/branch/baseline evidence agrees.
`legacy.import` does not manufacture a binding. History/output and existing session
input/stop/archive remain available; new launch and merge/preflight refuse an unbound
or unavailable identity before provider probes, Git inspection or journal/lock writes.

The preparing worker receives the frozen project binding and validates before and
under the common operation lock. Its exact resulting worktree directory/Git-directory
identity and branch are passed to the parent and supervisor. The supervisor revalidates
before observer/provider setup and immediately before PTY spawn under a bounded
common lock, released after child startup. Failed paths and session history are retained.
Lock retries validate ownership before each open and before payload writes; Unix opens
anchor creation to the validated parent descriptor and refuse symlink/hardlinked locks.

New merge intents atomically store `repository_identity` in their journal transaction;
transition to `merging` atomically stores the actual target `worktree_identity`. Both
are private additive schema-5 columns, absent from public attempt rows. The worker
validates before/under the lock and before Git starts. Post-hook observation, index
refresh, abort/reset and quit also require the frozen target identity. A replacement
reports attention without inspecting or restoring it. Idempotent existing session or
merge requests still return their historical result without invoking Git.

For a `merging` recovery, missing/legacy, malformed, oversized, future or replaced
historical identity refuses **before operation-lock writes or Git classification**,
then still supervises exact journaled PID/start-time identities and retains bounded
output using the existing deadlines. It reports `needs_attention` /
`repository_identity_unavailable` (or `unknown` / `repository_missing` for a missing
common directory). Explicit registration cannot backfill an old merge journal.
`requested` retains no-repository/no-lock abandonment. Same-identity recovery remains
unchanged. Older schema-5 runtimes retain these additive records but do not gain this
safety guarantee; legacy merging rows require manual inspection of the original Git
repository instead of automatic classification. The recovery description below assumes
valid historical identity for every `merging` row.

## Shell semantics

`integration: "codex_terminal"` is prompt submission without observation. It
requires Codex/default arguments and the pinned 0.160.0/0.162.0 version/help
contract. The supervisor passes `--no-daemon -- <literal title/effective prompt>`
without hook or permission options; `agent_state` remains null and attention
follows ordinary terminal/process behavior. Discovery advertises
`codex_terminal_v1` and `initial_prompt` separately from structured observation.
Unknown versions cannot request this mode. Generic/custom launches stay manual.

`program` and `args` are passed directly to the executable. Shell metacharacters in an argument stay literal. To intentionally execute a shell expression, explicitly choose `/bin/sh` and `args: ["-c", "..."]`. For generic launches, a task title remains metadata. With `integration: "claude_hooks"`, the provider must be Claude Code and `args` must be empty; Atlas passes the title as one literal initial prompt argument and adds its session-only observer plugin. It never changes permission mode or supplies automatic approvals. With `integration: "codex_hooks"`, the provider must be Codex, default arguments are required, and the pinned CLI capability probe must pass. Atlas passes the literal title after `--`, adds invocation-only hook definitions and `--no-daemon` to retain direct PTY ownership. Unsupported versions keep generic terminal launches; they cannot request this integration.

## Review and map responses

`session.changes` returns `session_id`, `base_commit`, `head_commit`, `observed_at`, and `files`. Each file has an opaque `id`, display `path`, `status` (`A`, `M`, `D`, `T`, `U`, or `?`), nullable `additions`/`deletions`, and `binary`. Pass the opaque ID back unchanged; it preserves path bytes and distinguishes a staged deletion from an untracked replacement at the same path. Renames are represented as deletion/addition pairs. `session.diff` revalidates current membership and returns `session_id`, `file_id`, `path`, `patch`, `binary`, `truncated`, and `observed_at`. New-file previews are marked explicitly.

## Integration preflight

`session.integration.preflight` runs on the two-slot inspection path, never on the control loop, and the app sends it only on explicit request. It returns `session_id`, `source_ref` (`refs/heads/<session branch>`), `source_commit`, `base_commit` (exact creation commit), `workspace_on_session_branch`, `excluded_uncommitted` (count of uncommitted and untracked files, or `null` when it cannot be counted: a configured content filter makes counting unreliable, or the workspace HEAD has no commit, for example after its session branch was deleted while checked out, which reports `source_missing`), `target_ref`, `target_commit`, `target_checkout` (`none`, `project_root`, `linked_worktree` or `atlas_workspace`), `merge_base`, `result`, `reason`, `conflicts`, `conflicts_truncated` and `observed_at`.

`result` is `clean`, `conflicts`, `up_to_date` (target already contains the source commit), `no_commits` (source equals the creation commit), `stale` (either ref moved during the check) or `unavailable`. `reason` accompanies `unavailable`: `source_missing`, `target_detached`, `target_not_local_branch`, `target_missing`, `target_unborn`, `target_is_session_branch`, `no_merge_base`, `merge_driver_configured` or `filtered_content`. Unknown values must fail closed. Without `target_ref` the target is the branch checked out in the registered project root; when that HEAD names a remote-tracking ref, tag or other non-`refs/heads/` ref, the result is `target_not_local_branch` with that ref in `target_ref` and no commit. An explicit remote, tag or other non-branch ref, a name failing `check-ref-format`, or a name starting with `-` is rejected as an error. Source and target refs resolve exactly, never through Git's short-name fallback: a missing `refs/heads/x` is missing even when `refs/remotes/refs/heads/x` or `refs/tags/refs/heads/x` exists, and the ref must point directly to a commit.

Only committed work on the session branch is considered. Uncommitted files are counted, never included. Conflicts come from `git merge-tree --write-tree` against the exact target commit, with opaque raw-byte `id`, display `path` and Git's conflict `kinds` (for example `contents`, `modify/delete`, `binary`; a file added differently on both sides reports `contents`), bounded to 500 entries and 256 KiB of raw path bytes. `conflicts_truncated` means conflicting paths were omitted (a bound, or Git output beyond 1 MiB cutting off the name listing). When only Git's messages are cut off, the listing is complete and some `kinds` may be empty. Atlas refuses to compute a result when any custom `merge.<driver>.driver` is configured or when changed paths on either side use a configured clean/process filter (including Git LFS). Repository filters, merge drivers, hooks and renormalization never run. The check changes no ref, index or worktree. `merge-tree` may write unreachable tree/blob objects into the shared object store; nothing references them and normal Git garbage collection removes them. The answer is advisory, bound to the reported commits, and is not authority for a merge. Overlap between sessions remains a separate, potential-only signal.

The preflight also returns `target_worktree`: the display path of the project root or linked worktree where the target is checked out (`null` otherwise, and never an agent workspace). For a `clean` result it also returns `target_worktree_dirty`: whether that worktree has uncommitted changes to tracked files, read with fsmonitor, hooks and filters disabled (`null` for other results, when the target is not checked out there, or when tracked files use a configured clean/process filter). It is advisory: the app hides **Merge…** when it is `true`, and the merge re-checks with the user's configuration before writing. Untracked files do not count.

`session.integration.merge` (G13-B) creates a merge commit only. The runtime journals a `requested` row in the schema-5 `integrations` table, then a single merge worker, separate from both the control loop and the inspection slots, runs the attempt under the repository's `atlas-operation.lock`. Workspace creation in that repository waits for the lock and can fail with a busy error during a merge. Only actual contention is `repository_busy`; a repository whose Git directory no longer exists is `repository_missing` (nothing is created at the old path), and any other lock error is `lock_unavailable` with its cause. The worker re-runs the preflight for `target_ref` and refuses, changing nothing (`rejected`), unless:
- the result is `clean` with exactly `expected_source` and `expected_target`;
- the target is checked out in the project root or a linked worktree, not an agent workspace and not unchecked-out (`target_not_checked_out`);
- that worktree belongs to the project, has HEAD on the target, has no merge, cherry-pick, revert or rebase in progress, and has no tracked changes. Untracked files are allowed; Git refuses to overwrite them.

It records `merging` before writing, then runs `git merge --no-ff --no-edit -m <message> [--no-verify] <expected_source>` in that worktree with the user's configuration and hooks. Inherited `GIT_*` variables are removed, there is no terminal or editor, and the process group gets a 300-second deadline. Before Git may start, the attempt journals the exact Git and output-collector processes (PID and start time; a `/bin/sh` handshake becomes Git in the same process only after that write, and exits without running Git if the runtime dies first). A trusted collector (the runtime's own `atlas-runtime merge-output`, which writes each read immediately) receives combined stdout/stderr over a pipe and alone writes `merges/<request_id>.log` in the runtime data directory. Both processes survive runtime exit, so exiting Atlas does not break that pipe. Git and background hook descendants never inherit the spool's regular-file descriptor; the collector strictly caps it at 64 MiB, including after Git exits. Reaching the cap cuts off further output (`output_limit`); the runtime or recovery stops Git's process group if Git is still running. After Git exits, the collector gets two seconds to drain background output, then capture is closed (`output_background_timeout`); output the collector already received is kept. The runtime journals the cutoff reason in the internal `output_cutoff` column before stopping the collector. A live collector failure reports `output_capture_failed`. These output outcomes remain warnings when the merge commit already exists.

The journaled output keeps the first 16 KiB and last 48 KiB, with a SHA-256 of the captured spool (a prefix of attempted output when capture is cut off). `output_truncated` also marks capture cutoffs, even for short output. Spool reads use a fixed size snapshot, at most 64 MiB and a 30-second read budget, so old oversized/growing logs cannot keep the merge worker reading indefinitely. The spool file is removed once the row is final.

Outcomes are classified by structure. If the target's tip has exactly the parents `[expected_target, expected_source]`, the state is `completed`. A leftover `MERGE_HEAD` from an interrupted `post-merge` hook is cleared with `git merge --quit`, and `tree_matches_preflight` reports whether a hook changed the merged tree. A failed or timed-out merge with the target unchanged is restored: `git merge --abort` if `MERGE_HEAD` exists, otherwise `git reset --merge` (never `--hard`). Both run after `git update-index -q --refresh`, so a metadata-only change after Git wrote a file (macOS adds extended attributes) does not block restoring. A file whose content differs from the index (an unstaged edit) is still never overwritten; changes staged during the attempt, such as a hook's `git add`, belong to the attempt and are discarded. It is then verified and recorded as `failed` (`merge_failed`, `hook_timeout` or `output_limit`). If restoration cannot be verified, the state is `needs_attention`, and the detail names the restore command to run after checking `git status`, with the same unstaged/staged caveat; a target that moved otherwise is `unknown`.

At startup the runtime classifies unfinished rows before accepting merges. A `requested` row ran no Git, because `merging` is journaled before Git may start, so it becomes `abandoned` without taking the lock or reading the repository, even if the repository was moved or its lock is unavailable. For each `merging` row it tries the repository's `atlas-operation.lock` with a five-second contention timeout; permanent I/O errors propagate immediately. Taking the lock never creates a missing directory: if the repository's Git directory no longer exists (moved or deleted), recovery supervises only its exact journaled processes and records `unknown` / `repository_missing` without writing at the old location. If it cannot acquire the lock, it still supervises only its exact journaled processes, records `needs_attention` / `recovery_lock_unavailable` without classifying or repairing repository state, and releases the merge worker for subsequent attempts. With the lock acquired, if the journaled Git process is still running with the same start time (the previous runtime crashed or quit), it waits for it, and only past that attempt's original 300-second deadline (or the output limit) stops its process group, as the previous runtime would have. It then drains or stops only the matching output collector, with the same two-second grace and byte cap, journaling a cutoff first. A cutoff an earlier runtime journaled is reported (`output_truncated: true`) even when the collector is already gone. It reads Git state with fsmonitor, hooks and filters disabled; a worktree with tracked files under a configured clean/process filter counts as changed (`needs_attention`, never `abandoned`). Startup recovery runs no repository program:
- `requested` becomes `abandoned` (`interrupted_before_merge`), whatever the repository's state;
- `merging` becomes `completed`, `abandoned` (unchanged and clean), `needs_attention` (merge state or merge changes remain) or `unknown`.

Recovery never re-runs, aborts or resets a merge, and keeps spooled output. A runtime that exits during a merge does not kill it; the next startup waits for it as above. A completed outcome, including recovery, also names any remaining index, HEAD or target-ref lock file; Atlas never deletes those locks automatically. Attempt rows contain:
- `request_id`, `session_id`, `project_id`, `target_ref`, `expected_source`, `expected_target`, `skip_hooks`, `worktree`;
- `state` (`requested`, `merging`, `completed`, `failed`, `rejected`, `needs_attention`, `abandoned`, `unknown`), `reason`, `detail`;
- `result_commit`, `result_tree`, `preflight_tree`, `tree_matches_preflight`;
- `output`, `output_truncated`, `output_sha256`, `created_at`, `updated_at`.

`snapshot` adds `integrations`: up to 256 recent rows without `output`, `output_sha256` or `detail`. It also adds `integrated`: every distinct `{session_id, target_ref}` with a `completed` attempt, so "Integrated into <target>" labels do not depend on the recent-row limit. Clients treat an absent `integrated` (older runtimes) as "derive from `integrations`". Session records, lifecycle states and creation baselines never change because of a merge. Schema 5 adds only the `integrations` table. Migration adds internal `git_pid`/`git_started` and `output_pid`/`output_started` columns to earlier schema-5 data; these are absent from the wire. An older runtime refuses a schema-5 database rather than downgrading it.

`project.map` returns `project_id`, `observed_at`, `file_count`, and `areas: [{id,name,files}]`. IDs are stable folder prefixes; `.` represents root files. Common source/monorepo containers expose their next folder level. No source file contents are read to build the inventory.

At most two inspections run concurrently, outside the control loop. Git commands have a five-second deadline and each inspection a fifteen-second command budget. Listings are bounded to 4 MiB; reviews refuse more than 10,000 changes and maps more than 50,000 files. Patches are limited to 256 KiB and mark truncation. The app uses a 25-second inspection deadline. Reads disable optional index locks, external diff/text conversion, configured clean/process filters, and fsmonitor. Custom filter output is not used for review. The views poll rather than promise an atomic snapshot while an agent is editing.

Session JSON adds optional `base_commit`, `draft_id`, `integration`, and `agent_state` fields; older records remain readable without a schema reset. New sessions capture ISO’s starting commit before the executable launches. Historical sessions recover it from matching ISO metadata; a missing base produces an error, never a comparison against a moving HEAD.

New creation privately passes frozen `atlas_owner_intent` to its worker. ISO stores
an additive `atlas_owner` version1 alongside its own UUID/date/baseline: Atlas
Session/Project IDs, private-data and registered root/common directory path/device/
inode, exact workspace/branch and resolved creation base. Existing metadata and
history are retained without implicit owner adoption. This is not a protocol
cleanup capability. Restricted creation skips general startup/list sweeps, setup,
ports and deletion, retains Creating/materialized artifacts on failure, and
requires exact locked materialization and owner persistence before success.
Restricted ISO state reads/writes are bounded to1MiB and reject symlink components,
nonregular/multiply-linked files, unsupported/corrupt state and existing legacy
temp files. Unknown fields survive supported read-modify-write; future versions
remain unchanged and unavailable. Common operation lock precedes the state lock.
Explicit reconciliation/adoption and cleanup remain separate gated work.

## Activity schema v1

Transport stays at version 1. Additive SQLite schema 4 introduces a separate journal; it does not backfill provider activity from old session history. Each event has `seq`, `session_id`, `project_id`, `at` (Unix milliseconds at runtime receipt), `source`, `kind`, `value`, and optional `file_id`. G11-B adds optional `actor_id` (child actor; absent for root) and `call_id` (provider tool call), limited to 256/512 ASCII identifier bytes for `claude_hooks` and `codex_hooks` records. These are correlation metadata, not additional session owners. Older records decode with both absent. Session/project ownership and provider source/integration are checked in the append transaction, and stored payload ownership is checked again on read. Native attribution also requires the matching provider integration. File identity is canonical standard base64 of relative path bytes (up to 2,048 bytes; no absolute, empty, NUL, dot or parent components). Display paths never establish identity; the journal never reads file contents.

Current producers emit actual `runtime/process_state` transitions, `runtime/session_error` with the generic value `reported`, and changed `claude_hooks/provider_state` observations (`ready`, `working`, `approval`, `input`, `review`, `error`). Initial `connecting` is a waiting state, not a hook observation. Repeated saves and acknowledgements do not invent state transitions. Output, prompts, raw tool arguments/responses and raw error text are excluded. Codex emits bounded tool/approval/turn metadata as described below. `codex_hooks/read|search|edit` are rejected: this adapter has no verified file-attribution schema. G11-D adds separately validated `git_status/file_state` and `git_trace2/git_operation` observations. Historical events never override authoritative session snapshots or imply task completion.

The G11-E presentation consumes this same feed without a protocol change. It validates exact owner/integration, bounds direct projection input to 512 records and displays up to 20 recent provider/Git rows. Tool outcomes do not imply file access, historical starts do not establish live commands, and retained Git transitions cannot establish complete worktree state. Session snapshots and creation-baseline changes remain separate. The UI exposes feed failure, pending pages, history loss and observer gaps rather than reconstructing missing state.

### Git observations (G11-D; Astra correctness review verified)

`hello` advertises the additive `git_activity_v1` capability. Each live terminal supervisor owns an independent Git observer for its exact retained ISO worktree and the project's registered canonical Git common directory. Launch passes that common directory privately; session records, database schema and transport/activity versions are unchanged. Append requires the current owned runner and running session. Git observations never change attention, provider state, permissions, creation baseline or source topology. File states are not provider reads/edits; command completion does not prove a commit, content change or completed task.

Read-only `/usr/bin/git status --porcelain=v2 -z` sampling disables rename detection and ignores submodule changes. `file_state` records the index/worktree XY pair, with `.` meaning unchanged, or `??` for untracked. A staged deletion with an untracked replacement at the same path is `D.+??`. An observed changed path absent from the next successful sample gets `clean`; this means clean against the current index/HEAD, independently of the review diff against the session's creation commit. Renames appear as old-path deletion and new-path addition. Only safe relative raw-byte file identities up to 2,048 bytes are retained; Git-internal paths are excluded. Invalid/truncated/unsupported records or more than 1,024 changed paths withhold the entire sample, preserve the last valid cache and publish unavailability. Recovery compares with that cache. If a configured clean/process filter applies to any tracked path, the whole status sample is unavailable: disabling conversion can otherwise manufacture either dirty or clean results. Bounded raw-byte `ls-files` and `check-attr --stdin -z` reads detect those attributes without executing filters; both input and output have a 4 MiB limit under the same deadline. Recovery resumes when no tracked path requires a disabled filter. Filenames containing tabs/newlines are verified on macOS; invalid UTF-8 filename bytes have parser-unit coverage because this filesystem refuses their creation.

Binding verifies canonical worktree/common/admin paths, root and Git-directory device/inode identities, and unchanged regular no-follow `.git`/`commondir` pointer bytes (4 KiB each). Git verifies top-level/common-directory identity around each sample. Internal Git reads suppress tracing and repository helper execution through the existing restricted reader. Only the observation reader retains inherited global/system configuration locations and command-config environment overrides, so its attribute/filter settings match the launched session; repository-location variables are still cleared and identity is checked. Other inspection readers retain their existing environment isolation. A background worker has a shared two-second Git deadline, then waits two seconds between samples. Listing output is limited to 4 MiB. Its channel holds two batches, each at most 2,049 observations. The cache advances only after admission; pressure retries from the prior admitted sample. Sampling failures and pressure remain advisory and cannot block PTY input or Stop.

Private tracing is configured only when inherited event/normal/performance targets, parent SID and environment selection are absent, and no system/global event/normal/performance target or `trace2.envVars` is configured. The terminal receives a private `af_unix:dgram` endpoint, random parent SID prefix and a fixed environment metadata selection. Existing trace configuration, including explicit disabled values, is preserved. The narrow probe explicitly follows config includes, honors redirected system/global config, and leaves tracing unavailable on failure. Local/command-line Trace2 config does not establish an event target under the [official Trace2 contract](https://git-scm.com/docs/api-trace2). No global or repository configuration is written.

Trace projection accepts only event format `4`, main-thread events, a bounded SID with the private prefix, a canonical allowlisted `cmd_name` and `def_repo` for repository 1 at the exact bound workspace. Before publishing, it also requires the final command-scope `GIT_TRACE2_ENV_VARS` self-observation to match the exact ordered selection: GIT_DIR, GIT_COMMON_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES, GIT_TRACE2_ENV_VARS. A reported GIT_DIR must equal the retained administrative directory; any other reported repository/index/object redirection withholds that command. Some commands (notably diff) enumerate their environment before implicit repository discovery, so absent GIT_DIR is allowed with the complete environment selection and later exact `def_repo` proof. Missing/changed selection withholds observation; inherited children with explicit redirection may remain unobserved. Environment values are checked transiently and never journaled. This ordering follows the [pinned Git 2.54 implementation](https://github.com/git/git/blob/v2.54.0/trace2/tr2_cfg.c); structured observations are not authentication against an intentionally spoofing child process. It emits `<command>:started`, then `<command>:finished|failed` from the exit code, deduplicating `exit`/`atexit`. Allowlisted commands are add, commit, status, diff, checkout, switch, restore, reset, rm, mv, merge, rebase, cherry-pick, revert, stash, fetch, pull, push, branch, log and show. Concurrent and child SIDs are tracked independently; unrelated/nested/source worktrees are excluded. SID correlation is ephemeral: raw SIDs, argv, aliases, refs, URLs, commit messages, content, output and error text are never journaled, nor are Git actor/call IDs.

A separate receiver continuously drains datagrams, requesting a bounded 64 KiB kernel receive buffer per observer to tolerate a normal command burst during a receiver scheduling pause. Socket configuration failure leaves observation unavailable without blocking the session. It retains an 8 KiB packet limit, 256 queued projected observations, 256 active SIDs and 4,096 remembered completed SIDs. The completed-SID bound is checked at completion as well as admission, so concurrent exits cannot exceed it. Reaching a tracking bound or receiving an oversized packet disables further Trace2 observations with a gap instead of forgetting identities or accepting proof after a discarded redirection field; terminal execution continues. Supervisor polling runs at most once per 50 ms, admitting at most eight trace and eight status observations plus pressure gaps. `observer_gap` values are `tracking_limit`, `queue_pressure` and `packet_limit`. Status `observer_state` is `available|unavailable`; Trace2 state is `enabled|preserved_target|unavailable`. Setup failure publishes both unavailable states. Unknown/malformed events are discarded. Kernel datagram loss and unsupported/absent instrumentation cannot be measured completely, so this remains a partial observation feed, not an audit. Owned worker cleanup is bounded by the in-flight Git deadline; explicit shutdown alone stops the PTY. Further Git presentation is G11-E work.

### Codex metadata subset (G11-C; Astra lifecycle review verified)

The supported observation contract is pinned to the verified `codex-cli 0.160.0`: version/help/features probes require `--config`, `--no-daemon`, `[PROMPT]`, and `hooks stable true`. The three read-only probes share one 450 ms deadline, with a 16 KiB output bound per probe; unknown/newer versions, disabled hooks, errors, oversized output and deadlines fail closed to terminal-only capability. Probes never start a thread, send a prompt or change settings. The runtime terminates each owned probe process group before reaping its leader, including successful probes. Session launch validates the absolute executable, arguments, draft and project before running probes; idempotent replay returns without probing. Provider discovery advertises `initial_prompt`, `observed_attention`, `codex_hooks_v1`, `observed_tools` and `hook_trust_required` only for that contract; no file activity capability is advertised. These checks establish CLI/configuration availability, not successful real hook execution or authentication.

Atlas adds `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `Stop` and `Interrupt` hook arrays through invocation `-c` arguments. Existing lower-layer hooks remain additive under the [official Codex hook-loading contract](https://learn.chatgpt.com/docs/hooks). Normal exact-definition hash trust review remains in `/hooks`; the private endpoint changes between sessions, so prior trust does not necessarily cover a new launch. No global config, user hooks, trust records, model, sandbox or approval settings are written. Managed policy can prevent non-managed hooks from running. The observer waits for callbacks and never treats CLI startup as proof that hooks are trusted. Installed 0.160.0 app-server `hooks/list` discovers all seven Atlas definitions as enabled, untrusted `sessionFlags` hooks with two-second timeouts and no loading errors or warnings. This read-only check starts no thread or turn. The real trust browser and hook execution remain acceptance gaps. A disposable project-hook coexistence probe was withheld by normal project trust; global configuration was not changed to enable it. Additive coexistence is documented, not established by that blocked fixture.

The private helper emits only safe Atlas owner, provider thread, event, tool, optional supplied actor/call, turn and explicit error-boolean metadata. Raw JSON is limited to 1 MiB, packets to 2 KiB, writes to 50 ms and polling to 16 packets per supervisor cycle. Malformed/oversized callbacks are silent exit-zero advisory failures. The [pinned 0.160.0 Stop handler](https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/hooks/src/events/stop.rs) accepts empty successful stdout as a no-op; this source check is separate from real hook execution. Tools are bounded identifier names; shell strings, patch bodies, transcripts, response text, error details and paths are neither interpreted nor journaled. `PostToolUse` means returned, including nonzero shell exits; only explicit boolean `isError`/`is_error` marks `tool_failed`. Other results remain `tool_finished`, without claiming success. No file reads, edits, search matches, question states, authentication categories or Git operations are inferred. Optional actor correlation is preserved if supplied; real subagent payloads have not been verified.

A root startup or root prompt with the exact canonical ISO workspace establishes the provider thread. Subsequent root prompts must also match that workspace; foreign threads cannot rebind it. Other observations require the active root turn. `PreToolUse` records `tool_started`; permission requests record `approval_requested`. Requests with supplied call IDs match only that exact active actor/tool/call. Requests without call IDs conservatively track matching observed in-flight calls for the same actor/tool. A request with no matching call, or a no-ID request alongside an uncorrelated tool start, remains unresolved until a root boundary; later requests cannot supply missing proof retroactively. Unrelated, mismatched and uncorrelated returns cannot clear an approval. Root `Stop` closes the turn and reports response finished; root `Interrupt` closes it and reports ready (awaiting user input). Child boundaries, compact starts, closed/old-turn callbacks and remembered root-prompt replays do not reset it. Active tools, uncorrelated actor/tool groups, pending groups, total pending candidates and recent call/event/tool tuples are each bounded to 256. Conflicting reuse of an active call ID cannot overwrite its original tool; it reports `observer_gap/correlation_conflict`. Overflow reports `observer_gap/tracking_limit`. The first gap is reported once per turn and prevents unsafe approval clearance; a root boundary recovers attention. `correlation_conflict` is accepted only for Codex observations. Callback deduplication retains a 256-entry window; missing call IDs cannot be deduplicated. Root-turn IDs have a lifetime 256-entry bound: reaching it stops observation with a gap rather than forgetting and accepting an old turn; a new launch is required for further observation. PTY execution remains independent. Silent/skipped hooks can leave the last observed state stale; retained observations are a partial sample, not a complete audit or proof of task completion.

`hello` advertises `claude_activity_v1` for the runtime adapter contract. The private session-only Claude plugin forwards structured hook metadata, never permission decisions. `PreToolUse` emits `tool_started`, or `input_requested` for AskUserQuestion; `PermissionRequest` emits `approval_requested`, or `input_requested` for AskUserQuestion. PermissionRequest usually lacks a call ID. A delayed permission notification is `attention_notification/permission_prompt`, preserving its generic meaning even when a question is already pending. Elicitation notifications emit `input_requested/Notification`. PostToolUseFailure and explicit error/failed-success responses emit `tool_failed`. Successful PostToolUse emits `read/Read`, `edit/Edit|Write`, `search/Grep|Glob`, or `tool_finished/<tool name>`; those successful file/search kinds also mark the tool result. These events describe observed tool lifecycle, not permissions granted or an independently verified file-content change. Completion does not imply that a user approved a request. Arbitrary Bash commands and returned search matches are never parsed for file or Git activity.

Only explicit successful Read/Edit/Write absolute paths, and explicit Grep/Glob paths (falling back to the hook CWD), may identify a regular file. The hook helper samples metadata inside the exact session workspace, rejects dot/parent paths, Git internals and symlink components, and checks the canonical result. Outside, absent, directory, relative and unverified paths remain workspace observations. It cannot reconstruct a path before a concurrent filesystem change. It does not read file contents or traverse search results. Its input is limited to 1 MiB and its private datagrams to 2 KiB; oversized metadata keeps lifecycle/correlation while dropping optional file attribution. Polling admits at most 16 packets per supervisor cycle. Deduplication remembers at most 256 actor/call/event/tool tuples; hooks without call IDs are not deduplicated. Active tools and pending requests each have a 256-entry limit. Overflow emits `observer_gap/tracking_limit` once per episode and conservatively retains unresolved attention until root prompt/Stop recovery. Recent duplicates outside the retained window may reappear. Datagrams are best-effort observations: silent exit-zero hook errors preserve provider behavior, and missing hook delivery is not a complete audit or a cursor retention gap. Durability starts when the runtime accepts the observation. Late observations after stopping and foreign sessions are discarded.

The contract follows [Claude Code's documented hooks](https://code.claude.com/docs/en/hooks). Local fake-provider fixtures establish Atlas extraction/lifecycle behavior; installed-version compatibility and real permission interactions require separate acceptance.

`StopFailure` emits `turn_failed` with a bounded error category: `rate_limit`, `overloaded`, `authentication_failed`, `oauth_org_not_allowed`, `account_on_hold`, `billing_error`, `invalid_request`, `model_not_found`, `server_error`, `max_output_tokens`, `cloud_credential_error`, or `unknown`. Missing/new categories normalize to `unknown`; error details, rendered responses, tool inputs and file attribution are excluded. A root failure clears pending requests and changes observed state to `error`, displaying **Provider error** and attention while preserving the running PTY. Delayed tool/idle/Stop hooks and child prompts cannot revive that turn; a new root prompt clears the failure. Child failures remain workspace observations without finishing the parent turn. Installed Claude 2.1.288 failure-hook delivery was exercised separately in an isolated fixture; successful account access and real permission interactions remain unverified.

The journal retains at most 4,096 records and 8 MiB of serialized record content globally; each record is at most 4 KiB. Pages contain at most 128 events and 32 KiB including reserved envelope headroom. The response includes `schema_version`, `stream_id`, `requested_cursor`, `next_cursor`, `high_watermark`, `dropped_through`, `gap`, `reset`, `has_more`, `events`, `retention_count`, and `retention_bytes`. Cursors bind a persistent database stream UUID and monotonic sequence. They survive ordinary restart; malformed/noncanonical cursors fail. Omission starts at the earliest retained event, with `dropped_through` indicating incomplete history. A cursor behind retention returns `gap=true`; a foreign-stream or ahead-of-journal cursor returns `reset=true`. Both start at the earliest retained event. Continue with `next_cursor`, even for an empty page; `has_more` indicates a bounded catch-up page remains.

The native client admits one activity request independently of the two repository-inspection slots, retains at most 512 observations / 2 MiB serialized content, and validates cursor binding, recovery flags and contiguous ordering before publication. An activity timeout is advisory: it fails that read while retaining the runtime connection and wire slot. Further activity requests are refused until the original response arrives; its late payload is discarded, then polling resumes from the unchanged cursor. The retained slot counts toward the existing global 32-request limit. Other control/lifecycle timeout behavior is unchanged. Invalid stored stream identity or retention metadata fails with a bounded error while preserving history.

Gaps/reset discard outdated history and request a fresh authoritative snapshot followed by bounded workspace review. Snapshot recovery tokens cannot swallow a newer gap while a snapshot is in flight. Up to 16 review refreshes and one selected diff retain pending admission when the inspection queue is full; the scheduler retries as capacity returns. Attribution requires exact current session/project ownership and complete, current, unambiguous graph membership; unmatched/deleted/stale files remain workspace observations. Reattribution after grouping changes does not change graph positions, edges or session lifecycle. This foundation exposes status/error/recovery data to later attached workspace cards; it does not yet add provider file badges or Git operation UI.

## Graph schema v1

`hello` adds capability `project_graph`; transport version remains 1 and `project.map` remains compatible. `project.graph` has exactly one registered source project, with `schema_version`, `project_id`, `revision`, `observed_at` (Unix milliseconds), `head_commit`, `coverage`, `supported_scope` (precise text), `diagnostics: [{code,count,message}]`, `file_count`, `areas`, and `edges`. Coverage is `inventory_only`, `partial`, or `complete_for_supported_scope`. G05 introduced bounded directory inventory with no edges. G06 adds the static JavaScript adapter below. A project without supported source still returns `inventory_only` and an unavailable-analysis diagnostic; a successful inventory does not establish that the project has no dependencies. `complete_for_supported_scope` certifies only the explicitly described syntax/resolution scope, never all architectural relationships.

An area is `{id,name,kind,file_count}`, with kind `directory` or `logical`. The overview contains counts, not file lists. G05/G06 directory grouping followed `project.map`; G10-B graph grouping uses source discovery and persisted primary overrides described below, while the legacy map stays compatible. Area IDs are `dir:<project UUID>:<unpadded base64url of raw directory prefix>`; root uses the raw prefix `.`. File IDs use `file:<project UUID>:<unpadded base64url of original relative path bytes>`. IDs are opaque to callers, stable for the same project/path, and independent of display names. File records are `{id,path,kind}`; `path` is display-only UTF-8 (lossy when necessary), and kind is `regular`, `symlink`, or `submodule`. Never resolve a file using a lossy display path. Area and file IDs differ across projects even for identical paths.

Revisions are `sha256:<64 hex digits>`. Schema/grouping/parser/resolver settings, project ID, source HEAD, raw membership, Git index entries, regular-file contents/executable bits, symlink target bytes, and the published analysis coverage/diagnostics/edges/evidence contribute. Observation time, filesystem timestamps, cache hits, session/provider state, selection, and placement do not contribute. Analysis timeout or budget outcomes can change the published result and its revision. Symlink targets are never followed, and submodule contents are not scanned; diagnostics identify those boundaries. Reads use descriptors opened relative to the repository root and refuse symlink parents. Repeated scans are sequential observations of an editable repository, not atomic filesystem snapshots; detectable HEAD/index/membership or in-file changes during a scan produce a refresh error.

V1 paging validates current Git inventory and descriptor-relative metadata within the existing two-inspection boundary and requires the current revision to equal the requested revision. It returns cached membership/evidence and rejects invalidation without reading source contents or rebuilding the graph. `limit` defaults to 200 and must be 1–200. Files are ordered by original relative path bytes. A page may contain fewer than `limit` to respect its byte budget, with a non-null `next_cursor` whenever records remain. Pass that cursor unchanged. It binds schema, project, revision, endpoint, owner area/edge, and offset; cross-scope cursors are rejected. `files` pages contain `schema_version`, `project_id`, `revision`, `area_id`, `files`, `total_count`, and `next_cursor`. Evidence pages use `edge_id` and `evidence` instead of `area_id` and `files`. Unknown owners produce an error; the inventory adapter has no evidence owner to page.

Limits are 50,000 paths, 4 MiB Git listings, 4,000 areas, 16 MiB per regular-file fingerprint, 64 MiB fingerprint bytes per scan (including symlink targets), a 15-second scan budget, 1 MiB overview JSON, 256 KiB page JSON, and 16 KiB cursors. All graph responses remain below the Swift bridge's 8 MiB frame limit, including RPC overhead. Budget exhaustion returns an `operation_failed` error with an explicit limit message, without dropping graph content or closing the bridge. Stale revisions return an error requesting an overview refresh. Repository identity checks use the existing source root/common-directory boundary.

These are illustrative shape examples; use the real returned revision/IDs when paging:

```json
{"schema_version":1,"project_id":"11111111-1111-4111-8111-111111111111","revision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","observed_at":1790960000000,"head_commit":"0123456789012345678901234567890123456789","coverage":"inventory_only","supported_scope":"Directory inventory only; no dependency analysis.","diagnostics":[{"code":"dependency_analysis_unavailable","count":1,"message":"No imports were analyzed."}],"file_count":1,"areas":[{"id":"dir:11111111-1111-4111-8111-111111111111:c3JjL2NsaWVudA","name":"src/client","kind":"directory","file_count":1}],"edges":[]}
{"schema_version":1,"project_id":"11111111-1111-4111-8111-111111111111","revision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","area_id":"dir:11111111-1111-4111-8111-111111111111:c3JjL2NsaWVudA","files":[{"id":"file:11111111-1111-4111-8111-111111111111:c3JjL2NsaWVudC9hcHAuanM","path":"src/client/app.js","kind":"regular"}],"total_count":1,"next_cursor":null}
```

The dependency shape is an edge `{id,source_area_id,target_area_id,kind,evidence_count,evidence_sample}` directed from importer to imported area. A bounded sample or paged evidence item is `{id,source_file_id,source_location,import_specifier,target_file_id,resolver_kind}`. `source_location` is null when unavailable, otherwise `{line,column}` with one-based positions; G06 columns count UTF-8 bytes and point at the specifier's opening quote. Lines recognize LF, CR, CRLF as one break, U+2028, and U+2029, following [JavaScript line terminators](https://tc39.es/ecma262/multipage/ecmascript-language-lexical-grammar.html#sec-line-terminators). Evidence pages carry the same revision/cursor fields as file pages. G06 uses `kind: "import"`, `resolver_kind: "relative_explicit"`, and at most three samples per edge. Evidence ordering is raw source-path order, then specifier position. Edge IDs hash the importer/imported area identities and kind under `edge:<project UUID>:`; evidence IDs hash project/source/target/specifier/byte position under `evidence:<project UUID>:`. Changed content preserves edge IDs when endpoints remain the same. References within the same area remain available as evidence records; the future canvas must suppress their overview self-loop and expose them in area detail.

### G06 JavaScript adapter, extended by G10-D

The original G06 exact JavaScript adapter is extended by the G10-D web adapter below. Existing evidence identities and optional-field decoding remain compatible; current analysis settings invalidate earlier parser caches. Import edges still use the `import` kind, while explicit type imports and web resource references have distinct kinds. The adapter observes syntax and configuration, without certifying successful compilation or execution.

Parsing consumes the same captured bytes used for the file's content fingerprint. Parse results alone are cached process-wide by content fingerprint plus pinned parser/grammar/resolver settings, bounded to 256 entries and 16 MiB accounting; resolution and aggregation rebuild from current membership each scan. Source root identity/HEAD/index/membership are checked after aggregation and serialization, immediately before publishing, so detectable moves/deletions late in the scan reject the result. Session snapshots/provider state do not invoke the parser. No package scripts, repository code, external resolvers, or project dependency downloads are run.

Additional analysis limits are 1 MiB per source, 32 MiB source bytes per scan (including cache hits), 50,000 attempted static references, 32 MiB serialized evidence, 200,000 visited syntax nodes per file, 4 KiB string tokens, a three-second analysis window, and 100 ms per parse/traversal. Analysis limits return `partial` coverage and explicit omission counts while retaining the folder inventory and already resolved evidence. Overview publication preserves inventory and deterministically omits dependency edges that exceed the 1 MiB response budget, with `dependency_overview_budget`; omitted edges have no pageable owner in that generation. The earlier fingerprint/listing/area/overall-scan limits still return operation errors. The 32 MiB parsing budget is deliberately below the separate 64 MiB fingerprint budget so parser exhaustion can be reported as partial coverage. Cached results and actively edited files do not establish an atomic filesystem snapshot.

## Observed Claude state

The PTY supervisor owns a private local Unix datagram socket and temporary Claude plugin. Hooks forward only event/session/tool identities and bounded failure categories, excluding prompts, tool inputs, transcripts, and responses. Accepted events reduce into `connecting`, `ready`, `working`, `approval`, `input`, `review`, and `error`. Outstanding identified tool requests survive unrelated tool completions. A subagent Stop cannot finish the parent turn. Initial connection, ready state, requests, finished responses, and failed turns surface attention; user prompt submission clears resolved attention. These states are independent of process lifecycle and do not certify successful task completion. Hook delivery is best effort, and policy can disable plugins; the terminal remains authoritative.

## Retained graph schema v2 (G10-A)

Transport stays v1. `hello.capabilities` includes `project_graph_generations`. After negotiating that capability, clients add optional `schema_version: 2` to the three graph requests; omission still selects v1. Unsupported versions are errors. `project.graph` additionally accepts optional Boolean `refresh` (default false); true requests full content reconciliation, not just UI queue reprioritization. No provider is launched and no repository build/scripts run.

V2 overview retains the v1 inventory/analysis fields and adds:

- `generation`: immutable published content identity, currently equal to `revision`. `observed_at` is the publication observation and stays stable for that generation; v1 continues reporting the current observation time.
- `configuration_revision`: the authoritative decimal grouping revision (initially `"0"` in G10-B). Older G10-A cached generations can carry `directory-v1`; current overviews reaggregate them before publication. It does not claim compiler target resolution or additional language adapters.
- `index_state`: `{state, error, cache_error, watching, watcher_errors, recovered_from_disk, retained_generations, last_scan: {read_files, reused_files, fingerprint_bytes}}`. State is `ready`, `refresh_pending` during a bounded notification burst, or `stale` after failed refresh with a last successful generation. `error` describes the refresh failure; `cache_error` describes durable-cache failure/rebuild independently. `recovered_from_disk` means this project cache was restored during the current runtime lifetime. Counters describe the last scan, not a promise of current provider activity.

V2 files/evidence requests address the supplied published revision even after the source changes. They validate registered root/common-directory identity but never enumerate/fingerprint/reparse source files. They return the same bounded page shapes with `schema_version: 2`; the opaque cursor envelope remains format v1, bound to project/revision/owner/endpoint/offset. At most two generations per cached project are retained; memory-budget eviction can retire the older generation sooner. Expired revisions return a visible error requiring a fresh overview. Returning to a still-retained content revision reuses its original publication, including `observed_at`. An uncached or removed project cannot retrieve orphan cache data. V1 pages retain current-revision semantics and reject stale source metadata.

The cache lives in `graph-cache-v1/` under this runtime's application-data directory, separate from `atlas.sqlite3` and ISO state. It contains only reconstructible fingerprints, parser/settings-keyed extracted references and published membership/evidence. Private 0600 files have a SHA-256 integrity header and are atomically replaced; the directory is 0700. File operations are anchored to open application-data/cache directory descriptors with no-follow opens and descriptor-relative create/rename/unlink. A replaced cache-directory path cannot redirect writes, change outside permissions or prune outside files. Cache payload format 2 also binds the registered project ID; older payload formats rebuild. Buffered writes retry on later overviews after a save failure, even if source metadata is unchanged. Invalid size/type/checksum/settings/repository identity triggers rebuilding. Eight resident project/watch entries, two inspection workers, two published generations per project, 2,048 dirty paths and a 64 MiB serialized per-project cache bound are enforced. Removal uses one maintenance worker and a bounded eight-item retirement queue; queued/in-progress retirements and admitted inspections may temporarily retain additional project references. A full removal queue leaves bounded tombstones for subsequent worker eviction. Removal never starts an unbounded helper thread or performs watcher/disk teardown on the control loop. Cache files are also pruned to eight across restarts. Cache errors never reset session storage and are accessible under Analysis coverage. Parsed source contents are not persisted.

Notifications are hints: arm before first indexing, coalesce 150 ms with a one-second maximum burst wait, promote watcher errors/loss/overflow to full reconciliation, and preserve arrivals during scanning. Only registered source roots and their Git common directories are watched in this step; session-workspace observation belongs to G11. Every overview checks Git identity, HEAD, index, tracked/nonignored inventory and descriptor-relative dev/inode/type/mode/size/mtime/ctime. Unchanged files reuse fingerprints/references; references are re-resolved against current membership. Reads remain no-follow and bounded. Full content reconciliation occurs on explicit refresh, watcher loss and after 60 seconds when an overview is requested. Runtime indexing is demand driven through the existing app-wide inspection scheduler; notifications do not create unbounded background scan jobs. Refresh failures preserve the last successful generation and its pages. Expensive scans, cache loading and writes execute outside the published-state and project-registry locks. A concurrent overview of a project being refreshed returns its published v2 snapshot with `refresh_pending`; a cold/legacy request without a usable publication receives a retryable refresh-in-progress error. Cached details continue using immutable snapshots during the refresh. V2 overview byte limits include runtime annotations. Source and agent workspace revisions/activity remain separate; this step adds neither agent event inference nor Git activity badges.

Native filesystem hints follow [notify 8.2 documentation](https://docs.rs/notify/8.2.0/notify/) and its [rescan contract](https://docs.rs/notify/8.2.0/notify/struct.Event.html#method.need_rescan). They do not establish that a repository is unchanged or that an agent performed a particular tool operation.

## Editable source grouping (G10-B)

`hello.capabilities` includes `project_graph_configuration`. Negotiate this before offering edits. Graph areas gain optional `parent_path` (folder context) and `origin` (`source_layout`, `directory_fallback`, `python_package`, `python_module_family`, `supabase_layout`, or `user`). Current graph generations use `grouping_settings: "source-groups-v3/python-packages-module-families/supabase-layout/sql/declared-roles-v1"`; `configuration_revision` is the authoritative decimal configuration revision, initially `"0"`. Historical v2 pages retain their original grouping. V1 pages reject a grouping revision that is no longer current. A captured older configuration cannot replace an already published newer one. A grouping-settings upgrade republishes membership and reaggregates retained extraction without invalidating the language parser caches.

Discovery uses Git's tracked/non-ignored inventory: nested package manifest locations, conventional source/module folders, and source branching inside large wrappers (at least 24 recognized source files, with at least two child branches containing three source files each). SQL and JavaScript `.mjs`/`.cjs` now count toward this folder heuristic; recognizing source organization does not establish dependency-analysis support. Python folders containing an inventoried `__init__.py` become boundaries even when small. Conventional `supabase/functions/<folder>` source folders (including shared code/tests) and `supabase/migrations` containing SQL form boundaries at root or inside a monorepo. Their marker/path inventory does not claim valid Python runtime packages, deployed functions, configured entrypoints or SQL dependencies. The conventions are informed by [Python modules/packages](https://docs.python.org/3/tutorial/modules.html), [Supabase function organization](https://supabase.com/docs/guides/functions/development-tips) and [Supabase migration locations](https://supabase.com/docs/guides/deployment/database-migrations).

Large flat Python packages additionally expose explicitly labeled **module filename families**: a folder with `__init__.py`, at least 12 direct non-initializer `.py` files, and at least two prefixes repeated in two or more files. ASCII Python identifier stems share their first underscore-delimited component (`catalog.py` and `catalog_pipeline.py`; `media_discovery.py` and `media_storage.py`). Private/dunder stems, `test`/`tests` prefixes and unsupported filename spellings retain folder grouping. Each family is `kind: "logical"`, `origin: "python_module_family"`, with a name such as `media modules` and its actual parent folder. Its stable identity is `module-family:<project UUID>:<unpadded base64url of raw parent/prefix bytes>`, distinct from real directory and user area IDs even when names coincide. Matching applies only to direct Python files; docs, sibling directories and unmatched modules remain in their folder areas. The inspector explains this filename heuristic; it does not label inferred architectural responsibilities. User primary overrides take precedence. Adding/removing files can cross the documented discovery thresholds; IDs of surviving groups remain stable, and retained generations keep their earlier memberships.

Hierarchy discovery is bounded to 128 path components, 16 MiB inventory path bytes, 16,384 source-folder prefixes and 8 MiB prefix bytes, with the scan deadline enforced. Family discovery uses those bounded inventory bytes and the existing 50,000-file/4,000-area graph limits. Limits fail explicitly while preserving the previous graph. Longest folder boundary wins; otherwise the existing directory fallback applies. Folder ancestry is shown on nodes and in the inspector. Manifest code is never evaluated. Language adapters separately establish relationships, which are reaggregated using actual primary membership. No AI, source import, repository script, package manager or build runs for grouping.

`project.graph.configuration({id})` returns `{revision,areas,memberships}`. `areas` maps stable user-created `logical:<project>:<UUID>` identities to names; automatic module families are reconstructible and absent from this authoritative user configuration. `memberships` maps opaque `file:<project>:<raw-path-base64url>` identities to user area identities; display paths are never used for mutation. Unknown/absent source paths remain stored and are displayed as unresolved after complete membership loading. New/unassigned files use automatic grouping. The overview reports `unresolved_memberships` when assignments refer to paths absent from the inventory.

`project.graph.configure({id,expected_revision,edit})` returns `{revision,created_area_id}`; the latter is the exact new logical identity for create and null otherwise. Edits are:

- `{op:"create",name}` (server creates the UUID), `{op:"rename",area_id,name}`, `{op:"delete",area_id}`.
- `{op:"assign",area_id,file_ids}` replaces each selected file's single primary assignment. `area_id:null` removes overrides. Up to 200 identities per edit; use the original opaque IDs.
- `{op:"reset"}` removes all user areas/overrides, retaining discovered grouping and all source files.

Delete removes the deleted area's overrides; reset/delete are deliberate metadata operations. Absent paths are otherwise retained across scans/restarts. Names are trimmed, 1–160 UTF-8 bytes, without control characters. Foreign project IDs, noncanonical base64, absolute/traversal/NUL paths, nonexistent logical endpoints and invalid batches fail without partial writes. Configuration has at most 500 logical areas, 50,000 overrides and 512 KiB serialized data. Request framing still limits each call to 64 KiB. Revisions increase through reset to avoid ABA conflicts. Any stale expected revision fails and requires an explicit reload; edits are never automatically retried with a newer revision.

Authoritative configuration uses the additive SQLite schema 2→3 table `graph_configuration`, separate from reconstructible graph cache files. Session/draft data and creation baselines are unchanged. Normal regroup refreshes reuse fingerprints/extracted references; explicit `refresh:true` retains its full-reconciliation meaning. The native editor uses the shared bounded inspection queue for source membership, and keeps incomplete/error states visible rather than treating missing pages as deleted files.


## Declared area roles (L03.A)

Negotiate `project_graph_declared_roles_v1` together with graph generations/configuration before offering role edits. `project.graph.configuration` optionally returns `roles`, an ID→role map. Omission means no declarations; empty maps are omitted on serialization for legacy strict-reader compatibility. Existing `areas`/`memberships` remain unchanged. The closed wire vocabulary is `application`, `service`, `module`, `storage`, `external_dependency`. These are explicit user annotations, not deployment, runtime calls, storage access or inferred architecture. External dependency annotation does not make local source members remote.

`edit:{op:"role",area_id,role}` changes a role; explicit `role:null` clears it. A missing/invalid role, stale expected revision, unknown/deleted/foreign ID, directory or automatic Python family fails without partial writes. Exact canonical `logical:<project>:<UUID>` identity must exist in the registered project's authoritative user-area map, including zero-file areas. Names are not identities. Rename preserves role; delete removes only that area's role; reset clears roles/areas/overrides while retaining optional compiler attachment. Roles cannot change source, membership, file/evidence/edge identity, sessions or creation baselines.

An annotated overview area projects `declared_role:{role:"service",provenance:"user"}`; unannotated areas omit it. New Core readers reject unsupported role/provenance or declaration on a non-user source group, showing unavailable graph data rather than inventing meaning. Legacy graph/config records decode without the new fields. Native grouping labels derive only from supported exact kind/origin; unknown/legacy grouping uses Source group with basis unavailable.

Persistent role maps are default-empty, at most 500 entries and must reference canonical owned authoritative areas. Unknown vocabulary, orphan/foreign roles, wrong types and over-512 KiB configuration are preserved and rejected before edits. Existing 64 KiB request, 512 KiB configuration, graph/retained-cache budgets and revision rules still apply. Role changes and the bumped grouping settings republish revision-bound overviews while reusing source extraction; old generations/pages remain immutable.

Historical runtimes with strict Configuration decoders reject a persisted nonempty `roles` field. They do not transparently support roles: grouping read/edit fails closed, other session/history/review data remains usable, and the original metadata is preserved for a new runtime. Clearing the last role omits the field and restores legacy configuration decoding. Never downgrade by stripping declarations or reset preserved unsupported data automatically. Test this with an actual hash-verified archived runtime, not a simulated decoder.

## Swift syntax and optional compiler evidence (G10-C)

Swift grammar 0.7.3 contributes `swift_type_reference` area edges from explicit nominal type syntax, with `resolver_kind: swift_unique_explicit_type`. Evidence retains the existing fields (`import_specifier` holds the type spelling for compatibility) and adds optional `target_location`, `module_evidence_file_id`, `target_module`, and `symbol_usr`. Locations use one-based lines/UTF-8 byte columns. Old clients may ignore these additions; new clients tolerate their absence. Literal SwiftPM targets/imported local dependencies and bounded Xcode source/synchronized-group membership establish local syntax scope. Matching filenames/folders alone do not. Xcode build-dependent qualified module naming and cross-target imports remain unresolved. Syntax does not certify successful compilation.

Swift captured bytes and retained extraction participate in analysis settings/content revisions. Reaggregation uses current primary area membership. Unsupported/conditional/unparsed/shadowed/ambiguous/unknown-target paths have explicit diagnostics; possible names in unparsed source block resolution conservatively. Swift coverage stays partial. Shared graph limits still apply, with Swift's separate bounded parsing/resolution/evidence limits described in the execution guide.

Only the exact `Package.swift` basename establishes literal SwiftPM membership; a sibling versioned `Package@swift-…swift` manifest withholds that package's scope because automatic indexing does not select a toolchain. Nested/associated/generic names block unqualified resolution throughout the observed module. Type references inside extension or inherited-type bodies require member lookup and are withheld. Unknown attached attributes may generate names: top-level attributes withhold target scope, while member attributes withhold the file's member references. Parser-error files still contribute no references; bounded member attributes cannot establish new top-level names. Diagnostics distinguish attached attributes and unsupported member lookup.

Xcode configuration checks include both project and target configurations. External xcconfig references, source-selection patterns that could affect Swift, custom roots/bridging settings, script phases, build rules, malformed lists and cyclic group traversal withhold membership. Literal source-selection patterns with a fixed non-Swift extension (for example `*.md`) do not affect Swift membership. Settings/includes/scripts are never evaluated. These checks can omit valid relationships and do not simulate an Xcode build.

`project.graph.configuration` optionally returns `swift_semantic`. `project.graph.configure` additionally accepts `edit: {op:"swift_semantic",snapshot:<object or null>}` using the same expected revision. Null removes the attachment; resetting grouping leaves it intact. Schema-1 snapshots contain `producer:"atlas-indexstoredb-v1"`, canonical `repository_root`, `head_commit`, `inventory_hash`, `omitted_references`, and `references`. Each reference has unpadded base64url raw relative `source_path`/`target_path`, positive `source_location`/`target_location`, `symbol_usr`, `symbol_name`, and `target_module`. Input is bounded to 128 records/56 KiB inside the existing 64 KiB request frame. Names/locations/raw paths and foreign/escaping identities are validated transactionally.

The inventory hash is SHA-256 of sorted raw relative paths, each followed by its kind and captured content digest, with every field prefixed by its eight-byte big-endian length. Regular-file content digests hash four-byte big-endian executable bits (`mode & 0o111`) followed by file bytes. Root/HEAD/inventory mismatch emits `swift_semantic_stale`; no compiler edges from that projection are published. A matching explicitly imported projection yields `swift_compiler_reference`, `resolver_kind: swift_indexstoredb_imported`, declaration positions/module/USR and `swift_semantic_imported`. Omitted-reference counts remain explicit and coverage stays partial. Historical v2 compiler evidence remains attached to its immutable generation after newer source becomes stale.

Conflicting records for the same source position and symbol USR are rejected transactionally. A matching-baseline artifact with absent/nonregular endpoints emits `swift_semantic_invalid_endpoints` and publishes no compiler edges. Exact duplicate occurrences remain deduplicated.

The producer label is not authentication. Atlas trusts the artifact explicitly selected by the user, and validates its local baseline; it does not independently verify the compiler or external build inputs. The optional IndexStoreDB exporter queries existing output, checks source/metadata freshness and uses a private temporary database. Automatic indexing never launches it, executes Package.swift or runs a repository build. Missing/stale compiler output and export-budget failures return explicit failure. See `Tools/SwiftCompilerEvidence/README.md` for opt-in export/attachment instructions.


## Python static import analysis (G10-E1)

Pinned Tree-sitter Python 0.25.0 extracts module-level unconditional `import` and `from` statements from `.py` files. Evidence uses existing `import` edges and `python_static_import` provenance, with one-based line/UTF-8 byte column and exact inventory-local module or regular-package initializer identities. This follows [Python import/package semantics](https://docs.python.org/3/reference/import.html) as a bounded static subset; it does not certify actual interpreter search paths, successful execution or installed package membership.

Resolution observes the repository root and conventional `src` layout when a `pyproject.toml` is present, or literal supported Hatch wheel package parents and setuptools empty-key package-dir/find-where roots. TOML is parsed as data only. Explicit declarations restrict target paths; Hatch declarations also restrict top-level package names, so a sibling under the same source root cannot inherit another package's declaration. The nearest inventoried pyproject/setup.py/setup.cfg separates nested project scopes. Legacy setup configuration, custom build backends/backend paths, unsupported filters/rewrites/hooks, invalid or nonregular manifests withhold their scope. Initializer/manifest proof is listed in `configuration_file_ids`. Every intermediate package requires an exact regular `__init__.py`; uncertain/custom-path initializers withhold resolution. Multiple roots owning a top-level name and same-path module/package collisions are ambiguous, including where only one root has the requested descendant. Relative imports cannot escape the regular package root. The static subset is informed by [Hatch's build mappings](https://hatch.pypa.io/latest/config/build/) and [setuptools package discovery](https://setuptools.pypa.io/en/latest/userguide/package_discovery.html), without running either backend.

`from package import name` establishes the base module/initializer relationship only: attributes, re-exports, star bindings and possible submodule names are not guessed. Namespace packages, conditional/function/class imports, dynamic loaders, observed custom import state, non-UTF-8 encoding, invalid/legacy syntax, unsafe configuration, ignored/missing/nonregular targets and external modules stay diagnosed. Import-state checks handle direct imported aliases and structured attributes such as `sys . path`, `sys.modules`, `sys.meta_path` and builtins import replacement; arbitrary alias/data flow is not evaluated. Encoding-cookie checks preserve physical CR/CRLF line semantics and reject conflicting UTF-8 BOM declarations. Comments/strings do not create imports. Known CPython 3.12 built-in/frozen names are conservatively reserved using [bootstrap modules](https://github.com/python/cpython/blob/v3.12.0/Modules/Setup.bootstrap.in), [built-in registration](https://github.com/python/cpython/blob/v3.12.0/Modules/config.c.in) and [frozen modules](https://github.com/python/cpython/blob/v3.12.0/Python/frozen.c); the adapter does not infer the installed interpreter or select same-name repository decoys. Python coverage is partial; no AI grouping is involved.

The adapter is bounded to 1 MiB/source, 32 MiB/source bytes including retained extraction, 50,000 retained/attempted imports across the adapter, 16 MiB evidence, 200,000 syntax nodes/file, 100 ms/parse, three seconds/adapter, 512 configuration boundaries, 128 roots/configuration and two million resolution operations. Manifest parsing is limited to 64 KiB. Time-limited or reference-truncated extraction is not persisted as a completed parse. Adapter settings invalidate earlier disk caches; cached references re-resolve against current inventory/membership without rereading unchanged source, and old published evidence remains pageable. No Python interpreter, package manager, setup/build configuration or repository code is executed.

## Web syntax and static local resolution (G10-D)

The adapter pins JavaScript grammar 0.25.0, TypeScript/TSX 0.23.2, HTML 0.23.2 and CSS 0.25.0 on Tree-sitter 0.26.3. Supported sources are `.js`, `.mjs`, `.cjs`, `.jsx`, `.ts`, `.tsx`, `.mts`, `.cts`, `.html`, `.htm` and `.css`. Top-level literal ES imports/re-exports retain `import`; declarations and named bindings explicitly marked type-only use `type_import`. G10-D1 adds the CommonJS file-input subset below. Dynamic imports, import assignments, import attributes and ambient/nested module declarations remain unsupported or withheld. Type-only classification observes explicit syntax, rather than inferring usage, following [TypeScript's module syntax](https://www.typescriptlang.org/docs/handbook/modules/reference.html#type-only-imports-and-exports).

### Literal CommonJS file inputs (G10-D1)

Direct one-string `require()` calls in `.cjs` or non-module `.js` are observed when used as a top-level standalone statement or direct variable initializer, including destructuring. Syntax comments are allowed around the argument; its one-based line/UTF-8 byte column points to the opening quote. The edge kind is `commonjs_require`, displayed as **CommonJS file input** in the Imports category. This identifies a source-observed local file input, without certifying successful execution, addon loading, transpiler availability or exports.

Binding exclusion deliberately applies to the whole file: any `require` identifier/property/shorthand outside a direct call, escaped identifier, wrapper arguments, eval/with, ES import/export, await or import-meta syntax withholds its CommonJS candidates with `commonjs_binding_unsupported`. This may withhold an otherwise independent call when an unrelated nested function binds require; the index does not guess loader ownership. Other dialects emit `commonjs_format_unsupported`. Optional, parenthesized, member/helper, nested/conditional/computed/template/spread/extra-argument calls and import assignments remain outside this subset. CommonJS exports and loader helpers retain `commonjs_unsupported`; successful file inputs do not erase those omissions.

For `.js`, the nearest inventoried `package.json` must parse and its type must be absent or `commonjs`. Invalid/unavailable metadata withholds the call; `module` and other type values emit `commonjs_format_unsupported`. That manifest's identity is retained in `configuration_file_ids`. `.cjs` establishes the source loader format independently of package type. Configuration outside the registered inventory is not inspected. These source rules follow the static subset of [Node's CommonJS format and file-loading rules](https://nodejs.org/api/modules.html); ambient runtime flags/custom loaders and cross-format runtime success are not established.

Only `./` and `../` requests are supported. Lookup requires the exact regular inventoried file (`commonjs_relative_exact`). Missing exact inputs emit `commonjs_file_search_unsupported`: extension searching needs proof that ignored higher-priority candidates are absent, which this inventory does not provide. Exact extensionless files and explicitly named TypeScript/resource files are inputs; TypeScript extension substitution, aliases and compiler configuration do not redirect this loader. Symlink/gitlink targets remain unresolved. Directory package/main/index requests emit `commonjs_directory_unsupported`; bare/private packages emit `commonjs_package_unsupported`. Missing, ignored, unsafe and root-escaping inputs remain unresolved. Unlike ES URLs, `?` and `#` are literal filename characters; they are never stripped or marked as plugin output.

Existing parsing, source-byte, node, record, evidence, time and resolver-work limits apply. Parsed settings advance to `web-v4/commonjs-format-in-resolver-v2`. Grammar/content caches retain syntax independently of file extension; the resolver applies source-format eligibility for each source identity. Identical `.mjs` and `.cjs` bytes therefore cannot share a cached format omission. Precise supported upgrades from the preceding web-v2 and initial D1 web-v3 combined adapter settings retain immutable generations and unaffected extractions. Files with former CommonJS diagnostics or extracted CommonJS inputs are reread/reparsed before publication, repairing any format-contaminated extraction. Other incompatible settings still rebuild. This upgrade does not change authoritative session storage, workspace baselines or provider permissions. Older edge readers retain the new string kind as an unknown relationship; the updated native taxonomy presents its exact-file provenance.

### Existing web resolution

HTML observes literal external script, stylesheet and selected media/image resource attributes (`html_script`, `html_stylesheet`, `html_asset`). A base element withholds the file's resource resolution. Duplicate attributes, undecodable or data script types, legacy language attributes without a type, unknown entity encodings and srcset remain explicit omissions; inline scripts/styles are not evaluated. CSS observes import strings/URLs in the initial top-level import region and literal URLs inside declarations (`css_import`, `css_asset`). Namespace URLs, feature-query URLs, late/nested imports and computed URLs remain explicit omissions. Import-region detection is linear; query URLs within an import do not become additional imported files. A bounded lexical adaptation permits ordinary unquoted relative URLs rejected by the pinned CSS grammar: validated URL token contents are masked with equal-length identifiers for parsing, then extracted exclusively from original bytes and positions. This is a static subset informed by [CSS URL tokenization](https://www.w3.org/TR/css-syntax-3/#consume-url-token) and [HTML script types](https://html.spec.whatwg.org/multipage/scripting.html#the-script-element), not a browser implementation.

JS imports keep exact relative-file resolution by default. TypeScript substitutes supported JS/JSX extensions with source/declaration extensions in documented priority order, including literal package exports and private imports; JSX lookup prefers TSX before TS. This models a bounded source lookup, not compiler validation. Extension/index searches require explicit supported `moduleResolution` settings (`bundler`, `node`/`node10`); directory package entry resolution remains omitted. Static nearest `tsconfig.json`/`jsconfig.json` scopes support JSONC comments/trailing commas, relative inheritance, base URLs and exact/single-star paths. Exact aliases precede wildcard aliases; longer prefixes precede shorter ones; target arrays are tried in order and do not bypass a nonregular target. Configuration files retain their original scope bases through inheritance. Unsupported project references, external/cyclic inheritance, compiler plugins, rootDirs, moduleSuffixes, custom conditions, ambiguous default configurations or scope patterns withhold configuration-dependent resolution. Unsupported or unreadable configuration also withholds ordinary exact module imports, because options such as moduleSuffixes can redirect those spellings. Empty moduleSuffixes is unsupported as well. Output-directory settings only withhold package self/private-import remapping; ordinary relative/alias imports remain available. Explicitly disabled package lookup flags remain unsupported. These are Atlas's supported subsets of [TypeScript resolution](https://www.typescriptlang.org/docs/handbook/modules/reference.html#paths).

Package resolution needs inventoried manifests and declared workspace membership. Supports exact literal workspace directories (including a leading `./`) or bounded path globs; literal directories do not include nested packages. Requires an explicit workspace/file dependency or exact matching local version for workspace references; also supports self-reference and literal private import maps. Literal exports/subpaths or supported unambiguous main/type entries identify existing regular files inside the package. Duplicate names, unsupported version ranges, conditional/patterned entry resolution, browser overrides, malformed/mixed export maps, escaping/invalid package paths, invalid `#`/`#/` private names and external packages remain unresolved. Version-specific type maps without exports, and exports/imports under an explicit legacy node/node10 resolution mode, are withheld. Applicable configuration files are included in package proof alongside manifests. This is a conservative static subset of [npm workspace declarations](https://docs.npmjs.com/cli/v11/using-npm/workspaces/) and [Node package entry rules](https://nodejs.org/api/packages.html), without installing or evaluating packages.

Evidence adds optional `configuration_file_ids` and `specifier_suffix`; older clients can ignore them and new clients tolerate their absence. Proof lists the actual config/manifest file identities needed for an alias or package reference. HTML/CSS URL suffixes remain intact while local file lookup uses the path component. JS `?raw`/`?url` imports identify `resource_input`; other literal relative module query/fragment URLs identify `module_url_reference`. Both preserve the original decoded spelling and emit `web_query_input_unverified`: plugin output and server responses are not verified. URL percent/backslash normalization, control characters, surrounding spaces, unsafe paths and root/external URLs do not establish file relationships. Resource URL empty segments and directory endings are not collapsed onto local files. Suffix imports require the exact inventoried input path; they do not perform extension substitution.

Extraction and config values reuse the existing captured bytes, parser cache, immutable evidence pages and primary-area reaggregation. JSON/JSONC capture is bounded to the same source budgets; parsing retains only configuration fields used by this adapter and rejects duplicate keys, depth over 32, arrays/maps over 512 and strings over 4096 bytes. Required metadata over 64 KiB is unavailable. Resolution additionally caps 500 configuration profiles (including recursive unwind/error entries), 16 inheritance levels (including cached bases), 128 alias/scope/workspace patterns, eight alias targets, 500 workspace manifests, two million operations and a per-scan result cache of 512 entries/1 MiB. Source, time, record, evidence and graph publication limits continue to apply. Source/config edits and restored mtime invalidate generations; regrouping does not reread unchanged files. No package manager, configuration code, repository script or build runs during indexing. Coverage is partial whenever a relevant omission or budget is diagnosed.

## Observed scope coverage v1 (G10-H2)

`hello.capabilities` adds `project_graph_scope_coverage_v1`. A client that negotiates this capability and retained graph schema 2 may add `coverage_version: 1` to **project.graph only**. Unsupported coverage versions, or coverage requested with schema 1, fail explicitly. An overview without this option omits `scope_coverage`; existing graph, membership and evidence fields remain compatible. The native client negotiates the option and shows the legacy supported-scope text when the capability/report is absent.

`scope_coverage` contains `version`, optional opaque aggregation `settings`, `revision`, `file_count`, `omitted_file_count`, `truncated`, `diagnostic_attribution_incomplete`, and `scopes`. Its revision equals the enclosing published graph generation. A scope has an opaque project-namespaced `id`, a display-only `path` (`.` for repository root), sampled `configuration_file_ids`, `configuration_samples_truncated`, and `languages`. Each language entry has `id`, `name`, `status`, `supported_scope`, `file_count`, `nonregular_count`, `verified_reference_count`, and `diagnostics: [{code,count,category,message}]`.

Scope membership follows the nearest observed configuration directory, independently of map area membership and user overrides. Observed boundaries include package.json, pyproject.toml, setup.py/setup.cfg, Cargo.toml, go.mod/go.work, Package.swift and Package@swift-*.swift, Xcode project.pbxproj, Maven/Gradle, .NET project/solution files and tsconfig/jsconfig. These are location observations, not claims that a manifest was valid, executed, built, or that every language adapter uses that boundary for resolution. Xcode configuration is attributed to the enclosing project directory. Unconfigured files remain at repository root. Configuration samples use opaque file identities and never reopen lossy display paths.

File types are classified from actual basename extensions in the retained eligible Git inventory; an extensionless file named `py`, `js` or `swift` stays in other-file inventory. `setup.py` remains Python source while also identifying an observed configuration boundary; its existing unsupported-legacy-configuration diagnostic explains why resolution is withheld. JavaScript, TypeScript/JSX/TSX, HTML, CSS, Python and Swift report `partial` (native label **Static subset**) even if all encountered supported forms resolve. Their entries describe the implemented subset; they do not certify semantic completeness. Go, Rust, Java/Kotlin, C#/F#, C/C++/Objective-C, Ruby/PHP, SQL, notebooks, infrastructure/configuration languages, Vue/Svelte source, Python stubs and shell scripts currently report `inventory_only`. Configuration, documentation and other/extensionless files also remain inspectable inventory. If explicitly attached compiler evidence has a configuration file as its source, that entry reports `partial` and its retained reference count; pruning all such records restores its inventory-only status. This is a file-type summary, not a framework/project detector. No percentage of semantic coverage is reported.

`verified_reference_count` counts outgoing evidence actually retained in the published graph, including references within an area. Scoped diagnostics attribute existing adapter omissions to known source files: unsupported forms, unresolved references, parse/configuration failures and limits. They do not change resolver decisions or aggregate project diagnostics. Global limitations that lack a source remain explicitly project-wide; attribution exhaustion is separately flagged. Unsupported languages receive an explanation rather than fabricated unresolved-reference counts. Inventory includes symlink/submodule entries without following their contents. Index freshness remains the independent `index_state`: a failed scan retains the previous generation's coverage and labels it stale rather than describing unseen current files.

Reporting is bounded to 256 scopes, 32 configuration samples per scope, 32 diagnostic codes per scope/language, and 64 KiB including reserved revision/header headroom. Excess scope files are counted in `omitted_file_count` and remain in graph membership; reported language counts plus omitted files equal `file_count`. Each adapter's diagnostic sidecar is capped at 4,096 source paths, 32 codes per path and 1 MiB attribution accounting. Reports share the existing 1 MiB overview budget; unusually dense graphs may publish fewer edges with the existing explicit `dependency_overview_budget` warning. Reference counts are recomputed after edge pruning. This does not expand the source/parser/evidence limits.

The current coverage aggregation marker is `observed-scope-v4/go-local-package-inputs`. Its JavaScript description includes the supported exact CommonJS inputs and distinguishes omitted loading forms. This marker refreshes older cached descriptions independently of syntax extraction.

Coverage content participates in the generation fingerprint before its own revision is bound. Earlier cache files lacking coverage v1 or the current aggregation settings trigger reaggregation from retained extraction without requiring source rereads solely for this upgrade. The reporting settings can change independently of parser settings; debounce does not defer a required reporting upgrade. Older v1 coverage readers may ignore the additive settings field. Existing area/file identities and parser settings are preserved. Configuration edits, invalidation, failed scans, retained pages and restart follow the same generation rules as schema 2. The native decoder rejects a coverage version/generation/project/count mismatch, unknown v1 statuses/categories, duplicate metadata identities/codes, known-field serialization above 64 KiB or metadata outside the declared collection bounds. A truncated summary reads “Coverage details limited”; omitted detail never labels a nonempty inventory empty. Source-attributed Swift parse warnings survive a subsequent scope-budget failure even when all resolution is withheld.


## Go local package inputs (G10-E2)

Pinned Tree-sitter Go 0.25.0 observes top-level literal imports and package declarations. `go_import` edges use `go_local_package_member` evidence: each import names every eligible observed source member of its local target package, with one-based line/UTF-8 byte columns, the target package declaration, `target_module` package name and sorted source/target go.mod plus go.work identities. This is package membership in observed inventory, not a symbol reference, compiler-selected build or successful execution. Rules follow the [Go module/workspace reference](https://go.dev/ref/mod), [import declaration syntax](https://go.dev/ref/spec#Import_declarations) and [build constraints](https://pkg.go.dev/cmd/go#hdr-Build_constraints) as an intentionally limited static subset.

Same-module paths require the nearest observed regular go.mod. Other modules require explicit literal use membership in the source's nearest observed go.work, with all members available and non-overlapping module names. Nested module boundaries prevent outer-module imports from claiming inner-package files. Module/go/toolchain and literal require directives are accepted; unknown directives, replacements/exclusions, malformed/duplicate scopes and unavailable manifests withhold resolution. This version accepts only canonical numeric release require versions whose major matches the module path (including /v2 and gopkg.in .vN), safe ASCII import/module paths and literal in-repository workspace paths; unsupported escapes, prerelease/pseudo/+incompatible versions, gopkg.in -unstable forms and parent/outside use paths remain omissions. The string subset rejects JSON-only escaped slashes and surrogate pairs before decoding, following [Go string escape rules](https://go.dev/ref/spec#String_literals). Non-domain module prefixes other than example/test/fixture are withheld to avoid standard-library collisions. Standard/external imports are never fetched.

Packages need one non-main/non-underscore package name among all active observed members. Nonregular, malformed, unavailable, cgo or build-conditioned members withhold the target package. Test files and dot/underscore-prefixed files/directories remain inventory but do not establish package membership. Known platform filename suffixes and build tags are not evaluated. Every internal ancestry boundary is checked against the importer’s module-qualified import path, including internal components inside module names, following [Go’s module-aware internal rule](https://go.dev/src/cmd/go/internal/load/pkg.go). Disk nesting alone grants no access. Vendor components in both full source and target paths (including workspace roots) and self-imports remain omissions. Legacy +build directives with optional, repeated or tab whitespace are withheld, following [Go’s constraint recognition](https://go.dev/src/go/build/constraint/expr.go). Configuration, omission and input bounds are published in generation-bound Go coverage; coverage is always partial. Ignored/generated files, build environment overrides, overlays, global workspace settings and toolchain validation are outside the evidence contract. No Go program, command, manifest, build or dependency installation executes.

Limits are 1 MiB/source, 64 KiB/manifest, 32 MiB input, 512 configurations, 50,000 retained imports/evidence items, 16 MiB evidence, 200,000 syntax nodes, 3 seconds/adapter, 100 ms/source and 2,000,000 resolution work units. Existing overview, detail-page, storage and diagnostic-attribution bounds remain. Extraction settings use go-v2; the exact initial go-v1 combined settings invalidate Go extraction only, reread eligible Go inputs once and retain unrelated extraction and historical pages. Module version validation follows the numeric subset of [Go module path-major matching](https://go.dev/src/cmd/vendor/golang.org/x/mod/module/module.go). The Go suffix remains independently identified; exact known pre-Go combined settings retain immutable historical pages and unaffected web/Python/Swift observations. Newly supported regular Go inputs at or below the parse size limit are reread once because older inventory caches did not retain their source bytes. Scope aggregation advances independently to observed-scope-v4; prior published reports remain tied to their generations. Public transport, graph and coverage versions stay compatible.


## Rust local module/crate inputs (G10-E3)

Pinned Tree-sitter Rust 0.24.2 observes file-backed top-level module declarations and simple use paths in explicit-edition (2018/2021/2024) conventional Cargo packages. `rust_module` / `rust_file_module` names an observed regular name.rs or name/mod.rs. `rust_use` / `rust_qualified_module_input` names the longest proven crate/self/super file-module prefix; trailing items and visibility remain unverified. `rust_use` / `rust_local_crate_input` names the exact conventional src/lib.rs root of a literal local Cargo path dependency. These are source inputs; they do not establish symbol definitions, compiled crate membership or successful builds. Rules derive from the [Rust module reference](https://doc.rust-lang.org/reference/items/modules.html), [use declarations](https://doc.rust-lang.org/reference/items/use-declarations.html), [Cargo targets](https://doc.rust-lang.org/cargo/reference/cargo-targets.html) and [path dependencies](https://doc.rust-lang.org/cargo/reference/specifying-dependencies.html).

Module ownership starts at supported src/lib.rs/src/main.rs and follows declared external modules. Both observed module candidates, shared binary/library ownership, duplicate bindings, nonregular/malformed targets and nested Cargo boundaries withhold relationships. Nested module files use their logical module directory, including mod.rs and non-mod.rs layouts. Inline/unsafe/nested modules, attributes, conditional configuration, macros and extern crate withhold affected files. Function/block imports and grouped/glob/unsupported paths are diagnosed. Qualified uses retain only a proven module prefix; no item/re-export/trait/method lookup is attempted. Bare local dependency uses are supported only in crate-root files without observed binding collisions. Absolute dependency paths remain independent of those local bindings. std/core/alloc and external names never select local decoys.

Cargo parsing is a 64 KiB literal TOML subset: package name/version/explicit edition/build=false, dependencies path/package pairs (including explicit renaming) and unresolved external version strings, and workspace literal members/resolver 2 or 3. Unknown target/feature/patch/replacement/inheritance/custom configuration is withheld. Unsupported or unavailable ancestor manifests remain boundaries rather than disappearing. A build.rs observation blocks its package unless explicitly disabled; observed ancestor .cargo/config and .cargo/config.toml also block resolution. Workspace members must be explicit, available supported packages. Dependency paths normalize bounded ASCII relative components within the repository; target package names must match. Ignored competing files, generated/build/environment inputs and toolchain settings are not proven. Indexing never invokes Cargo, rustc, a build script, repository program or dependency fetch.

Evidence uses one-based line/UTF-8 byte columns at the declared module name or use path; targets are exact retained file identities. `target_module` describes the proven module prefix or dependency crate binding. `configuration_file_ids` retain source/target Cargo manifests, workspace proof and module declaration chain files. `module_evidence_file_id` identifies the actual parent declaration file for local file modules. A declaration in another file is not mislabeled as a location within the target, so target_location remains absent. Crate roots have manifest proof. Native Imports labels distinguish Rust module/use inputs and explicitly state build/item uncertainty.

Limits: 1 MiB/source, 64 KiB/manifest, 32 MiB scan input, 512 configurations, 50,000 retained references/inputs/evidence, 16 MiB pending inputs and serialized evidence, 200,000 syntax nodes, 3 seconds/adapter, 100 ms/source, depth 64, 20,000 module contexts and two million work units. Coverage is partial and source-attributed omissions have Rust-specific messages. An incomplete ownership walk withholds all Rust relationships: unvisited declarations could establish additional owners. Cargo package versions and external version requirements must parse using pinned semver 1.0.28; external dependencies remain unresolved. Unsupported import aliases are omitted even on absolute paths. Parser settings advance to rust-v2; the exact initial rust-v1 combined settings invalidate only Rust/Cargo extraction, preserving historical generations and unrelated analysis. Exact known pre-Rust combined settings similarly reread newly supported eligible inputs once. Older Go/CommonJS and coverage migrations remain exact known cases. Coverage aggregation advances to observed-scope-v5/rust-local-inputs-and-omissions; public transport/graph/coverage versions remain 1/2/1.


### Requested task context (G11-F)

`requested_scope` is optional on draft/save and session/start and on returned draft/session records. Missing or null means unscoped. Its shape is `{"project_id":"<registered project>","areas":[{"id":"<project-namespaced area ID>","name":"<captured name>"}]}`. It contains 1–16 distinct area IDs, at most 16 KiB serialized metadata, IDs up to 4,096 UTF-8 bytes and names up to 256 UTF-8 bytes. Only `dir`, `logical` and `module-family` namespaces with the exact project owner and a nonempty ASCII alphanumeric/underscore/hyphen suffix are accepted. Names must be nonempty and contain no control characters. These are captured user-requested IDs/names, not proof of current graph membership or a file-access boundary.

Draft text preserves its exact literal whitespace. Draft and scope are saved/deleted atomically using `drafts` and the existing `metadata` key `draft_scope:<draft ID>`; database schema remains 4. Session scope is immutable launch context in the existing JSON record. Area rename/removal never rewrites it. Native details resolve availability against exact current project/area IDs and retain historical names.

For observed Claude/Codex launches with scope, the runtime appends `\n\nAtlas requested areas (context only; file access is unrestricted):\n` followed by compact JSON of the captured area array to the exact user instructions. The resulting optional `effective_prompt` is persisted on the session and used as one literal provider argument. Session-ID retries compare scope and the recomputed effective prompt alongside the existing launch identity; linked-draft activation must also match scope. Neither field is inferred from touched files. Generic terminal launches retain scope in Atlas without automatically sending instructions and omit effective_prompt. Legacy unscoped records omit these fields; transport/activity/graph versions, provider trust and permissions are unchanged. Downgrade editing of new scoped records is not an acceptance guarantee.

## Explicit legacy workspace adoption

Negotiate `workspace_legacy_adoption_v1` before `session.workspace.adopt {id}`.
Existing `session.workspace.reconcile` never adopts. The two-slot owned worker
reserves only the exact stopped/exited/failed/interrupted Session, rejects a live
runner, merge/recovery or duplicate recovery, and drains before runtime lease
release. Other live input/Stop remains available.

A valid existing registered repository binding, exact private workspaces/SessionUUID
path, atlas/SessionUUID branch, ISO Locked entry and actual Locked Git registration
must agree. Any owner (including malformed/null/future/foreign) is refused unless
retrying this same frozen adoption intent. Creating/incomplete work is refused.
Existing baseline/proof survives; absent baseline comes only from the original
ISO commit, absent proof is captured once on this explicit action as current identity.
Today's advanced HEAD and dirty retained work never replace the creation baseline.
No provider, setup, source/ref write, launch, unlock, removal or sweep occurs.

FULL/IMMEDIATE SQLite atomically freezes additive baseline/proof and version1
`workspace_adoption:{SessionUUID}` before ISO changes. It stores exact original
ownerless entry, proposed owner, repository and worktree proof; bounded64KiB,
unknown/invalid/future intents retained. Session/ISO unknown fields, legacy UUID/date
and events/output survive. Revalidate original pinned DB/WAL/SHM, Session,
registered binding, intent, filesystem and actual Git lock under common then state
locks before payload/staging/rename. ISO adds only the absent owner. Prepared retry
accepts only the frozen original entry or its exact proposed-owner form; no proof
recapture. Completion persists durably; repeated completed adoption is a nonmutating
no-op without writable locks. Startup never automatically replays. Conflicting
already-owned reconciliation intent refuses. Response `{version:1,session_id,
kind:"adopted",mutation_performed,base_commit}` confers no cleanup authority.
Namespace checks are bounded rather than atomic against arbitrary external changes.


## Explicit incomplete creation annotation

Negotiate `workspace_incomplete_annotation_v1` before
`session.workspace.record_incomplete {id}`. This separate explicit action records
an incomplete owned Creating attempt for a stopped/exited/failed/interrupted
Session. It uses the same bounded two-slot worker, exact-session reservation,
merge/live-runner exclusions and retained-operation shutdown drain as recovery.
Read-only `session.workspace.inspect` continues reporting current evidence; a
recorded annotation never overrides conflicts or grants ownership/cleanup.

Require the original registered repository, exact supported Creating owner,
Session/private path/branch/base agreement and missing checkout or missing exact
Git registration. Materialized or Locked work, ownerless/foreign/future/corrupt
metadata, contradictory registration, existing historical worktree proof and
adoption/reconciliation intents refuse unchanged. Baseline objects must remain
valid original commits; no moving HEAD is recovered. An existing partial directory
may be captured only as current diagnostic identity, never historical ownership.

Under checked common then existing ISO state locks, revalidate pinned original
SQLite/WAL/SHM, raw Session/project evidence, exact ISO owner/entry, original
current diagnostic directory and Git observations. A single FULL/IMMEDIATE
transaction inserts only bounded version1 `workspace_incomplete:{SessionUUID}`
metadata (original raw Session/owner/entry/repository and diagnostic observation,
`state:recorded`). No Session/base/worktree binding, ISO lifecycle/state, checkout,
ref or source files change. State/common lock bookkeeping can change on the first
explicit recording; a supported unchanged repeat is a true no-op, including lock
payloads. Future/oversized/corrupt/changed annotations remain intact and refuse.
Failure never removes partial files or recreates absent paths. Restart/downgrade
retain the annotation, never replay it or start a provider. The result reports
`kind:incomplete`, `annotation_recorded:true`, `mutation_performed`, a diagnostic
reason and `cleanup_authorized:false`. Native recovery controls remain separate.

## Advisory workspace cleanup preview

Negotiate `workspace_cleanup_preview_v1` before explicitly requesting
`session.workspace.cleanup.preview {id,target_ref}`. Unknown parameters refuse.
The exact historical stopped/exited/failed/interrupted Session must have no live
runner/preparation or competing merge/recovery. The two-slot owned read-only pool
keeps terminal input/Stop available. Core shares retained workspace admission:
at most two actual requests, same-session exclusion, nonfatal local deadlines,
and reservations retained until the actual response or connection closure.
Unsupported capability or invalid target sends no request.

The bounded 32 KiB version 1 report contains `session_id`, original `workspace`,
`branch`, immutable `base_commit`, observed `workspace_head`, exact `target_ref`
and `target_commit`, `kind` (`ready`, `refused`, `unavailable`), `eligible`,
`reason`, bounded `message`, and `observed_at`. Commit evidence may be null on a
refusal/unavailable result. Ready requires all three exact commit OIDs and reason
`clean_integrated_owned`. Every report has `mutation_performed:false` and
`cleanup_authorized:false`; no preview value authorizes later removal.

Require original registered repository/worktree bindings, exact Atlas owner/data
and retained ISO Locked entry, actual original Git registration and exact Atlas
retention lock reason. Both the target and workspace branch must be direct local
refs; symbolic branch redirects, including local aliases to remote refs, refuse.
Use original commit objects/ancestry, excluding Git replacement refs and legacy
graft parent overrides. Compare owner execute permission with Git canonical index mode;
other/group execute cannot replace missing owner permission, including when
core.filemode hides the change. Prove exact clean tracked contents/index/modes, account for untracked/ignored and
empty directories, retain creation ancestry and prove HEAD integrated into the
explicit local target commit. Dirty, unmerged, symlink/shared/special/nested,
submodule/sparse/index-flag, operation/lock, filter or missing/future/conflicting
ownership evidence fails closed without adoption or repair.

Reads share a 30 second deadline and bounded diagnostics. The cleanup-only
read-only SQLite connection interrupts virtual-machine work at that deadline or
inspection cancellation, including corrupt-schema queries; its separate 2 second
busy timeout bounds lock waits. No status/diff, filter,
hook, optional index write, writable lock, journal, ISO metadata update, Finder
metadata removal, unlock or removal runs. Named Git administrative identities are
captured before direct-ref/commit resolution and compared after slow diagnostics.
This includes each worktree administration directory's gitdir and commondir
leaves and the registered root's .git pointer when the root is a linked worktree.
Cleanup uses check-attr --all and refuses every emitted filter attribute, including
unconfigured, empty and reserved names. Negative -filter is indistinguishable
from literal filter=unset and is retained for manual inspection; actual absence
and explicit !filter reset remain eligible for the other clean checks.
Bounded active configuration origins, default system/global configuration and
attribute filenames, local configuration/info attributes, and declared include
paths (including empty/missing and conditional sources) are pinned. Include
paths use Git path expansion and their origin directory for relative values; source
topology is reread after the final attribute diagnostic. Git var pathname records
lose exactly one framing LF; significant spaces, tabs and CR are preserved.
Ambiguous LF-bearing attribute paths or inherited HOME/XDG_CONFIG_HOME paths
are retained with unavailable evidence rather than pinning a different file.
Configuration values are not included in reports. Unsupported source diagnostics fail closed;
the final filesystem inventory follows all Git/filter/SQL reads, with no further
Git command after that comparison. Changes make the observation unavailable or
refused, with original history/output/baseline and all files retained. This is
bounded current evidence, not an atomic guarantee against arbitrary later
external changes; destructive confirmation/removal is a separate capability and
reviewed operation, unavailable in this slice.

## Explicit workspace file cleanup

Negotiate `workspace_cleanup_v1`. The separate
`session.workspace.cleanup.commit` parameters are
`{request:{version:1,request_id,confirmed:true,session_id,workspace,branch,base_commit,expected_head,target_ref,expected_target},external_writers_closed:true}`.
Only exact original stopped sessions and local direct integrated branch refs are
eligible. The user must keep external editors/terminals/processes closed until
deleting finishes. Runtime repeats current no-filter content/ownership proof;
preview JSON or a UUID alone grants no removal authority. Unknown fields refuse.

Results bind version/session ID and report `removed`, `completed` (historical
identical result, mutation false), or `needs_attention`. Errors never authorize
retry. `session.workspace.cleanup.status {id}` returns historical
`not_requested|requested|removed|retained|needs_attention`, request and diagnostic
where recorded; it performs no deletion. Requested can be explicitly retried
with the original confirmation and current proof. Deleting/uncertain records
refuse retry; startup never resumes them. Partial files remain discoverable.

Only original manifest file entries/root are unlinked, with pinned descriptor
identity and per-entry validation. Git/ISO locked bookkeeping, branch, raw
history/output and baseline remain; no prune/unlock/GC or configured programs.
The immutable request precedes a durable Deleting marker; successful completion
is recorded separately. A missing path alone is not success. Core holds the
session/wire reservation on a soft timeout and leaves terminal controls alive.
See [R1 handoff](R1_CLEANUP_HANDOFF.md) for tests and review/acceptance limits.
