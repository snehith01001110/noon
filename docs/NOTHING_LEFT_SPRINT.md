# Nothing left behind: the cleanup sprint (NL0–NL13)

Written December 22, 2026, at the user's request: "We cannot leave behind artifacts or
files or folders or work trees in users' folders. I have told you this multiple times
… It should be incredibly simple for the user to clean up still work trees and it
should also just do this automatically."

Noon must leave nothing in a user's folders once a task is done: no workspace, worktree
record, branch, setting, agent file or temporary folder. It happens by itself, and when
it needs a decision it asks once, in one place.

**The user's answers (December 22):** an agent's own history is deleted with its task;
stray files in Noon's workspaces folder are deleted automatically; 0.7.0 waits for
NL1–NL9.

## Status

- NL0: this file, and `scripts/leftover_audit.py`. Its first run on the user's Mac
  (read-only) found 97 things left by tasks that were removed or no longer exist,
  69 GB of them in the workspaces folder. Two more projects than the review had seen
  carry Noon's files with no workspace left, and each freed or deleted task leaves an
  `auto_free_merged:` setting (NL5).
- NL1 and NL2: one engine deletes workspaces (PROTOCOL.md, "Freeing a workspace"), and
  what 0.6.0 left half deleted is finished by itself. The review found five ways it could
  delete or keep the wrong thing; each has a test that fails without its repair. The old
  deleter, its proof and its journal are already out, which was most of NL13.
- NL3: Noon's own programs never keep a workspace, one in use is tried again after five
  minutes, and Remove waits for what the task ran to end.
- NL4: one judgement of what a workspace holds (PROTOCOL.md, "What a workspace holds"),
  without budgets. It covers worktrees of any repository made inside a workspace, not
  only the project's own as planned: refusing the others would have kept them for ever.
- NL5 and NL6: Workspace Cleanup lists every finished task that is still here, removed ones
  too, with Show, Keep, Delete and Delete All (PROTOCOL.md, "Finished tasks that are still
  here"). It opens from the sidebar's foot, which is only there when something waits.

## What was wrong (`304e7a57`)

### A. Freeing aborts when anything in the repository moves

- Automatic freeing and Workspace Cleanup delete files in place and re-check a snapshot of the repository's Git files between deletions (`AdministrativeProof::validate`, `Runtime/src/workspace_cleanup_preview.rs:75`).
- The snapshot holds the modification times of `.git`, `refs/heads`, the target branch, `packed-refs`, `config` and the project folder's `index` (`administrative_evidence`, line 265). Any commit by another task, a fetch (Noon's own included) or a `git status` in the project folder aborts the deletion.
- The abort is recorded as `Uncertain` and never retried (`Runtime/src/server/auto_free.rs:330`). The task also can't be resumed.
- The only way out is "Finish Interrupted Cleanup", which puts the deleted files back (`finish_interrupted`, `workspace_cleanup_journal.rs:1387`). Delete Task then counts Noon's own deletions as "uncommitted files you'd lose".
- Seen here: `623d6ed0` (1,134 of 1,460 tracked files gone) and `e7599d1d`.

### B. Rules that keep a finished workspace for ever

- **A worktree an agent made inside its workspace.** Tempo's task `7af9b4b5` (38 GB) holds `target/wip/base`, registered in `tempo/.git/worktrees/base`. Automatic freeing and Remove both refuse it (`outside_worktree`, `workspace_cleanup_files.rs:717`), and nothing removes that registration from the user's repository.
- **Budgets:** 30 s for the check, 200,000 entries, 2 GiB (`workspace_cleanup_preview.rs:330`, `workspace_cleanup_files.rs:28`). The bigger the workspace, the less likely it is freed.
- **Squash and rebase merges** don't count as merged, though `branch_status.rs` recognises them.
- **A creation that failed or was cancelled** is skipped by automatic freeing (no baseline).
- Also: hard-linked or special files, a non-LFS filter, submodules, a differing execute bit. Eight of the messages send the user to Terminal to run `git worktree remove`.

### C. What is kept is hidden

- **Removed tasks.** Removing a project, an older Remove, or a Remove that failed partway only hides a task (`archived`). `workspace.auto_free.get` leaves hidden tasks out of every total (`server/auto_free.rs:213`). Six such records here; three hold unmerged commits and stay for ever, unasked.
- **Reasons.** The runtime sends why each workspace was kept; the app decodes it and never shows it (`Core/Sources/AtlasCore/AutoFree.swift:13`). The list lives in memory and empties at each start.
- **Workspace Cleanup** rechecks every task serially on each open, shows no size for kept rows, has no bulk delete, and with 69 GB kept reads "Nothing to free right now".
- **Remove All Noon Data** refuses while any task is kept, with no override.

### D. Noon blocks itself

- "In use by a program" skips only the runtime's own process (`workspace_holders.rs:63`), not its children: its `git`, its indexer, the agent's `atlas-runtime mcp`.
- Remove of `c4fe0d1f` was refused today with "in use by git", then "in use by atlas-runtime. Quit it". Nothing retries.
- A finished Remove with a note shows under "Couldn't complete the request". "Stop and Remove" stops the task and then refuses if the stop took over 10 s.

### E. Left in the user's repository

- `.git/atlas-iso/` and `.git/atlas-operation.lock` stay after a project's last task is gone, until the project itself is removed (`workspace_discard.rs:446`, only `if *retiring`).
- `[branch "atlas/…"]` config sections whose branch is gone (three found here).
- A branch Noon kept once is never looked at again; nor is an ISO entry it couldn't forget.
- Remove with the project folder missing drops Noon's record and leaves the locked worktree record and branch.
- If Noon's data folder is deleted without Remove All Data, every locked record and branch stays, and `git worktree prune` won't clear locked ones.
- A `.noon-write-*` temp file beside a saved file, if the runtime is killed mid-save.

### F. Left elsewhere on the computer

- **Agent history:** 25 folders in `~/.claude/projects` for Noon workspaces (18 of them gone), entries in `~/.claude.json`, 24 Codex session files.
- **Stray files** in Noon's workspaces folder: `target` (1.3 GB), `pa0-at-commit`, `suite-at-commit.log`.
- **Agents' temp folders:** `/private/tmp/claude-501` holds 25 GB, part of it from Noon tasks.
- **Noon's own temp files:** `Noon Diagnostics.zip`, `noon-feedback-*`, `/tmp/noon-ssh-<uid>`.
- **Remove All Data** leaves the login item registered and never contacts hosts. **Remove Host** keeps `~/.noon` by default and forgets an unreachable host with everything on it. The uninstall text mentions none of this.

## Approach

1. **One way to delete a workspace.** `workspace_discard::discard` (`Runtime/src/workspace_discard.rs:362`) already does it right: decide once under the project's lock, rename the folder into `<data>/removing`, drop the Git record, ISO entry, branch and (for Remove) the task's record, then delete the files with no lock and no proof. An interruption is finished by itself (`discard_tick`). Automatic freeing and Workspace Cleanup move onto it; the in-place deleter and its proof are retired.
2. **One test for "holds nothing".** `workspace_discard::look`: no uncommitted or untracked files, no files hidden from Git's status (skip-worktree, assume-unchanged), and every commit on another branch, a remote branch or a tag, or squash-merged into the target. No budgets.
3. **Three states, none silent or permanent.** A finished workspace is *going* (deleted by itself, retried), *in use* (a named program of the user's; retried when it exits) or *needs your answer* (it holds work). The state and reason are stored, logged and shown.
4. **A check that can fail.** One audit lists everything a task can leave anywhere; tests run it after every way a task can end.

## Tickets

Each is one reviewed change with its own checks, landed in order.

**Executor and reviewer: [Opus 5.6, Opus 5.5 or Fable 5.2, high+]** (it deletes
files; the user allowed Opus 5.6 for the whole sprint on December 22).

**Before 0.7.0**

- **NL0. Sprint file and audit.** `docs/NOTHING_LEFT_SPRINT.md` (findings, tickets); `scripts/leftover_audit.py`, read-only: for a data folder and its projects, every leftover in A–F. Worktable: the sprint first in Next, 0.7.0 after NL9.
- **NL1. Freeing can't stop partway.** `server/auto_free.rs` `look` and Workspace Cleanup's free call the rename-first engine in a mode that keeps the task's record and its "Freed automatically" line.
- **NL2. Stuck cleanups finish by themselves.** At start and at each look, a journal in `Requested`, `Deleting`, `Uncertain`, `Readmitting` or `Forgetting` is resolved: if the folder shows only Noon's own deletions (HEAD unchanged, nothing modified or untracked), the rest goes; otherwise *needs your answer*, not counting Noon's deletions as work. "Finish Interrupted Cleanup" goes.
- **NL3. Noon never blocks itself.** Before deciding, Noon ends its own work in that workspace (code graph, watcher, inspections, a Git fsmonitor daemon); `workspace_holders` skips the runtime's descendants. A user's program makes it *in use*, retried by itself; Remove waits for Stop; notes of a finished Remove aren't errors.
- **NL4. Nothing is kept for ever.** Budgets dropped. A worktree of the same repository inside the workspace is part of it: its uncommitted files and unreachable commits count as work, its record goes with it. Squash and rebase merges count. A failed creation with no work is deleted. Every remaining "kept" message names a button, never a Terminal command.
- **NL5. Hidden tasks are finished off.** A hidden task that holds nothing is deleted whole; one that holds work joins *needs your answer* with its size. A Remove that fails partway stays visible as "Removing…". Removing a project says how many tasks hold work and how much, and offers to delete them then.
- **NL6. One place to answer.** The navigator's foot appears only when something needs you ("3 finished tasks hold work · 38 GB"). It opens one list (Workspace Cleanup, rebuilt): title, project, what each holds, size, largest first; Delete, Delete All, Keep; one confirmation, no "editors are closed" tick, no recheck on open. Remove All Noon Data gains "delete these too".
- **NL7. The user's repository.** `atlas-iso` and the lock go with a project's last workspace; `[branch "atlas/…"]` sections go with their branch; kept branches and ISO entries are retried; at start each project is reconciled: a locked record pointing into this data folder with no folder and no task is removed, its branch too if merged, else listed in NL6. `.noon-write-*` swept.
- **NL8. Stray files.** Anything in `<data>/workspaces` that isn't a task's folder is deleted once no task runs and it hasn't changed for a day; `<data>/removing` likewise.
- **NL9. The matrix test.** `scripts/test_nothing_left.py`, disposable repositories and private app data. Endings: merged, squash-merged, removed, removed with work, failed creation, project removed, erase. Crossed with: another task committing during deletion, a fetch, `git status` in the project folder, SIGKILL mid-deletion then restart, a 300,000-file ignored folder with hard links, a nested worktree, a held folder, a missing project folder. Each ends with the audit empty.

**After 0.7.0**

- **NL10. Agent history goes with the task:** `~/.claude/projects/<workspace path>`, its `~/.claude.json` entry and Codex session files whose folder is the workspace; exact path matches only, after checking both agents' current file formats.
- **NL11. A temp folder per task,** inside Noon's data and deleted with it (`TMPDIR` and what the agents' documentation offers); Noon's own diagnostics and feedback temp files removed after use.
- **NL12. Uninstall and hosts.** Remove All Data unregisters the login item and names what stays; Remove Host deletes `~/.noon` by default and refuses to forget an unreachable host silently; the uninstall text covers a data folder deleted by hand (NL7's reconcile, run from any later install).
- **NL13. Dead code out:** the in-place deleter, the proof and their tests, once NL2 has read the old journals for one release.

## What the user sees at the end

- Merged work disappears soon after its agent ends, whatever else is running.
- On the first launch here: both stuck atlas workspaces (30 GB) and the stray files go by themselves. Noon asks once, in one list, about four removed tasks: tempo's (38 GB; its agent left one edited file in a worktree it made) and three with unmerged commits.
- The user opens Workspace Cleanup only when the foot says something needs them. No message tells them to quit something of Noon's or to use Terminal.

## Files

- Runtime: `workspace_discard.rs`, `server/discard.rs`, `server/auto_free.rs`, `auto_free.rs`, `workspace_holders.rs`, `workspace_cleanup_journal.rs`, `workspace_cleanup_preview.rs`, `workspace_cleanup_files.rs`, `server.rs` (`project.remove`, `atlas.erase`), `server/startup.rs`, `branch_status.rs` (reused).
- App: `Core/Sources/AtlasCore/AutoFree.swift`, `TaskRemoval.swift`, `UserText.swift`, `WorkspaceCleanupBatch.swift`; `Atlas/Models/AutoFreeModel.swift`, `WorkspaceCleanupModel.swift`, `AtlasStore+Removal.swift`; `Atlas/Views/AutoFreeViews.swift`, `WorkspaceCleanupView.swift`, `LiveSessionsView.swift`.
- Docs: PROTOCOL.md ("Removing a task", cleanup), ARCHITECTURE.md, RELEASE_USER_GUIDE.md (uninstall), UI_ACCEPTANCE_CHECKLIST.md, the worktable.

## Verification

- Per ticket: the affected Rust unit tests; `test_auto_free.py`, `test_task_remove.py`, `test_workspace_cleanup_*.py`, `test_workspace_cleanup_model.sh`; the Linux tier for the same; `verify.sh static`; a private Debug build; off-screen renders for NL6; one fresh review.
- NL9's matrix passes with the audit empty; its concurrency cases must fail on `304e7a57` first.
- Hands-on, the user's from Play: "What the user sees at the end", as checklist rows; recorded as pending until they say.
- Nothing is changed by hand in the user's repositories or data folder; what is there resolves through the new build.
