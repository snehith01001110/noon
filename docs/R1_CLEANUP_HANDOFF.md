# R1 — confirmed permanent workspace file cleanup

Boundary A is accepted: external editors, terminals and other workspace users
remain closed until cleanup finishes. Frozen source `907484b` passed fresh
combined review and is integrated on local main. User UI acceptance and final R5 migration/regression are
not claimed. No real user workspace was deleted.

## Result and preservation

File → Workspace Cleanup opens separate storage management for original stored
sessions, including workspaces retained after chat/project removal. It does not
restore chats or reintroduce a Removed agents list. Select a workspace, name the
local merged-into branch, check eligibility, acknowledge closed external users,
then explicitly confirm permanent deletion of that original path. Active agents
cannot be cleaned. UI controls use full row/button hit areas; user tests usability.

Runtime `session.workspace.cleanup.commit` requires the complete original request
and `external_writers_closed:true`; it never borrows authority from a preview.
Fresh preview/manifest proof checks stopped state, owner/history/baseline,
repository/worktree identity, direct local HEAD/target ancestry, raw tracked/index
content/modes, ignored/untracked/empty/nested/special/linked entries, operations,
attributes/configuration and administration. The manifest is captured before raw
Git content checks and verified after diagnostics. One shared 30-second deadline
bounds preview, recording, effect and outcome work; budget exhaustion retains the
remaining files and conservative journal, never forces removal.

The existing no-effect recorder is preserved. Requested intent commits before a
Deleting phase with original manifest digest; that phase commits before unlink.
Common-before-ISO locks, a dedicated exact Locked file-effect callback, pinned
SQL files, raw history, administrative/ref/state fingerprints and manifest checks
remain required at effects. File removal uses validated descriptor-relative exact
entries; no recursive sweep, Git worktree remove, unlock, filter/hook execution,
branch deletion, generic ISO deletion/GC, state migration or ownership adoption.

Only workspace files/root are removed. Original locked Git registration and ISO
entry deliberately remain as small historical bookkeeping; branches, baseline,
raw session/history/output and source files remain intact. This is file storage
cleanup, not Git/ISO metadata or port GC. Status records the successful outcome
rather than deriving success from path absence.

A completed identical request returns its historical result without another
removal. Requested intent can be explicitly retried only with its original
confirmation and fresh proof. Deleting/Uncertain never retry automatically or
through another commit. Interrupted/partial work stays discoverable with an
honest needs-attention status; unexpected entries remain. Failed SQL completion
leaves conservative unresolved intent even if files are absent. No recovery copy
or restore capability is promised.

The worker uses the existing retained-operation permit; shutdown cancels/checks
and drains it before releasing runtime ownership. Same-session visibility/ack
changes and affected project removal wait for workspace operations; unrelated
terminal input/Stop remains available. Core negotiates the separate capability,
validates confirmation fields, retains the same-session wire reservation across
soft timeout, and keeps the connection alive. Navigation never starts deletion.

## Actual automated evidence

`build/R1CommitEvidence/` records these checks:

- Runtime locked build: exit 0 (`runtime-build.log`); final private build embeds
  the source after the dedicated ISO callback was added.
- Cleanup Rust unit/recorder tests: 30 passed, exit 0 (`cleanup-units.log`). The
  focused primitive repair has 8 passing fixtures and fresh limited PASS at
  `0c58e28`; original review finding/failure is retained in `build/R1FilesReview`.
- ISO restricted checks after wrapper factoring: 19 passed, exit 0
  (`iso-restricted.log`); other tests were filtered, not claimed executed.
- Core cleanup-related transport/DTO/actual-runtime controls: 8 passed, exit 0
  (`core-cleanup-runtime.log`). Soft timeout/capability revocation and same-session
  reservation were exercised without UI.
- Four affected advisory preview regressions: passed, exit 0
  (`preview-regressions.log`): positive/archive, missing/replaced/symlink/lock,
  filter/index refusal without execution, changed files during final diagnostic.
- Corrected runtime commit fixtures: 6 passed, exit 0 (`commit-tests-fixed.log`).
- Final private embedded-runtime fixtures: 7 passed, exit 0 (`embedded-commit.log`):
  positive/raw history/source/branches/ISO/registration retention and restart;
  active refusal plus removed-chat cleanup; confirmation/head-change refusal;
  dirty/ignored/staged/unmerged refusal; denied durable update preserves files
  and Requested restart/explicit retry; SIGKILL during Deleting retains remaining
  files and never retries after restart; blocked cleanup permits live input/Stop
  and graceful shutdown without effects.
- Strict Clippy all targets: exit 0 (`clippy-final.log`); format/diff checks pass.
- Private arm64 Debug app `build/R1Private/Build/Products/Debug/Atlas.app`, identifier
  `dev.thenoonlight.atlas.release-r1`: BUILD SUCCEEDED exit 0
  (`private-build-fixed.log`); strict/deep/all-architecture codesign verification
  exit 0. No app launch or UI testing. Existing unrelated SwiftTerm/retroactive
  conformance/tool metadata warnings are retained.

Original failures are retained: initial primitive fixture expected 31 bytes
instead of 32; independent intermediate-parent replacement finding fixed and
reproduced passing; initial wrong-HEAD refusal had misleading ready copy, now
explicit refresh; initial SIGKILL fixture inspected the nested phase as a string,
missed it and left a reply for teardown, corrected to the actual nested shape;
first app build used String containment for typed SessionState, corrected.
These are not erased or represented as original passing runs.

## Review and remaining gates

The first combined review at `85d3a3f` found a required administration handoff
repair: raw workspace bytes were carried into removal, but preview's original
index/configuration/ref evidence and operation checks were discarded. Two
independent lock-contention probes created `index.lock` after fresh admission;
the original implementation incorrectly removed the workspace. The original
finding/probes remain in `build/R1CommitReview/original-review.md` and its logs.

The repair carries that exact present/absent administrative snapshot, plus the
three original Git operation directories, from fresh admission to the durable
Deleting transition and every file effect. No effect-time Git subprocess or
recaptured index/configuration evidence is used. Missing/changed index/config/
refs, new locks or merge/rebase markers refuse and retain files. Two new focused
unit fixtures passed (four preview units total, `admin-repair-units.log`), strict
Clippy passed (`clippy-admin-repair.log`), and the repaired private app build and
strict signature check passed (`private-build-admin-repair.log`). Eight actual
embedded-runtime fixtures passed (`embedded-admin-repair.log`, exit 0), including
late index/index.lock/MERGE_HEAD changes with raw history/source/refs/ISO retained.
Other unchanged Core/ISO/preview results above are reused within their scope.
The repaired source received independent PASS at `907484b`; the saved original
lock-window reproducer now refuses and retains files (1/1, exit 0). Final report:
`build/R1CommitReview/review.md`. The full repaired Rust runtime suite also passed:
158 unit tests and one integration test, exit 0 (`runtime-full-repaired.log`).

Standing user-declared GPT-6.1 Sol / High override applies; parent selection remains
unverified. Combined fresh no-history source review passed for R1.2/R1.3 and
primitive integration at `907484b`; the completed task branch was removed after
local fast-forward integration. Native binding was inspected as source only.
User UI acceptance, full final matching backend and
hash-verified migrations remain R5. The final Release package must be rebuilt
from this source and notarized; saved Keychain profile name is pending. No Current
promotion, user-session interruption, production launch, push or publication.
