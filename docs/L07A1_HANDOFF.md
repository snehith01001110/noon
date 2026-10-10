# L07.A1 — advisory cleanup preview

Standing user-declared GPT-6.1 Sol / High campaign override applies; parent observed model/effort unknown. Parent owns implementation. This is the first bounded slice of L07.A; destructive cleanup and native controls require subsequent independent reviews. Read AGENTS.md, WORKTABLE.md and ISO_LIFECYCLE_CONTRACT.md before resuming.

## Observable contract

An explicit `session.workspace.cleanup.preview` request takes the exact stopped history UUID and an explicitly named local target ref (`refs/heads/...`). It reports the original workspace path, branch, immutable creation baseline, observed workspace HEAD, target ref/commit, current eligibility and a bounded reason. The result is advisory, `mutation_performed:false` and `cleanup_authorized:false`. A ready preview alone never permits removal. No startup, navigation, polling, TTL or process-age cleanup. No native button in this slice.

Require the original durable registered root/common identity, exact historical worktree directory and Git administrative identity, exact Atlas owner/data/session/project/path/branch/base, retained ISO Locked state and actual original Git lock/registration. Missing binding/owner/materialization or future/conflicting records fail closed; no recapture, adoption, reconciliation, setup or metadata rewrite. The exact inactive history must still exist and have no preparation/runner/merge/recovery operation. Preserve archived history; archived state alone is never cleanup authority.

Resolve only an exact valid local branch ref to a commit. Prove the exact workspace HEAD is an ancestor of the named target commit and the original creation baseline remains an ancestor of workspace HEAD. Never use a remote, wildcard, abbreviated name, moving HEAD or stale PID as authority. Revalidate the observed HEAD and target ref after diagnostics; changed evidence yields unavailable, with files retained.

Refuse tracked/staged/conflicted changes, untracked and ignored files (including Finder metadata), submodule/nested-repository or sparse/index-flag uncertainty, Git operations in progress and any configured content-filter uncertainty. Use scrubbed, bounded GitReader diagnostics without hooks, filters, fsmonitor, lazy fetch or optional index writes. Do not remove .DS_Store or invoke generic Manager.delete/GC. All filesystem/Git/ISO/SQLite reads have bounds; cancellation never reaches terminal/supervisor owners. Preview does not acquire writable operation/state locks or rewrite lock payloads.

The capability is separate from inspection/recovery and future cleanup commit. Extend the accepted C1 retained workspace request admission to this read-only request: at most two actual wire requests, same-session exclusion, nonfatal local deadline and retained reservations until actual response/connection closure. Unsupported capabilities send no request. No generic fatal bridge timeout for a slow preview. Typed DTO rejects mismatched ID/version, false mutation claims, missing target/HEAD proof or malformed eligibility; bounded human error text never grants authority.

## Evidence and acceptance

Disposable real Git fixtures must include a positive stopped clean owned workspace with tracked files and integrated HEAD. Verify no preview mutation of raw histories, outputs, drafts, events, projects, integrations, metadata, ISO bytes, lock bytes/inodes, original files/identities, source refs/index/Git registration. Cover dirty/staged/conflict/untracked/ignored/unmerged/advanced baseline, wrong/active/other owner, absent/moved/replaced/symlink directories, missing/corrupt/future proofs, detached/missing/invalid/nonlocal/moving target refs, submodule/nested repository/index uncertainty, blocked Git, cancellation and concurrent session input/Stop. Preserve the first failure and causal evidence. Actual archive upgrades and full regression remain required.

Freeze source; build/sign isolated private and default staging candidates, run actual signed-runtime/Swift transport checks with every archive hash verified, and obtain fresh no-context Sol6.1/High source/behavior review before local integration or Current promotion. Do not expose destructive cleanup or claim full L07 acceptance after this preview slice.

## Following slices

L07.A2 implements separately confirmed cleanup with all guards revalidated under the common operation lock, durable original intent before unlock/normal safe Git removal, and preserved branch/history/output/base. L07.A3 covers interrupted removal, explicit recovery and identity-safe relocking; an unknown replacement is never removed or reclassified as the original. Destructive operations require dedicated fresh independent review before L07.B native preview/confirmation/result flow. Generic Manager.delete currently removes Finder metadata before its dirty check and logs some persistence failures; it remains unavailable to Atlas.

## Status

Contract prepared by source inspection while C2 final independent verification runs. No L07 code, new capability, destructive action or acceptance implemented yet. The frozen C2 candidate and Current remain governed by their own review gate.
