# Clean cleanup — trace review and plan

October 16, 2026. The user asked what the workspaces under
`~/Library/Application Support/dev.thenoonlight.atlas` are, whether Atlas
leaves stale traces on the disk, and for a thorough review of the whole
codebase so that "cleanup should be proper and graceful". This document is
that review and the plan to fix it. Review only: nothing was deleted, built or
changed in the app.

**Verdict.** The workspaces are by design (one isolated Git worktree per
task), but cleanup is not. Atlas today never deletes anything it creates on
its own, the one manual cleanup it offers refuses almost everything that
takes space, and after a cleanup it still leaves a branch, a locked worktree
registration and ISO bookkeeping in the user's repository forever. Separate
from that, a crash or a killed supervisor leaks hook folders in `/tmp`.

## 1. What is on this Mac right now

Measured on October 16 with read-only Git and SQLite queries.

| Trace | Where | Found | Cleaned by Atlas today? |
| --- | --- | --- | --- |
| Task workspaces | `…/dev.thenoonlight.atlas/workspaces/<task>` | 26 folders, **9.0 GB**. 2 are running tasks; 24 are stopped tasks the user already removed. 8.9 GB sits in 4 Atlas workspaces whose agents built the app (`build/`, `Runtime/target`, `.build`, 1.6–3.6 GB each). | Only through File → Workspace Cleanup, one at a time; see §2. |
| Task branches | `refs/heads/atlas/<task>` in each project | atlas 12, tigermonkey 12, snehithnayak.github.io 2. | Never. |
| Worktree registrations | `<repo>/.git/worktrees/<task>`, **locked** ("Atlas workspace: retain until explicitly reviewed") | One per task, same counts. | Never. The lock makes `git worktree prune` skip them even after the folder is gone, and Git then refuses `git branch -d atlas/<task>` ("used by worktree"); verified in a throwaway repository. |
| ISO state | `<repo>/.git/atlas-iso/state.json` + `state.lock` | `active_worktrees: 12` in atlas, grows with every task. | Never. |
| Operation lock | `<repo>/.git/atlas-operation.lock` | One per project. | Never. |
| Session records | `atlas.sqlite3` `sessions`, `events`, `activity`, `output`, `drafts`, `metadata` | 26 sessions (24 "archived"), 46,181 output rows (6.7 MiB), 23 drafts, `worktree_identity:` and `removed_project:` keys. | Never. "Remove task" only sets `archived`. |
| Map caches | `architecture-v1/<project>` | 8 project folders; **5 belong to projects no longer registered** (kept on purpose so a re-add shows the last map). `graph-cache-v1` is an empty legacy folder. | `architecture-geometry-v1/<project>.json` is removed with the project; `architecture-v1` is not. |
| Hook and trace sockets | `/private/tmp/atlas-git-*`, `atlas-hooks-*`, `atlas-codex-*` | **22 leaked `atlas-git-*` folders** from October 9–12 beside the 2 live pairs. | Removed on normal exit only (`tempfile::TempDir`). `std::process::exit(1)` in `supervisor.rs:101,403`, the SIGKILL escalation and a runtime crash skip it. |
| Agent-tool residue inside a workspace | `<workspace>/.claude/` (Claude Code's `settings.local.json`), `.DS_Store`, empty folders left by builds | `.claude` in Claude workspaces; `.DS_Store` in 15 of 26 after the user browsed them in Finder tonight. | These **block** cleanup (§2). |
| Claude Code transcripts | `~/.claude/projects/-Users-nayak-Library-…-workspaces-<task>/` | 24 folders, 44 MB (one 30 MB). | Not Atlas's data; never mentioned. |
| Preferences | `defaults` domain `dev.thenoonlight.atlas` (7 keys), `agent-identities-v1.json`, `graph-layout-v1.json`, `workspace-presentation-v1.json` | Small. | Normal app behavior; no uninstall path. |
| Uninstall | Deleting `Atlas.app` | — | Nothing. The user guide says so (`RELEASE_USER_GUIDE.md` "Data and privacy"). |

Not Atlas's: `~/.codex/config.toml` lists only the user's own folders;
`~/.claude.json` has no workspace entries; the `atlas-review-*` and
`atlas-blue-design-build` folders in `/tmp` were left by review agents, not
by the app.

The two tigermonkey workspaces with real work are `2d8221f5` (an unmerged
commit, "Hide multiplayer button") and `2ea34982` (uncommitted edits to
`src/client/app.js` and `src/client/games.js`). Every other stopped
workspace is fully merged into `main` with no edits.

## 2. Why today's cleanup cannot do the job

`Runtime/src/workspace_cleanup_preview.rs` refuses a workspace when any
filesystem entry is outside the exact tracked tree, "including ignored and
empty directories" (`untracked_content` / `workspace_dirty`). So build
output, `.DS_Store`, Claude Code's `.claude/` folder and the empty folders a
build leaves all refuse the whole workspace. Using the same Git facts, 12 of
the 24 stopped workspaces would pass today, holding **79 MiB of 9.1 GB**.

The window (`Atlas/Views/LiveSessionsView.swift` `WorkspaceCleanupView`)
handles one workspace per pass: select, type the merged-into branch, Check
Eligibility, tick "external editors closed", Delete, confirm. It shows no
sizes, so the user cannot tell which workspace is worth cleaning.

`workspace_cleanup_files.rs` removes only the files and the folder. By
design (R1, "file storage cleanup, not Git/ISO metadata") the branch, the
locked registration and the ISO entry stay. That design is what leaves the
repository traces in §1.

These were deliberate R1 decisions under the "safe manual cleanup" scope
(Q2/Q5), made when the priority was never deleting user work. That safety
must stay; the scope of what cleanup *removes* must grow.

## 3. Principles for the fix

1. **Everything Atlas creates has an owner record and a removal path.** No
   file, branch, registration, cache row or socket folder is created without
   a way for Atlas to remove it again.
2. **Removing a thing offers to remove its traces.** Remove task → its
   workspace and Git bookkeeping; remove project → all of its finished
   workspaces, its map cache and its `.git` bookkeeping; uninstall → a
   documented command that removes all Atlas data.
3. **Never delete work.** Running agents, uncommitted or staged edits,
   untracked files Git does not ignore, and commits not reachable from the
   target branch are refused, as now. Ignored files are deleted, but listed
   with sizes before confirmation. `.DS_Store`, empty folders and agent-tool
   residue (`.claude/settings.local.json`) never block.
4. **Keep the R1 mechanism.** Journaled phases, the repository operation
   lock, identity checks, the 30-second deadline, no recursive sweep outside
   the validated manifest, no automatic retry after an interruption. New
   phases are added to the journal; the mechanism is not rewritten.
5. **Crash-safe temporaries.** Anything in `/tmp` is swept on the next
   runtime start after a liveness probe; exit paths that skip destructors
   remove their folder first.
6. **Honest reporting.** Sizes come from a measured walk; "space reclaimed"
   is reported only after unlink succeeds; history stays visible after its
   workspace is gone.

## 4. Tickets

Each ticket is one bounded change with one fresh light review (AGENTS.md
release-first rules). Model tag: **Claude Opus 5.5 / high** for
implementation and review (the user switched to it and asked to implement on
October 16; Fable 5.1 / high was the earlier suggestion). Order matters: CL1
is the mechanism everything else uses.

### CL0 — sweep the leaked `/tmp` folders and crash-safe temporaries

- **Result:** no `atlas-git-*`, `atlas-hooks-*` or `atlas-codex-*` folder
  outlives its session.
- **Change:** on runtime start, list `/tmp/atlas-{git,hooks,codex}-*`
  owned by the current user; for each, connect a datagram socket to its
  `*.sock`: `ECONNREFUSED`/`ENOENT` means no listener, remove the folder;
  success means another runtime owns it, leave it. In
  `supervisor.rs` the two `process::exit(1)` paths and the watchdog remove
  the observer folder before exiting. Consider moving the folders under
  `<data dir>/run/` (path fits the 104-byte socket limit) so they are
  private to one data directory; keep `/tmp` if the limit bites.
- **Checks:** unit test for the probe (live vs dead socket); the existing
  runtime SIGKILL fixtures assert no leftover folder after the next start;
  the 22 folders on this Mac disappear on first launch.

### CL1 — full-trace cleanup of one task (runtime)

- **Result:** `session.workspace.cleanup.commit` removes every trace of an
  eligible task: files including ignored ones, the worktree registration,
  the `atlas/<task>` branch when merged, the ISO entry and the
  `worktree_identity:` row. The session record, events and output stay.
- **Eligibility (preview):** keep the existing refusals for running,
  dirty, staged, unmerged, non-ignored untracked, filters, operations and
  identity mismatches. Change: ignored entries (`git status --ignored`
  classification, re-checked against the manifest at effect time),
  `.DS_Store`, empty directories and `.claude/settings.local.json` are
  **listed** (`ignored_entries` with byte sizes and a total) instead of
  refusing. Measure `reclaimable_bytes` for the whole folder.
- **Target branch:** the preview takes an optional `target_ref`; when
  absent it uses the task's integration record (the branch Atlas merged
  into), else the repository's default branch, and reports which it used.
  A task whose HEAD is not an ancestor of that target is refused as
  unmerged with the commit count.
- **New journal phases after Deleting:** `Unregistering` (`git worktree
  unlock` + `git worktree remove --force` is *not* used; remove
  `.git/worktrees/<task>` by validated exact entries, then `git worktree
  prune`), `DeletingBranch` (`git branch -d atlas/<task>` only after a fresh
  `merge-base --is-ancestor` against the target; if it fails, keep the
  branch and record `branch_retained`), `ForgettingIso` (ISO
  `active_worktrees` entry removed through the vendored restricted API, with
  the state lock). Each phase commits before its effect; an interruption
  leaves a `needs_attention` status naming the phase, as now.
- **Protocol:** `workspace_cleanup_v2` capability; v1 requests keep
  working (files only). PROTOCOL.md documents the new fields and phases.
- **Checks:** cleanup unit and journal tests extended for each new phase and
  each new listing; embedded-runtime fixtures: ignored build output,
  `.DS_Store` only, empty folders, unmerged commit refused, branch retained
  when a late commit lands, SIGKILL during each new phase then restart, and
  a second identical request returning the historical result. Rust, Core
  and `verify.sh` cleanup suites.

### CL2 — one cleanup window for every stored workspace (app)

- **Result:** File → Workspace Cleanup lists every stored workspace with
  project, agent, title, state, measured size, the detected target branch,
  and either "Ready" or the plain reason it is kept. "Clean all ready
  workspaces" asks once, shows the total it will free and the ignored
  folders it will delete, then runs them one after another with progress
  and a per-workspace result. Kept workspaces explain what to do (stop the
  agent, merge or discard the commit, commit or revert the edits).
- **Change:** `WorkspaceCleanupView` is replaced; the per-row flow stays
  available for one workspace. `UserText` gets the new reasons. The
  "external editors closed" acknowledgement becomes one checkbox for the
  batch.
- **Checks:** Core DTO/transport tests for the batch preview; the view's
  harness; Debug build. Visual acceptance is the user's.

### CL3 — offers at removal time (app + runtime)

- **Result:** removing a stopped task whose workspace is ready offers "Also
  delete its workspace (1.7 GB)" in the same confirmation; removing a
  project offers to clean its ready workspaces and lists the kept ones.
  When a project's last workspace is gone, Atlas also removes
  `.git/atlas-iso` and `.git/atlas-operation.lock` from that repository.
- **Checks:** confirmation copy tests; embedded fixtures for "remove task
  with cleanup" and "remove project then re-add" (identity preserved, map
  regenerates); no change to the refusal rules.

### CL4 — project removal cleans Atlas's own caches

- **Result:** removing a project deletes `architecture-v1/<project>`
  (publications, cache, `last_run.json`). Within one runtime a re-added
  project maps again and continues its generation numbering; after a restart
  it starts again at 1. Late reports and startup restores for a removed
  project are ignored, and cleanup paths never recreate its folder. A removed
  project can't be refreshed until it is re-added. At startup the runtime
  deletes map folders of projects that are gone or removed, the whole
  `architecture-v1/repositories` folder and per-project `settings.json` (no
  version reads them since reading became automatic). The app deletes cached
  geometry of projects no longer in Atlas once per launch. `graph-cache-v1`
  stays: the legacy area graph still uses it.
- **Checks:** architecture refresh suite (removal, startup sweep), Core map
  tests.

### CL5 — delete a task's record (app + runtime)

- **Result:** a stopped task whose workspace is gone can be deleted for
  good: its session, events, activity, output and draft link are removed,
  and its agent number is released. Distinct from "Remove", which keeps
  history. Offered from the cleanup window and the task's menu.
- **Decision:** whether v1 needs this, or history is kept until after
  release. Recommended: ship it; without it the database keeps every task
  ever run.
- **Checks:** database tests (foreign keys, output index), coordinator
  removal tests, the agent-identity file.

### CL6 — "Remove All Atlas Data…" and the uninstall guide

- **Result:** a command under the Atlas menu that runs CL2's batch for every
  project, refuses while anything is kept (listing what and why), then
  removes each repository's `.git/atlas-iso` and `atlas-operation.lock`,
  the whole `dev.thenoonlight.atlas` folder and the `defaults` domain, and
  quits. The user guide gets an "Uninstalling Atlas" section: run the
  command, drag the app to the Trash, and the paths of what Claude Code and
  Codex keep on their own (`~/.claude/projects/…`, `~/.codex/sessions`),
  which Atlas does not touch.
- **Checks:** embedded fixture on a private data directory with two
  disposable repositories; a kept workspace stops the whole command without
  any removal.

### CL7 — docs and release evidence

- Update `RELEASE_USER_GUIDE.md` "Data and privacy", `ISO.md`,
  `R1_CLEANUP_HANDOFF.md` (superseded parts), `PROTOCOL.md`, the README's
  cleanup paragraph and the UI acceptance checklist (a "Cleanup" group: the
  batch window, the offer on remove, the uninstall command).
- Add the new fixtures to `verify.sh`; the final release candidate must be
  rebuilt after CL1–CL3.

## 5. Decisions — answered October 16

The user answered "implement recommended actions": D1–D7 below take their
recommended answers. Two refinements made during implementation:
- D4 also deletes `architecture-v1/repositories/*.json` and per-project
  `settings.json`, which no version reads since the map-header change made
  reading automatic (SM27's per-repository toggle).
- CL5 deletes a task's record only after a full-trace cleanup (status
  `RemovedAll`), so no Git or ISO bookkeeping can be orphaned.

The table is kept as asked.

Recommended answers first.

| # | Question | Recommended | Alternative |
| --- | --- | --- | --- |
| D1 | Delete Git-ignored files with the workspace? | Yes, listed with sizes before confirming (CL1). | Only known build folders (`build/`, `target/`, `.build/`, `node_modules/`, `__pycache__/`); any other ignored file keeps refusing. |
| D2 | Git traces after cleanup | Remove the registration and delete the branch when merged (CL1). | Remove the registration only; keep every `atlas/<task>` branch. |
| D3 | How cleanup starts | Batch window plus an offer when removing a task or project (CL2–CL3). | Batch window only; or automatic after merge (not recommended: deletion without a confirmation each time). |
| D4 | Removing a project deletes its map cache | Yes (CL4). | Keep for re-add, as now. |
| D5 | Permanent task deletion | Ship CL5 in v1. | Keep history forever; revisit after release. |
| D6 | Claude Code transcripts in `~/.claude/projects` | Report the path and size; never delete (CL6 guide). | Offer deletion in the batch window. |
| D7 | Release gating | CL0–CL3 are release blockers (Q2 said cleanup must ship; today's cannot reclaim 99% of the space). CL4–CL7 follow before the final candidate if time allows. | Ship with today's cleanup and fix after. |

With D1–D3 as recommended, 22 of the 24 stopped workspaces on this Mac
(about 9.1 GB) become cleanable from the app; the two tigermonkey workspaces
with real work stay until the user merges or discards them.

## 7. Implementation status (October 16)

Implemented on the task branch, one light fresh review per ticket; see
`docs/WORKTABLE.md` for commits, review results and integration.

| Ticket | Commit | Result |
| --- | --- | --- |
| CL0 | `357e1cc`, `4b4ae0b` | Review PASS after a test-name repair. 20 leaked folders swept on this Mac by the first test runtime; live ones kept. |
| CL1 | `265b410`, `fa5142a` | Review FAIL (own branch as target could delete unmerged work; >2,300 tracked files ran out of time); repaired; confirmation PASS. |
| CL2 | `06fb113`, `1e1fc6e` | Review FAIL (confirmation not bound to what it showed; an interrupted-before-deletion cleanup treated as file-less; checks outliving the window); repaired; confirmation PASS. |
| CL3 | `6f0501a`, `a2ca7d6` | Review FAIL (a sibling cleanup could strand an interrupted one by removing its lock; offers didn't list ignored files or ask for closed editors); repaired; confirmation PASS. |
| CL4 | `c2d3d49`, `73d09db` | Review PASS; its minor notes applied. |
| CL5 | `9ba1705`, `1e1fc6e` | Review FAIL (draft left behind); repaired; confirmation PASS. |
| CL6 | `9ba1705`, `1e1fc6e` | Review FAIL (app and runtime disagreed on what blocks erasing); check-only erase added; confirmation PASS. Limit: a workspace folder deleted by hand keeps blocking erase. |
| CL7 | `061afd3` and the closing docs commit | Guide (Uninstalling Atlas), checklist, ISO, README, PROTOCOL. Link and diff checks only. |

Found during implementation, outside the app: about 80
`~/Library/Preferences/dev.thenoonlight.atlas.<fixture>.plist` files and 17
`~/Library/Application Support/dev.thenoonlight.atlas.<fixture>` folders
(about 4 MB) left by earlier agents' private test builds. They are not
created by the shipping app; deleting them is the user's call.

## 6. Out of scope

- Deleting unmerged commits or uncommitted edits, ever.
- Automatic background cleanup, GC of the source repository's objects, port
  leases and ISO setup (still deferred).
- Touching Claude Code's or Codex's own folders.
- A recovery copy or restore feature (user decision Q5).
