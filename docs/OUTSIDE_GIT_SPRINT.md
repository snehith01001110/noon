# The outside Git sprint (OG1–OG7)

Written on November 20, 2026, at the user's request after watching three
agents work on this repository in Noon: "make the necessary tickets so that
an Opus agent can take over and execute them. Pick the highest value
problems that you can execute on now and get better today." Nothing is
started.

**Executor and reviewer: [Opus 5.5, high+]**, one fresh Opus-or-stronger
review per ticket (AGENTS.md). Written by Fable 5.2 (session metadata).
Line numbers are as of `8446d724`.

## Status (November 21)

All seven are on `main`, each with one fresh review whose findings were
repaired and confirmed; each commit carries its checks.

- OG4 (`2e74b441`; repairs `456c9df1`, `68fd1dea`): `scripts/land.sh`
  and the worktable last.
- OG1 (`adb63b71`; repairs `34b2510e`, `e58e4d64`): merges made outside
  Noon are merged for Noon.
- OG6 (`fe4875e0`; repair `669aeada`) and OG3 (`d073390b`; repairs
  `6f274ac9`, `50e507ce`; split `bc29a97d`).
- OG2 (`434353ae`; repairs `302e1be5`, `46db197f`).
- OG5 (`50305650`; repairs `ad95050f`, `d5cce9b8`).
- OG7 (`180d116d`; repair `60770f03`).

Acceptance from Play is the user's: the checklist's OG1 and OG5 rows and
the AM2 row's new description of Noon's own map.

## What was seen (November 20, 21:26–22:25)

Three Claude Code tasks on this repository, in the Play build: "Agent
panel layout and wording", "Git panel commit diff view" and "Noon gaps
versus VS Code" (which went on to build Find in Files). Read from the
runtime's database, its log and the tasks' workspaces; nothing was changed.

What worked: each task got its brief, deltas at its prompts and a note at
each contested file (41 notes over 38 task-and-file pairs in 45 minutes); the
agents asked `noon_status` and `noon_file` 18 times; every pair of the
three merged without a text conflict; the control loop's slowest turn was
169 ms.

What didn't, and what each costs:

1. **Noon knows only the merges it makes.** Its merge journal
   (`integrations`) has 0 rows. `main` moved 11 times between 18:44 and
   22:11, every time by an agent's own `git merge --ff-only atlas/<id>` in
   the project's folder (the reflog names the branch each time), as
   AGENTS.md tells agents to land. So nothing that reads the journal ever
   happened: no merge news to running tasks (PA1, PA2), no "Merged into
   main" on a row, and a task set to start after another (PA5) would never
   start and would read "archived without being merged". At 22:11 the
   Agents panel task landed 14 files; nine minutes and many tool calls
   later the Git panel task, sharing 5 of them and 6 commits behind, had
   been told nothing.
2. **Git's own writes count as the agent's edits.** At 21:51:50 one task
   ran `git merge main` (a fast-forward) in its workspace. The watcher
   journaled the three files Git wrote as that agent's edits 280 ms after
   `merge:finished`, and the next task's brief said it "last edited
   scripts/test_workspace_cleanup_model.swift just now", a file it never
   touched.
3. **`main` fails its own static checks** (`generate_capabilities.py
   --check` exits 1 since PA1 and PA5a added two capabilities), and
   nothing in how a task lands would have caught it. Two running tasks
   each found and fixed it with the same lines. Every task also edits
   `docs/WORKTABLE.md` for its whole life, so parallel tasks always
   conflict there (the Git panel task did, and only there).
4. **A dialog opened in the middle of an operation holds the window.**
   The freeze detector logged 9.69 s and sampled the app while the user
   read "Remove this task?": the alert's `runModal()` runs inside the
   main-actor task `AtlasStore.perform` starts, and a run loop nested in a
   main-queue block doesn't drain the main queue again (read from the
   code, to be proved first in OG5), so everything queued for the main
   thread waits behind the dialog.
5. **The code graph retries 26 tasks whose folders are gone** at every
   move of `main` (about 100 log lines an hour today).
6. **Two tasks that add Swift files always conflict** in
   `atlas.xcodeproj/project.pbxproj`: each group's children and the
   Sources phase are one line each.

## Order

Two lines of work, each ticket landed before the next of its line starts
(AGENTS.md: one implementing while one is in review):

- **The facts agents are told:** OG1, then OG2, then OG3 (they share the
  runtime's server and supervisor).
- **The repository and the app:** OG4 (scripts and rules; first, it stops
  the next red `main`), OG5, OG6, then OG7 once no open task adds a Swift
  file.

`server.rs` is at its 3,310 lines: new runtime code goes in new files
(named below), and the lines a ticket must add to `server.rs` are bought
by a split in the same commit. The Git panel and Find in Files tasks both
shrink `server.rs`; start from `main` after they land, or take `main`
before the review.

The project holds 18 of its 20 worktrees today (13 are merged, archived
tasks): each Noon task takes one, so the user frees some first (Waiting on
the user).

## Decisions taken for the user

Say if any should change.

1. **A task merged in a terminal is merged for Noon** (OG1): its row
   reads "Merged into main", tasks waiting for it start, running tasks are
   told what it changed, as if Noon had made the merge.
2. **Only a task landing is recorded** (OG1). The branch moving for
   another reason (your own commit, a pull of other people's work) tells
   running tasks nothing yet; it needs its own record and wording ("Left
   out").
3. **A squash or rebase done in a terminal isn't recognised** (OG1): the
   task's commit isn't in the branch, and proving "its changes are" costs
   a trial merge per task per move. The remote case already has it
   (PL12's branch status).
4. **What Git writes isn't an edit** (OG3): during a merge, checkout,
   reset, rebase, stash, pull, cherry-pick, revert, switch or restore in a
   task's workspace, the files Git writes move no token, light no tile and
   make no note. The task's change list still shows what differs.
5. **How a task lands changes in AGENTS.md** (OG4): one command
   (`scripts/land.sh`), and the worktable is edited only in a task's last
   commit, after it took `main`.
6. **Confirmations asked in the middle of an operation become sheets on
   the window** (OG5), if OG5's proof holds; their words and buttons stay.
7. **The Xcode project lists folders, not files** (OG7): `Atlas/Models`
   and `Atlas/Views` become synchronized folders, which Xcode 16 and later
   read (this Mac has 27). A new Swift file there needs no project edit.

---

## OG1. A task merged in a terminal is merged for Noon

**Result.** After `git merge --ff-only atlas/<id>` (or a merge commit) run
by anyone in the project's own folder, the merge journal holds a completed
row for that task within 5 s, and everything that reads the journal
follows without further change: the other running tasks get PA1's news at
their next prompt or tool call, a task waiting for it (PA5) starts, the
row reads "Merged into main".

**What exists** (read on November 20):

- The only writers of `integrations` are Noon's own merge
  (`server.rs:940–975`, `merge.rs`) and `merge_news::Pending::record`,
  which fills `changed_paths` and `live_sessions` on that row.
- Readers, all of which work on an ordinary completed row whose
  `request_id` isn't a UUID: `merge::recent` and `merge::integrated` (the
  snapshot; the app's "Merged into main", `AtlasStore+Merging.swift`,
  `TaskRowModel.swift:164`), `agents/facts/merges.rs` `merge_rows` (needs
  `changed_paths` and `live_sessions`), `merge_news::updated`,
  `server/after.rs` `merged_task` and `latest_merge`,
  `server/auto_free.rs:221`, `workspace_cleanup_preview.rs:437`. Startup
  recovery and the cleanup guards look only at `requested` and `merging`
  rows.
- `architecture/watch.rs` already watches the project's `.git`: `HEAD`,
  `packed-refs` and `refs/heads/<checked-out branch>` mark it
  (`observe`, line 192). Nothing turns that into "the branch moved": it
  starts a map run, the code graph's base follows seconds to minutes
  later, and a project whose map was cancelled or never refreshed has no
  watch.
- Trace2 can't see it: the agent's Git is traced only inside its own
  workspace (`git_activity.rs`, the binding refuses another repository),
  and the user's terminal isn't traced at all.
- `PA5`'s `start_waiting()` runs only on `Message::Merged`, at startup and
  on `session.after.create`.

**How.**

- **One observer of the project's branch**, in new files
  (`Runtime/src/outside_merge.rs` for the Git, `Runtime/src/server/landed.rs`
  for the tick and the message). It keeps, per project, the branch its
  folder has checked out and that branch's commit (`metadata`,
  `branch_seen:<project>` = `<ref> <commit>`).
  - It looks when the project's watch saw `HEAD`, `packed-refs` or the
    checked-out branch's ref change (a flag `architecture/watch.rs` sets
    beside `mark`, taken by the tick), and otherwise every 60 s, only for
    a project that has a task not archived or a waiting task.
  - Looking is `integration::symbolic_head` and `integration::commit` on a
    worker thread with `GitReader::until` (20 s), one worker a project at
    a time, never on the control loop; it reports with a new `Message`
    variant, as `auto_free` does.
  - First sight, or another branch checked out: store, record nothing.
  - While `self.merging` is set for the project, wait: Noon's own merge
    writes its own row.
- **Who landed in a move `before` → `after`.** Candidates: the project's
  tasks whose branch tip is in `after` and wasn't in `before` (one
  `for-each-ref --merged <after> --no-merged <before> refs/heads/atlas/`;
  `git_panel::task_for_branch` maps a branch to its task). A candidate
  landed unless:
  - it has a completed row whose `result_commit` is in `before..after`
    (Noon merged it);
  - its tip got there by taking the project's branch: the newest entry of
    its own branch's reflog is a fast-forward to, a pull of or a reset to
    that branch (one `reflog show -1`). Today a task ran `git merge main`
    two seconds after another landed; its tip then equals `after` and it
    landed nothing.
  The project's branch reflog entry for the move (`merge atlas/<id>:
  Fast-forward`) names the task when there is one: use it as the first
  evidence, and the ancestry rule for moves it doesn't name (a pull that
  brings a merged pull request).
  A move whose `after` doesn't contain `before` (a reset) records nothing.
- **The row**, one for each task that landed: `request_id`
  `outside:<session>:<after>`, `state` `completed`, `target_ref` the
  branch, `expected_source` the task's tip, `expected_target` `before`,
  `result_commit` `after`, `skip_hooks` 0, both times the detection's,
  and a marker the app can read later (a nullable column added as
  `merge_news::migrate` adds its two, so an older runtime reads the table
  as before). `changed_paths` as `merge_news::try_record` writes it
  (`diff-tree -r --no-renames --name-status -z before after`, at most
  `MAX_PATHS`). `live_sessions`: the project's other tasks that
  `merge_news::Pending::of` would list and whose branch tip doesn't
  contain `after` (one `merge-base --is-ancestor` each).
- **On the message:** insert the rows (in the control loop, as other
  writes are), then `start_waiting()`.
- **Bounds.** Per look: 2 Git commands. Per move: 2, plus one a candidate
  and one a live task. A project with nothing to tell isn't looked at. No
  control-loop turn over 50 ms from this (the "slow control-loop turn"
  line stays silent in the suites).

**Checks.**

- A Rust test table for "who landed", on real repositories in a temporary
  folder: a fast-forward of one task; a merge commit; the user's own
  commit (no row); a task that took the branch right after another landed
  (no row for it); a task with no commits (never); a move containing two
  tasks' tips (two rows); a squash (no row); a reset (no row); a task Noon
  merged (no second row); the same task landing three times (three rows).
- `scripts/test_start_after.py`: a waiting task starts when the awaited
  task is merged in a terminal; the waiting list gives no reason
  meanwhile.
- `scripts/test_parallel_scenario.py` (PA0): a variant where the first
  task lands by `git merge --ff-only` in the project's folder; the second
  is told at its next tool call with the same sentence as after Noon's
  merge (`agents/text.rs` `merged`), once.
- A move made while the runtime was stopped is recorded at the next start;
  one made with the map cancelled, within 60 s.
- Latency: 20 terminal merges in the suite, the row's time minus the
  merge's, p95 under 5 s with the watch; the number goes in the commit.
- An app harness decodes a snapshot holding an outside row and the row
  reads "Merged into main" (`scripts/test_task_rows.swift`).
- An older runtime (the upgrade probes' RC) reads a database holding
  outside rows: `scripts/test_git_activity.py`'s old-runtime case or the
  merge suite's, whichever opens the journal.
- Affected suites, `verify.sh fast`, a private Debug build.

**The review looks hardest at:** a row that is wrong (a task marked
merged that isn't) since PA5 starts work on it and automatic freeing
(PL13) counts its days from it: the cleanup's own proof must still decide
alone what may be deleted, and an outside row must never widen it.

**Docs.** PROTOCOL.md (the snapshot's `integrations` may hold rows Noon
didn't make, and the marker), ARCHITECTURE.md, the provider contract's
"What Noon tells agents", NOON_HELP.md (merging in a terminal is seen),
PARALLEL_SPRINT.md's PA5 note ("a merge Noon makes"), a checklist row for
the user: merge a task in a terminal with another running, and watch the
row and the other agent's terminal.

**Not in it:** moves that land no task, squash and rebase landings, a
different wording in the app for a merge Noon didn't make.

## OG2. A task that took the project's branch itself isn't told about it

**Result.** A running task whose agent runs `git merge main` (or a pull,
rebase, reset or checkout that brings the merged commit into its branch)
is taken out of that merge's `live_sessions`, so it isn't told afterwards
about a merge it already has. Today only Noon's own "Update from …" does
this (`merge_news::updated`, called from `git_ops.rs:348`).

**How.** In the server's `Event::Git` branch (`server.rs:2549–2591`,
where `LiveSet::observe` already reads `*:finished`), a finished `merge`,
`pull`, `rebase`, `reset`, `checkout`, `switch` or `cherry-pick` in a
task's workspace queues `merge_news::updated` for that task on a worker
(it runs `merge-base --is-ancestor`: never on the control loop), one at a
time a task, a second request while one runs coalesced into one more run.
Rows it must read: Noon's merges and OG1's alike.

**Checks.** `scripts/test_agent_facts.py`: after another task's merge, a
task that runs `git merge <branch>` in its workspace gets no merge news at
its next prompt and tool call; one that doesn't still gets it once.
`agents/merges_tests.rs` for the rows. Without Trace2 (the user's own
Trace2 target preserved) nothing changes and the limit is written in the
worktable's Known limits. Affected suites, `verify.sh fast`.

**Not in it:** telling the agent what its own merge brought (it saw Git's
output).

## OG3. What Git writes isn't the agent's edit

**Result.** While a Git command that rewrites files runs in a task's
workspace, and for a short settle after it, the files it writes are not
journaled as `workspace_watch` edits: the task's last touch, its token,
the tiles, AF1's 60 s notes, `noon_file`, `noon_status`, the terminal
tier's Working and PA1's "you read" all stay where the agent left them.
The change list and the map's overlay still follow, from the relist a
finished Git command already asks for (`coordination/triggers.rs`,
`meaning`, lines 122–167).

**What exists.**

- The watcher (`workspace_watch.rs`) and the Trace2 reader
  (`git_activity.rs`) both live in the task's supervisor process. "A Git
  command is running here now" exists only as `TraceReducer.active`
  inside the reader's thread; nothing exposes it.
- The watcher batches paths for 250 ms (`DEBOUNCE`) and the runtime
  stamps a record when it receives it, so Git's files are journaled after
  `finished` (280 ms after, on November 20). A rule that compares journal
  times is too late and too loose; the mark has to be made when the
  filesystem event arrives (`observe`, lines 305–358).
- The one existing exemption is the user's own save (`OwnWrite`,
  `workspace_watch.rs:170–201`, announced by the runtime through
  `Control::OwnWrite`): the pattern to follow.
- Noon's own Git in a running task's workspace ("Update from …", discard,
  a commit whose hook rewrites files: `server.rs` `git_write`,
  `git_ops.rs`) isn't traced and isn't exempt either: every file an update
  brings is charged to the agent.
- Consumers that count a watcher edit, each wrong today after a merge:
  `presence.rs` (last touch, the brief's "last edited", `noon_status`),
  `agents/facts.rs` `recent_edits` (AF1), `agents/facts/merges.rs`
  `looked_at`, `busy.rs` (Working), the app's `observedFiles`
  (`ArchitectureOverlay.swift:106–150`).

**How.**

- The reducer publishes one fact to its process: whether a command of
  `checkout`, `switch`, `restore`, `reset`, `merge`, `rebase`,
  `cherry-pick`, `revert`, `stash` or `pull` is active in this workspace,
  and when the last one ended (a counter and a time behind atomics or one
  small lock; child commands have their own ids and count too).
- `observe` drops a path that arrives while one is active or within the
  settle after the last ended: it never becomes pending, so it makes no
  edit, no `tracking_limit` gap from the burst and no `busy.wrote`.
- The runtime announces its own Git writes in a task's workspace to the
  supervisor the way it announces a save (begin and end, with a deadline
  so a lost end can't silence the watcher), setting the same fact.
- The settle is measured, not guessed: start at 500 ms, and set it to
  what makes the check below pass on this Mac and on the Linux tier.
- `add`, `commit`, `rm`, `mv` aren't in the list (they write what the
  agent decided). `git apply` and `git am` aren't traced at all and stay
  edits, which is right: a patch the agent applies is its edit.
- No journal vocabulary changes: records are absent, not relabelled, so
  an older runtime and app read the journal as before (`activity.rs`
  `validate`, `Activity.swift`).

**Checks.**

- `scripts/test_workspace_watch.py`, with real Git under the stand-in
  provider: a fast-forward bringing 200 files, a checkout of 1,000, a
  `stash` and `stash pop`, a `reset --hard`: 0 `workspace_watch` edits
  journaled in 50 runs of each; a `sed -i` on a file 2 s after the command
  ends is an edit; a hook-reported edit during the command is still
  journaled (`claude_hooks`).
- `scripts/test_last_touch.py`: the last touch doesn't move on a merge.
  `scripts/test_agent_facts.py`: another task's brief and a note don't
  name a file Git wrote. `scripts/test_terminal_busy.py`: a terminal task
  running `git checkout` isn't Working from it.
  `scripts/test_workspace_update.py`: Noon's update of an idle running
  task journals no edits.
- `scripts/test_codegraph_overlay.py` or
  `scripts/test_coordination_triggers.py`: after the merge the overlay
  equals the workspace's real differences (the relist still runs).
- Rust tests beside `an_announced_save_is_not_an_edit_once_and_temporary_files_never_are`.
- Affected suites on the Linux tier's two watcher suites, `verify.sh
  fast`, a private Debug build.

**Known limits to write down:** with the user's own Trace2 target Noon
doesn't trace, so nothing changes; Git run inside a task's copy of another
project isn't traced; another program writing in the workspace during the
command and its settle is missed by the watcher (its hook-reported edits
still count).

## OG4. A task lands with one command, and edits the worktable last

**Result.** `scripts/land.sh`, run in a task's workspace, refuses or lands:
it runs the static checks on the tree `main` will have, fast-forwards
`main` in the main checkout, pushes, updates the Play folder and prints
one line a step and what blocks, if anything. `main` can't go red on a
static check unnoticed, and parallel tasks stop conflicting in
`docs/WORKTABLE.md`.

**How.**

- `scripts/verify.sh static`: a tier holding the Python checks and
  `cargo fmt --check` that `fast` runs today (one list, used by both;
  `fast` keeps running them). Time it; the bar is under 60 s.
- `scripts/land.sh` (`--dry-run` prints the plan). It refuses, with the
  reason and exit 1, when: the workspace is on `main` or has uncommitted
  changes; the branch doesn't contain `main` ("take main first: `git merge
  main`"; it never merges for the agent, a conflict needs judgement); the
  main checkout (the first entry of `git worktree list --porcelain`) isn't
  clean and on `main`; `verify.sh static` fails; `noon-sparkle-key.txt` is
  tracked. Then: `git -C <main> merge --ff-only <branch>`, `git push
  origin main`, the task branch's remote copy deleted if it has one, and
  the Play folder (`~/Developer/atlas-play`) moved to `main` when its
  status is clean, reported as blocked otherwise (CLAUDE.md's rule; never
  stashed or overwritten).
- It lands only the branch checked out where it runs. It doesn't replace
  the affected suites, the Debug build or the fresh review, and makes no
  release.
- AGENTS.md: "Work where Noon can see you" and "Push as you go" name the
  script instead of the hand-typed merge; a new rule under "Concise
  evidence": `docs/WORKTABLE.md` is edited only in a task's last commit,
  made after it took `main`, immediately before landing. CLAUDE.md's Play
  section says the script does the update and the final message still
  reports it.
- First commit of the ticket, if no landed task did it by then:
  regenerate `Core/Sources/AtlasCore/RuntimeCapabilities.swift`
  (`scripts/generate_capabilities.py`), so `main`'s static checks pass.

**Checks.** `scripts/test_land.sh` on disposable repositories (a bare
origin, a main checkout, a task worktree and a Play worktree, their paths
given by environment variables the script reads only in tests): each
refusal with its exit status; a landing that pushes and moves Play; a
dirty Play reported and left alone; a red static check landing nothing.
`verify.sh static` and `verify.sh fast` exit 0. Documentation checked by
links and diff.

## OG5. A dialog asked in the middle of an operation doesn't hold the window

**Result.** While "Remove this task?" (and the other confirmations asked
inside an operation) is open, the window behind it keeps updating and the
freeze detector logs nothing; a real stall is still logged and sampled.

**First, the proof** (stop and record what was found if it fails): a
Core test that runs a nested run loop inside a block on the main queue
and inside a main-actor `Task`, and shows that `DispatchQueue.main.async`
blocks and other main-actor tasks don't run until it returns, while a
nested loop entered from a plain run-loop callout lets them run. That is
the reading of November 20's sample (`Logs/stall-20261120-153328.txt`:
`AtlasStore.removeSession` → `NSAlert runModal`, 9.69 s) and of
`MainThreadWatchdog.swift` (its ping is `DispatchQueue.main.async`, line
61).

**How.**

- One presenter in the app, `await`-ed, built on
  `NSAlert.beginSheetModal(for:)` when the window exists (the existing
  `WorkspaceCheckSheet`, `AtlasStore.swift:925–950`, already does this)
  and on `runModal()` only where no window does.
- The call sites inside `perform`'s task or an async function use it:
  `AtlasStore.swift` 653, 780, 793, 855, 871. Each other `runModal()` (17
  of the 22: `AtlasApp.swift` 306, 334, 342; `AtlasStore.swift` 497, 719,
  748, 893; `AtlasStore+Diagnostics.swift` 20, 31, 38, 150;
  `AtlasStore+Performance.swift` 73; `ProjectSetupModel.swift` 38;
  `WorkspaceCleanupView.swift` 458, 472, 487; `LiveSessionsView.swift`
  260) is read once and either moved or listed as called straight from an
  event, where the main queue keeps draining.
- `scripts/check_modal_calls.py` in the static checks: a `runModal()` in
  `Atlas/` outside that list fails, with the line saying to use the
  presenter.
- The watchdog isn't changed to ignore dialogs: a held main queue is a
  real hold.

**Checks.** The proof test; the presenter driven with an injected sheet
function (first, second and cancel responses, and that code after it runs
on the main actor); the new check and its self-test;
`MainThreadWatchdogTests`; a private Debug build. Not checkable here: how
a sheet looks and that the keyboard reaches its buttons; a checklist row
for the user (remove a task from Play with an agent working on the map:
the tokens keep moving behind the question; `runtime.log` gains no
"stalled" line).

## OG6. The code graph forgets a task whose folder is gone

**Result.** A task whose workspace folder no longer exists is dropped
from the code graph's followed set and its overlay removed; it is
followed again when the folder is back (at the next start, or when the
task resumes). The log line "task …'s changes weren't indexed: open the
task's worktree: No such file or directory" stops repeating (26 tasks at
each of today's moves of `main`).

**What exists.** `restore()` (`server/startup.rs:124–138`) follows every
task the cleanup journal didn't fully remove; `fully_removed`
(`workspace_cleanup_journal.rs:2101–2116`) reads a record, never the
folder, and `dispatch_live`'s `known` (`server.rs:2643–2673`) uses the
same test, so `retain` keeps their overlays. `base_changed`
(`coordination/triggers.rs:342–353`) relists every followed task; the
child fails at `overlay.rs:298–305` before reading anything and answers
`failed`, which the runtime logs (`indexer.rs:335–341`) and treats as
done until the next base. A drop exists and is confirmed
(`LiveSet::drop_session`, `Indexer::drop_session`, the child's
`dropped`). Nothing follows a task again but a start, a resume or a
restart.

**How.** A missing folder (not a directory at its path) is not followed
at `restore()`, and is left out of `known`; a `failed` answer whose cause
is the worktree not existing drops the task (`drop_session`, the overlay
goes) instead of only logging. Any other failure (permissions, a file in
its place) keeps today's behaviour, logged once a task while its reason
is the same, as edge notes are (`notes_logged`). `server.rs:802–819`
already computes `folder_missing` for the snapshot.

**Checks.** `coordination/triggers/tests.rs` and
`scripts/test_codegraph_overlay.py`: three ended tasks, two folders
deleted by hand, a restart and three base changes: no "weren't indexed"
line, two overlays gone from `project.map.live`, the third still
followed; a folder put back is followed after a restart. `overlay/tests.rs`
keeps `a_worktree_that_is_gone_fails_without_writing`. ARCHITECTURE.md's
"every task whose workspace remains" then says what the code does.
Affected suites, `verify.sh fast`.

## OG7. A new Swift file needs no entry in the Xcode project

**Result.** Adding `Atlas/Models/X.swift` or `Atlas/Views/X.swift`
compiles into the app with no edit to `atlas.xcodeproj/project.pbxproj`,
so two tasks that each add a file no longer conflict there and no id
counter is shared. Start when no open task adds a Swift file (the Git
panel task adds four, Find in Files one).

**What exists.** `objectVersion = 56`, one target, 106 Swift files, all
in the target, none excluded; groups `A…012` (Models) and `A…013` (Views,
with three `Hosts/…` files by path) and the Sources phase `A…003` each on
one line. No script writes the file; `scripts/build-remote-runtime.sh`
reads only `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`; harnesses
pass file paths or globs to `swiftc`; `render_screens.sh` links every
object of the private Debug build, so its membership comes from Xcode.
`Atlas/Info.plist` (used by `INFOPLIST_FILE`), `Atlas/Assets.xcassets`
and the `Atlas/Resources/elk` folder reference (loaded with
`subdirectory: "elk"`) are not Swift and stay as they are.

**How.** `objectVersion = 77`; `Atlas/Models` and `Atlas/Views` become
`PBXFileSystemSynchronizedRootGroup`s in the target's
`fileSystemSynchronizedGroups`; their file references and build files go;
`AtlasApp.swift`, the plist, the assets, `elk` and the documents keep
their entries. Nothing else of the file is reformatted.

**Checks.** A private Debug build exits 0 and its object list equals the
one before (106 names, compared sorted); a scratch commit adding an empty
Swift file under `Atlas/Views/Hosts` builds with no project edit;
`scripts/render_screens.sh --check` and the app tier's harness suites
exit 0; `xcodebuild -list` reads the project; Noon's own map of this
repository still puts `Atlas/Models` and `Atlas/Views` files under the
app (the analyzer's synchronized-folder rule, `scripts/test_swift_graph.py`;
report the counts before and after). The worktable's line on project ids
goes. Not run: a Release build (the next candidate's) and Play (the
user's: press Play once after it lands).

---

## Left out, with why

- **The branch moving without a task landing** (the user's commit, a pull
  of others' work): the same news is worth telling, but a row needs a task
  (`integrations.session_id`), so it needs its own record and its own
  sentence. After OG1, with what OG1 measured.
- **The journal's mix.** 48 % of its 4,096 records were `tool_started`
  and `tool_finished` pairs, so three agents turn it over in about 2.6 h.
  Folding a pair into one record changes the vocabulary an older runtime
  and app must read (one unknown record fails a whole page), so it needs
  its own design.
- **The overlay's delay after a move of `main`:** 5–15 s from a task's
  first change to its overlay, most of it relisting every followed task
  (OG6 removes 26 of today's).
- **Found on the way, each a line for FOLLOW_UPS.md when its file is next
  touched:** `coordination/triggers.rs:155` lists `am`, which Trace2's
  allowlist never reports; `scripts/check_failure_colours.py` globs
  `Atlas/Views/*.swift` and misses `Views/Hosts`; `agents/tests.rs:1259`
  seeds a watcher edit with the value `modified`, which `validate` would
  refuse.
- **Leftover `git` processes of the `atlas-g07-real` fixtures** (six
  today, one made by a running task's test run): already a Known limit.
