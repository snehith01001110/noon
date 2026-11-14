# The across-projects sprint (XP0–XP11)

Written by Fable 5.2 (xhigh) on November 13, 2026, at the user's request:
"review how we handle the map when we have multiple projects imported into
noon. i want to be able to show all projects within a remote session host,
i want to also be able to just show one of these projects, and both when
connected locally. i also want to start a session from a folder and the
agent token should follow it if it ends up interacting with files in
another folder. the agent token should be able to go anywhere on the shown
map." The user asked for questions first, then thorough research, then the
tickets; another session executes them. Each ticket names its files and its
bar, so a session with no memory of this research can take it cold.

**Executor and reviewer:** the user's choice of model. Tickets marked
**[Opus 5.5, Fable 5.1 or Fable 5.2, high+]** touch the activity journal,
the workspace lifecycle or the canvas's observation path and need one of
those models (AGENTS.md's model check: warn and pause on a mismatch); the
rest are untagged. Review as AGENTS.md says: one fresh reviewer per ticket,
blockers and majors only.

## Status (November 13)

Complete: XP0–XP11 are on `main` through `bcc7f958`, each reviewed, with
the final private Debug, fast and runtime gates exit 0 (`build/XP11/`).
Visual and hands-on acceptance is the user's (the checklist's XP rows).
Three halves, each useful alone: the map shows any
set of projects (XP1–XP3); a token follows its agent into any imported
project (XP0, XP4, XP5); a task gets its own copies of other projects
(XP6–XP11).

## Settled with the user (November 13)

Asked one at a time; don't ask again.

1. **What the map shows is any set of projects the user ticks**, with
   shortcuts for "all on this computer" (this Mac or one SSH host) and
   "just this one". "All projects" stays. The last ticks are remembered;
   no named sets.
2. **Several projects are packed to fit the window, grouped by computer**,
   by Noon; no dragging.
3. **An agent that moves into a project the map isn't showing adds that
   project to the map.**
4. **Plain folders keep today's one-time setup** (FD1–FD3: Noon sets up
   Git with consent). Git stays the foundation; a project imported that
   way gets everything below.
5. **A task that works in another project edits its own copy of it**,
   reviewed and merged per project, not the original folder.
6. **How tasks get those copies was left to this research**, "following
   best practices, on scalability, reliability and maintainability" (The
   decision, 4–7). The user's own example (a folder of skills that
   manages a backend and a UI repository, as siblings or nested) is one
   use among many: nothing here is specific to it.

## For the executor: how to work these tickets

The working rules and the check commands are AC_SPRINT.md's "For the
executor" (workspace, review, `verify.sh` tiers, pitfalls) and AGENTS.md.
This sprint adds:

- **Never change `iso-code` or an ownership check.** Every workspace stays
  `<data>/workspaces/<its record's id>` on branch `atlas/<its record's
  id>` (`OwnerIntent`, re-derived by inspection, reconciliation, adoption,
  incomplete marking, cleanup, resume and erase). A task's copy of another
  project is its own record with its own id, so all of that holds as it
  is. A ticket that seems to need another path or branch is wrong: stop
  and record why.
- **Data comes first.** XP6–XP8 change workspace creation and the task
  lifecycle: their checks include data preservation, concurrency and
  interruption (AGENTS.md), written before the change. A failure keeps
  every file already created, as today.
- **Compatibility, one rule each way.** A request field or method an older
  runtime doesn't know is sent only when `hello` lists its capability
  (`session.start` denies unknown fields). Snapshot and record fields the
  app adds are optional and decoded leniently. The journal's new record
  shape is unreadable to a runtime or app from before XP4, as N10's and
  N11's kinds were to those before them: put the line in the worktable's
  Known limits when XP4 lands.
- **Files at their limits (N9):** `WorkspaceCanvasView.swift` (1814),
  `ArchitectureMapController.swift` (1280), `InspectionCoordinator.swift`
  (1729), `server.rs` (3626), `codex.rs` (1423), `provider.rs` (1189),
  `database.rs` (1161), `agents/facts.rs` (1123). Split before adding: each
  ticket names the new file. New Swift files need
  `atlas.xcodeproj/project.pbxproj` entries (the worktable says the last
  ids used); stage `scripts/file_sizes.txt` lowerings only for files being
  committed.
- **Words.** The user never sees "member", "worktree", "checkout",
  "scope", "place" or "record". A task's workspace of another project is
  "its own copy of backend"; the folder the user imported is "backend's
  own folder"; a computer is "This Mac" or the host's name; what the map
  displays is "the map shows". `Core/Sources/AtlasCore/UserText.swift`
  holds every sentence.
- **Paid runs:** none before XP11. XP0 is unpaid (the stand-in model).
- Logs under `build/XP<N>/` of the main checkout. Review minors go to
  FOLLOW_UPS.md the same day.

**Decisions taken here under the user's delegation (item 6); the user can
reverse any before XP6 starts, and each is listed under the worktable's
Waiting on the user:**

1. The other projects a task works in are chosen when it starts ("Also
   works in"), and the choice is remembered per starting project.
2. A task's copies are separate folders, not arranged like the originals:
   `../backend` from the task's folder doesn't lead to its copy. The agent
   is given the copies as working folders and told where they are. (The
   question put to the user said copies would be "arranged like the
   originals"; the research below found that isn't safe to build now. This
   is the one place the plan differs from what the user was shown.)
3. Claude Code loads the instructions (`CLAUDE.md`, rules) of a task's
   copies, as it would in each project.
4. Noon tells an agent, once, when it edits a project's own folder, and
   names its copy if it has one. It never blocks the edit (AC6's decision
   stands).

---

## The question

Noon holds several projects, on this Mac and on hosts over SSH. How does
the map show the ones the user wants together, and how does an agent's
token stay truthful when the agent works in more than one of them, without
weakening what a task is: an isolated workspace per project, reviewed and
merged per project?

## What the code says

Read on November 13 (two Explore reports and direct reading; line numbers
approximate).

1. **The map's scope is everything or one project.** `CanvasScope` is
   `.allProjects` or `.project(id)`
   (`Core/Sources/AtlasCore/WorkspaceState.swift:3`). "All projects" mixes
   every computer; nothing scopes to a computer. The sidebar groups
   projects under a header per SSH host with no action on it, this Mac's
   projects under none (`Atlas/Views/NavigatorRails.swift:183–196`,
   `Views/Hosts/HostSectionHeader.swift`); the toolbar's picker is a flat
   list (`ContentView.swift:177–189`). The Tasks list isn't filtered by
   the scope.
2. **Several projects are one column.** `ArchitectureMapPacking.pack`
   stacks blocks at x = 0 (`ArchitectureMap.swift:653`); a collapsed or
   unmapped project is a 360-pt header. Nothing is drawn between blocks.
3. **The saved layout knows one project or none.**
   `graph-layout-v1.json` holds `focusedProjectID` and viewports keyed by
   `projectID` (nil is All projects); a second nil viewport makes the
   loader reject the whole file
   (`WorkspaceLayoutPreferences.swift:31–71`). Unknown JSON keys are
   ignored.
4. **About twenty places read the scope**, all as `if case .project`:
   the Explorer's sections, the details pane's default, Go to File's
   preferred root, the new task's default project, Back and the handoff,
   Locate, which maps are read (`architectureMap.isShown`,
   `AtlasStore.swift:263`), which project is laid out first and polled
   fastest (`InspectionCoordinator.swift:568`), and the toolbar title. The
   list is in XP1.
5. **A token never leaves its project's block.** `agentTokens` places a
   task only among `mapSessions.filter { $0.projectID == block.projectID }`
   (`WorkspaceCanvasView.swift:221`); every host key and `sceneKey` starts
   with the project id, and `trace` draws a trail only inside one scene
   (`:208`, `:428`). A touch is a repository-relative path with no project
   (`ArchitectureTouch`, `SessionLastTouch`).
6. **A file outside the task's workspace is never recorded.**
   `provider::file_identity` (`Runtime/src/provider.rs:821`) accepts only
   files under the one workspace. A Claude Code file tool's path in
   another checkout of the *same* repository becomes a file-less `outside`
   count (N10, `outside.rs`); a path in *another* repository leaves
   nothing. Shell reads look at nothing outside the workspace
   (`shell_reads.rs:73`). Codex has no `outside` at all, and its edits
   reach the journal only through the workspace watcher, which watches
   the one worktree (`workspace_watch.rs:205`, `supervisor.rs:409`). The
   hook process has the absolute path and `cwd`; the packet it sends
   carries only a file id.
7. **A journal record belongs to its task's own project.**
   `activity::validate_owner` refuses any other `project_id`
   (`activity.rs:90`); the app's `belongs(to:)` requires the same
   (`Activity.swift:100`). Both the runtime and the app validate every
   record of a page and fail the page on an unknown shape
   (`activity.rs:169`, `Activity.swift:305`).
8. **Nothing maps a path to a project.** Projects are looked up only by
   exact `common_dir` at registration (`repository_identity.rs:252`).
   `outside::common_dir` already walks from a path to the nearest `.git`
   and its common folder, and a task workspace's `.git` resolves to its
   project's common folder, so one lookup finds the project of a file in
   any checkout of any imported project.
9. **A task is one record, one workspace, one process.** `sessions(id,
   project_id, data)`, `Session.workspace`, `Session.branch`
   (`database.rs:15`). The path and branch are *derived from the id*:
   `iso-code`'s `OwnerIntent` validates `<data>/workspaces/<session_id>`
   and `atlas/<session_id>`, and nine places re-derive and compare them:
   inspection (`workspace_lifecycle.rs:74`), reconciliation
   (`workspace_reconciliation.rs:239`), adoption
   (`workspace_adoption.rs:139`), incomplete marking
   (`workspace_incomplete.rs:256`), the cleanup preview and journal
   (`workspace_cleanup_preview.rs:702`, `workspace_cleanup_journal.rs:
   905`), resume (`server.rs:1701`), erase (`server.rs:718`) and the
   supervisor (`supervisor.rs:390`). Review, merge preflight, files,
   forecasts, the code graph's overlays and the Git panel read a
   session's stored workspace, branch and project and are keyed by
   session id.
10. **The agent starts in its workspace with no other folder.** Cwd is
    the workspace (`supervisor.rs:523`). Claude Code gets `--plugin-dir`,
    `--session-id` (or `--resume`), `--mcp-config`, `--allowedTools`;
    Codex `--no-daemon` and `-c` options (`provider.rs:261`,
    `codex.rs:494`). No `--add-dir`, no sandbox or permission option.
    Noon's own options never go through `session.args` (the runtime
    refuses an observed task with arguments).
11. **What agents are told is per project.** `Facts::open_waiting` keeps
    one project's tasks (`agents/facts.rs:470`); `noon_file` and the
    notes refuse a path outside the workspace (`agents/mcp.rs:267`,
    `agents/hooks.rs:433`).
12. **Each computer has its own runtime and database** (`server/
    startup.rs:57`, `HostConnection.swift:308`). The app refuses a task
    whose project belongs to another computer (`RuntimeDirectory.swift:
    50`). An agent on one computer can't touch another's files, so a
    token only ever moves among one computer's projects.
13. **Nested folders.** A separate repository inside a registered project
    registers as its own project; nothing checks that one root contains
    another. Folder setup's `git add -A` records a nested repository as a
    gitlink (FOLLOW_UPS.md). The map and the file listings count a nested
    repository and don't look inside (`inventory.rs:981`,
    `files.rs:313`).
14. **Budgets.** 20 tasks preparing or running (`server.rs` `MAX_RUNNING`);
    20 workspaces a repository (`iso-code`); one creation at a time per
    repository under its operation lock, 45 s once it holds the lock, a
    10-minute wait for it. This repository's own task workspaces take
    28 GB.

## What the research says

Sources at the end. Official documentation or source was read for each
claim; "not documented" is marked and measured by XP0.

1. **Two patterns exist for a task across repositories.** (a) A plain
   parent folder holding one worktree per repository, the agent started in
   the parent (Vibe Kanban since December 2025, the `mwt` tool, Zed's
   per-repository worktrees, the cloud environments of Cursor, Paradev and
   Devin). (b) One repository's worktree as the home, the others added as
   working folders (Conductor: one workspace per repository, "the review
   and PR unit", then `/add-dir` the others; the Codex app: several
   folders, one primary; Claude Code's and Gemini CLI's own flags).
   Several tools remain one repository per task (Copilot's cloud agent,
   OpenHands, Claude Squad).
2. **The repositories are declared up front**, per workspace, project or
   environment. No tool discovers them as the agent wanders or makes a
   second worktree lazily; Cursor's cloud can't add one later.
3. **Review and merge stay per repository** everywhere, under one
   combined view of the changes.
4. **Nobody nests one repository's worktree inside another's.** Tried on
   Git 2.54: the outer `git status` shows the inner folder untracked,
   `git add -A` records it as a gitlink, `git clean -ffd` deletes it, and
   `git worktree remove` of the outer refuses. Every tool of pattern (a)
   uses a non-Git parent with sibling worktrees; none mirrors an arbitrary
   original arrangement, so `../backend` works there only when the
   originals were siblings with those names.
5. **Starting in a bare parent folder loses each repository's own
   configuration.** Vibe Kanban's users report repository commands "not
   found" in a multi-repository workspace (its issue 2689) and it now
   writes a parent `CLAUDE.md` that imports each repository's. Codex
   doesn't discover `AGENTS.md`, skills or configuration from secondary
   folders.
6. **Claude Code (2.1.323 installed).** `--add-dir <directories...>`
   gives file access under the session's own permission mode ("readable
   without prompts… editing follows the current permission mode"); it
   doesn't persist and must be passed again on `--resume`. Skills,
   commands and subagents in an added folder's `.claude` load;
   `CLAUDE.md` and rules load from added folders only with
   `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1`; hooks and other
   settings load only from the starting folder. Without `--add-dir`, a
   read outside the working folders asks once, and edits there ask. The
   file tools' `tool_input.file_path` is always absolute; the payload's
   `cwd` moves when Claude runs `cd`, and a `cd` outside the working
   folders is reset. Not documented: whether hooks fire for files in an
   added folder, whether the model is told which folders were added, and
   whether the trust question is asked for them.
7. **Codex (0.167.0 installed).** `--add-dir <DIR>`, repeatable, makes a
   folder writable beside the workspace (ignored when read-only). By
   default only the current folder and temporary folders are writable;
   outside them Codex asks, or fails with approvals off. Inside every
   writable root `.git` and the Git folder it points to stay read-only,
   as in today's single-workspace tasks. Hook payloads carry `cwd`; for
   shell commands it is the command's own folder since 0.166.0 (the
   session's in 0.160–0.165). `apply_patch` sends the raw patch text:
   paths as the model wrote them, relative to the turn's folder, with no
   absolute form.
8. **The known failure is an agent editing the original.** Claude Code's
   own worktree users reported subagents returning the main checkout's
   absolute paths and edits following them (its issues 48252, 59628);
   Claude Code now blocks file-tool edits into the main checkout of the
   repository it was launched from, and says no check tracks what a shell
   command writes.
9. **Disk and time are the scaling limit.** Codex keeps 15 worktrees,
   Cursor 25 a machine; emdash froze 40 s creating one in a large
   monorepo. Mitigations elsewhere are sparse checkouts; none creates
   secondary worktrees for projects a task didn't name.

## As measured (XP0, November 13)

`measure_agent_channels.py --scenario folders`, unpaid (the stand-in model
on 127.0.0.1, private app data and agent settings). A task's workspace in
`home`; `other` is a second repository passed with `--add-dir`; `loose` is
a plain folder passed to nothing. Both outside any repository and any
temporary folder. Records: `build/XP0/final-20261113-131227/` (both
agents, Claude Code 2.1.325, Codex 0.169.0) and
`build/XP0/20261113-130802-codex/` (Codex 0.167.0, its first turn: the
same answers). Every answer is read from a recorded hook payload, request
body or tool result.

| Question | Claude Code 2.1.325 | Codex 0.167.0 / 0.169.0 |
| --- | --- | --- |
| Hooks fire for files in the added folder | Yes. `PreToolUse` and `PostToolUse` for `Read`, `Edit`, `Grep`, `Glob` and `Bash` there. A call that asks gets `PreToolUse` then `PermissionRequest` (and no `PostToolUse` when refused). | Yes. `PreToolUse` and `PostToolUse` for every shell command (`tool_name` `Bash`) and patch (`tool_name` `apply_patch`). |
| Hooks fire outside every working folder (`loose`) | Yes, the same events. | Yes, the same events. |
| `tool_input.file_path` | Absolute, as the model wrote it (the stand-in wrote absolute paths). | No file field: a patch's `tool_input.command` is the raw patch text. |
| `Grep`/`Glob` `path` | Exactly as the model wrote it: an absolute `path` stays absolute, a relative `Glob` `path` (`../../…/other`) stays relative and resolves against the payload's `cwd`. In the default permission mode 2.1.325 offers neither tool (`tools[]` lacks them; a call gets "No such tool available: Grep … search file contents with `grep` via the Bash tool"); they're offered when `--allowedTools` names them. | No search tool: `grep -rn` runs as a shell command (`Bash`). |
| `cwd` after `cd <other>` | The `cd` command's `PreToolUse` has the workspace; its `PostToolUse` and every later call have `<other>` and keep it (a later `Read` in `loose` too). | `cd <other> && cat b.txt` leaves `cwd` the workspace (both events, and the next plain command). A command with `workdir: <other>` has `cwd` `<other>`; its `tool_input` holds only `command`, no `workdir`. |
| `apply_patch` payloads | — | `tool_input.command` is the patch exactly as written: `*** Update File: ../../…/other/b.txt` stays relative, an absolute path stays absolute. No per-call folder: `cwd` is the task's workspace, the folder relative paths are relative to. Keys: `cwd`, `hook_event_name`, `model`, `permission_mode`, `session_id`, `tool_input`, `tool_name`, `tool_use_id`, `transcript_path`, `turn_id` (`tool_response` after). |
| The model is told the added folder | Yes: the first request's environment section lists "Additional working directories: `<other>`". `loose` is never named. | Yes: `<environment_context>`'s `<workspace_roots>` lists the workspace and `<other>`, and the permissions text says "The writable roots are `<other>`, `/private/tmp`, `$TMPDIR`, the workspace". `loose` is never named. |
| Questions asked (default permissions) | Print mode refuses what would ask, with a `PermissionRequest` hook first (no `tool_use_id`; suggestion `setMode acceptEdits`). Asked: `Edit` in `<other>`; `echo x > <other>/c.txt` ("Output redirection … needs approval. The path is inside the working directories … and Claude Code asks before a shell command creates, changes or removes files there"); `Read` in `loose`. Not asked: `Read` and `cd <other> && cat` in `<other>`. With `--allowedTools Read,Edit,Grep,Glob,Bash` nothing asked, `loose` included. | Asked once: the patch of `loose/l.txt` ("Would you like to make the following edits?", a `PermissionRequest` hook without `tool_use_id`). Not asked: everything in `<other>`, and `cat` of `loose/l.txt` (the sandbox reads anywhere). |
| Resume with the flag | `claude -p --resume <id> --add-dir <other> -- <prompt>` accepted; a `Read` in `<other>` ran without a question. | `codex resume --add-dir <other> --last --no-daemon …` (through the runtime's `session.resume`) accepted; a patch and an `echo >` in `<other>` ran without a question. |
| Resume without the flag | The same `Read` asked (refused in print mode): `--add-dir` must be passed again. | A patch and an `echo >` in `<other>` still ran without a question. Codex sent no new environment context on resume; the thread keeps its first one (writable roots with `<other>`). |

Not observed: Claude Code's interactive dialogs and folder-trust question
(the measurement runs print mode, which refuses instead of asking, and
skips the trust dialog); a relative `Grep` path or `Read` path (the
stand-in sent one relative `Glob` path); Codex 0.160–0.165's `cwd`; Codex
resume on 0.167.0 (measured on 0.169.0 only); a Claude resume through the
runtime (print mode needs a prompt, so the wrapper resumed it directly,
without Noon's plugin). Codex runs as `gpt-5.5` against the stand-in
because Codex offers `apply_patch` only to catalogued models.

### As measured with real agents (XP11, November 13)

`ATLAS_REAL_AGENTS=1 scripts/test_real_agents.py
RealAgentTests.test_task_across_two_projects`, one paid run each, through a
private runtime built from XP10 with private app data; the task starts in
`shop-web` and also works in `shop-api`. Records under `build/XP11/run-1`
(Claude Code 2.1.325), `run-2` (Codex 0.169.0) and `run-3` (Claude Code,
its instruction naming `shop-api`'s own folder by its absolute path).

| | Claude Code 2.1.325 | Codex 0.169.0 | Claude Code, original path given |
| --- | --- | --- | --- |
| Questions answered | Folder trust only (the user's settings run it in auto mode) | Folder trust only | Folder trust only |
| Where the edits landed | `index.js` in the task's workspace, `server.js` in its copy; both originals clean | The same | The same: the copy, after the brief |
| How it edited | Compound shell commands (`cd …; sed -i …`, `cat > …`): written files seen by the watchers, each under its own record (the copy's under the copy); a `cat -n` of the copy's file is a read of the copy | Shell commands and one `apply_patch`; written files seen by the watchers under each record | As run 1 |
| What it was told | The brief naming the copy and its original, to the model (it isn't drawn in the terminal; the task's activity has it); no other task ran, so no note | The same | The same; no original-folder note (it never edited there) |
| What it asked Noon | Nothing | Nothing | Nothing |
| Merges | `shop-api` then `shop-web`: both clean, completed | The same | The same |

The agents' closing messages said the work was in the copy and that Noon
reviews and merges it (Claude). Both agents ran the server and the client
to check their change (a process on port 3000 of this Mac during the
turn). In default permissions the test approves only Claude's edit dialogs
for the two files, never a shell command. Nothing touched
a folder outside the fixtures (no `outside` record, originals clean until
the merges); no text but the recorded screens was read (no transcript, no
usage read).

## The decision

**The map shows any set of projects. A token stands wherever its agent
last touched a file of an imported project, in whichever checkout. A task
that should work in other projects is given its own copy of each when it
starts, and each copy is reviewed, merged and cleaned like any task's
workspace.**

1. **Scope is a set.** `CanvasScope` gains `.projects(Set)`; All
   projects, one computer's projects and a single project are ways of
   choosing it. Remembered in the saved layout in fields older builds
   ignore.
2. **A place is (project, which checkout, file).** When a hook's path
   isn't in the task's own workspace, the hook process resolves it: the
   nearest `.git` above it, its common folder, the imported project with
   that common folder. The record says the project and whether the file
   is in the project's own folder or another checkout. It is N10's
   `outside` record, now naming the file. Nothing is recorded for a path
   in no imported project.
3. **The token goes there.** The app places each task where its newest
   touch is, in that project's block, draws the move between blocks, adds
   a project the token moves into, and says on the card and row when an
   agent is in a project's own folder rather than a copy.
4. **Copies are declared when the task starts** ("Also works in", up to 8
   projects of the same computer, remembered per starting project). This
   is what every comparable tool does (research 2), and it is the only
   predictable cost: a copy is a full checkout, so copies of every
   project on a computer for every task would multiply disk and start
   time by the number of projects, and a failure in an unrelated project
   would stop a task that never needed it.
5. **A copy is a task record of its own, without a process.** One more
   `sessions` row per extra project: its own id, so its workspace is
   `<data>/workspaces/<id>` on `atlas/<id>` and every ownership check
   holds unchanged; `copy_of` names the task. It mirrors the task's
   state. Review, the merge and its journal, cleanup, reconciliation,
   files, the code graph's overlay, forecasts and the Git panel are keyed
   by a session id and its stored workspace, so they work for a copy
   without knowing what one is. This is Conductor's shape (a workspace
   per repository, linked into one session).
6. **The agent starts in the task's own project and is given the copies
   as working folders** (`--add-dir` for both agents), so its own
   project's instructions, skills and hooks load as today, and the
   copies' skills (and, for Claude Code, their `CLAUDE.md`) load too.
   Noon's brief names each copy and its original.
7. **Facts, never blocks.** Where an agent edits a project's own folder,
   Noon shows it and tells the agent once; the edit is the user's
   agent's to make.

### Why not the alternatives

- **A parent folder with the copies arranged like the originals** (so
  `../backend` resolves): the ownership checks pin each workspace to
  `<data>/workspaces/<id>` in `iso-code` and nine places in the runtime;
  moving the task's own workspace under a per-task parent changes all of
  them for one benefit. Nested originals would need one copy inside
  another, which Git and every tool avoid (research 4) and which would
  put one workspace inside another's cleanup. An agent started in a bare
  parent also loses its project's configuration (research 5). If
  hands-on shows relative paths matter, the follow-up is sibling folders
  named after the projects under a per-task parent, with the `iso-code`
  change reviewed on its own.
- **Copies of every project on the computer, automatically:** cost and
  failure grow with the number of projects (decision 4).
- **Copies made when the agent first reaches for a project:** the file
  must exist when the agent opens it; making it then means holding or
  rewriting a tool call, which AC6 ruled out, and no shell command could
  be rewritten reliably. No tool does it.
- **Detecting the set from the folders** (nested or sibling repositories
  are linked): a guess the user has to discover and correct.
- **One task record with a list of workspaces:** every per-session store
  and request (review, merge journal, cleanup journal, overlays,
  forecasts, files roots) would need a second key. A record per copy
  needs none.
- **No copies; the agent works in the other projects' own folders:**
  what happens today with an absolute path, and what the user chose
  against (settled 5). It stays visible and flagged, never the plan.
- **Watching every project's own folder for writes:** a write there has
  no author; only a hook can say which agent made it.
- **A scope per computer as its own kind:** the set covers it, and adding
  a project already shows that project.

### Reliability and scale (the bars)

- A single-project task is byte for byte what it is today: its request,
  its record, its command line, its journal. Every existing suite passes
  unchanged.
- A hook call for a file in the task's own workspace costs nothing new.
  For a path outside it: one read-only open of the database and one walk
  to `.git`, at most 30 ms at p95 (AC2's bar), nothing printed, never a
  non-zero exit.
- A task with k copies (k ≤ 8) prepares them one after another, each
  under its own project's lock, never holding two locks; each has
  today's 45 s and 10-minute limits. Two such tasks started together in
  opposite project orders both start.
- Any failure while preparing leaves every created workspace on disk and
  listed, the task failed with the project named, and no agent started.
- A runtime killed at any point restarts with every record interrupted,
  every workspace kept and each one reconcilable by today's rules.
- Copies don't count against the 20 running tasks; each project's 20
  workspaces still hold.
- 20 projects shown: packing in under 1 ms; whole-map reads only for the
  shown projects, as today.
- A copy's record carries the task's first line, not its instructions:
  the snapshot is read every second.

### Maintainability (the shape)

Two rules carry it: *a place is (project, checkout, file)* and *a copy is
a session row*. New code sits in new files: `Runtime/src/place.rs`
(resolving a path), `Runtime/src/copies.rs` (a task's copies: start,
mirror, guards), `Core/Sources/AtlasCore/TaskWhereabouts.swift` (where a
task is, from its touches), `Core/Sources/AtlasCore/TaskCopies.swift`
(folding copies into their task), `Atlas/Views/MapAgentTokens.swift`
(token placement, moved out of the canvas) and
`Atlas/Views/MapGroupLabels.swift`. `iso-code`, the ownership checks, the
merge and cleanup journals and the code graph are untouched.

---

# Half one: the map shows what you tick

## XP1: the scope is a set

**Goal.** `CanvasScope` can hold any set of projects; every reader of the
scope behaves for a set; it is saved and restored; a build from before XP1
still opens the saved file. No new control yet.

**Steps.**
1. `Core/Sources/AtlasCore/WorkspaceState.swift`: add
   `case projects(Set<String>)` ("two or more chosen projects; made only
   by `showing`"). Add to `CanvasScope`:
   - `static func showing(_ ids: Set<String>, of all: [String]) -> CanvasScope`:
     the ids that are in `all`; none → `.allProjects`; one →
     `.project`; all of them (two or more) → `.allProjects`; else
     `.projects`.
   - `func shows(_ id: String) -> Bool` (`.allProjects` shows everything).
   - `var only: String?`: the project of `.project`, else nil.
   - `func shown(in order: [String]) -> [String]`.
   - `func adding(_ id: String, of all: [String]) -> CanvasScope` and
     `removing(_:of:)` through `showing`; removing the last shown project
     returns `self` (the map never shows nothing).
   `reconcile`: a `.projects` scope keeps the ids that still exist and is
   made again by `showing`. `viewportByScope` keeps at most one
   `.projects` key: the current scope's (drop the others in `reconcile`
   and when the scope changes). `detailContent` uses `only`.
2. `WorkspaceLayoutPreferences.swift`: `Document` gains
   `shownProjectIDs: [String]?` (sorted, 2 to 1,000 valid ids) and
   `shownViewport: WorkspaceViewport?`. A `.projects` focus saves
   `focusedProjectID: nil`, its ids, and its camera in `shownViewport`,
   **never** in `viewports` (a second nil `projectID` there makes builds
   before XP1 reject the whole file). `schemaVersion` stays 1. Loading:
   `focusedProjectID` wins when both are present; invalid ids are
   `invalidPreferences`, as for the other fields.
3. Replace each `if case .project(let id) = scope` by the helper that
   says what it means:
   - the one scoped project (`only`): `ExplorerSections.roots`
     (`Explorer.swift:29–59`: one shown project opens its section; a set
     lists the shown projects as All projects lists all),
     `GoToFileScopes` (`FileLookup.swift:137–157`),
     `TaskCreationContext.resolve` (`TaskScope.swift:55–67`), the quick
     composer and `browsableProjectID` (`ContentView.swift:337–358`),
     Back, the handoff and the menu's "can go back"
     (`WorkspaceCanvasView.swift:1562`, `:1613`, `:1663`;
     `NavigatorRails.swift:42–48`), `architectureChanged`'s `visible`
     (`AtlasStore.swift:602`), `InspectionCoordinator.focusedProjectID`
     (`:568`), the launch's `selectedProjectID` (`AtlasStore+Connections.
     swift:84`);
   - membership (`shows`): `architectureMap.isShown`
     (`AtlasStore.swift:263`), the canvas's `order`
     (`WorkspaceCanvasView.swift:106`), the sidebar's highlighted rows
     (`NavigatorRails.swift:188`, `:229`: a row is raised when the scope
     isn't All projects and shows it);
   - `locateAgent` (`AtlasStore.swift:111–119`): when the scope doesn't
     show the task's project, focus `scope.adding(it)` instead of
     replacing the scope;
   - `forgetDefaultedViewports` (`AtlasStore.swift:596`): also forgets a
     `.projects` scope that shows a defaulted project;
   - `WorkspaceModel.focus` (`:145`): unchanged, plus the one-key rule of
     step 1.
4. `ContentView.swift:165–170`: the title reads "All projects", the
   project's name, or "N projects" (`UserText`; XP2 refines it).
5. Tests: `WorkspaceStateTests` (every normalization of `showing`,
   `adding`, `removing`; `reconcile` when a shown project is removed, when
   one of two remains, when all are; one `.projects` viewport kept);
   the layout file's tests (`GraphLayoutTests`, `LaunchTests`): a set and
   its camera round-trip; a file saved with a set decodes with a copy of
   **today's** `Document` struct (paste it into the test) as All
   projects with every other viewport intact; `WorkspacePresentationTests`
   and `WorkbenchTests` for the Explorer's sections.

**Checks.** `swift test --package-path Core`; the private Debug build;
`scripts/verify.sh fast`; `bash scripts/test_workbench.sh`,
`test_graph_shell.sh`, `test_store_idle.sh`. **Bar.** The tests above;
nothing visible changes (no control makes a set yet). **Size.** M.
**Docs:** ARCHITECTURE (the scope, the saved layout's two fields).
**Probe (for the reviewer):** is any `if case .project` on a `CanvasScope`
left whose meaning a set changes; can two nil viewports reach the file;
does a removed project leave a one-element `.projects`.

## XP2: ticks and shortcuts

**Goal.** The user ticks which projects the map shows, shows one
computer's projects or a single project in one click, and finds the same
ticks when Noon reopens.

**Steps.**
1. `Atlas/Models/AtlasStore+Routing.swift`: `func projectIDs(onComputer
   host: HostID?) -> [String]` (sidebar order), replacing the inline
   filters at `NavigatorRails.swift:190`, `:194` and
   `AtlasStore+Diagnostics.swift:37`, `:41`. Pure part in Core
   (`MapScopePresentation`, in `WorkspacePresentation.swift`):
   `title(scope:projects:computers:)` returning "All projects", the
   project's name, the computer's name when the set is exactly that
   computer's two or more projects ("This Mac" or the host's alias), else
   "N projects".
2. `NavigatorRails.swift`, `projectRow`: a trailing button on each row
   (`eye` when shown, `eye.slash` muted when not; 24-pt target; label
   "Show NAME on the map" / "Hide NAME from the map"), calling
   `store.workspace.focus(scope.adding/removing(id, of: order))`;
   disabled for the last shown project. Clicking the name stays "show
   just this one and select it". The project's context menu gains "Show
   Only This Project" beside "Show on Map" (which now adds the project
   when it isn't shown).
3. Computers: a "This Mac" header above this Mac's projects whenever a
   host is saved (`store.hostRecords` not empty), and
   `HostSectionHeader.swift`'s name becomes a button. Clicking a
   computer's name shows that computer's projects only; its "…" menu
   gains "Add These Projects to the Map". The header reads selected when
   the scope is exactly its projects. Put the local header in
   `HostSectionHeader.swift` (`ComputerSectionHeader`), sharing the
   title's style.
4. `ContentView.swift:177–189`: the "Project scope" `Picker` becomes a
   `Menu` (same label, title from step 1): "All Projects"; with a host
   saved, "All on This Mac" and "All on HOST" for each; then every
   project as a tick (`Toggle`) that adds or removes it, grouped under
   its computer's name when a host is saved. Accessibility value: the
   title.
5. Sentences in `UserText.swift` (`mapScope…`); the help's "Projects"
   section and the checklist get the rows below.

**Checks.** Core tests for `MapScopePresentation.title` (each case, a
computer with one project reads as the project, a removed host);
private Debug build; `verify.sh fast`; `bash scripts/test_store_hosts.sh`
(a host's projects and this Mac's listed apart). **Bar.** The tests;
the user's acceptance pending. **Size.** M. **Docs:** NOON_HELP ("What
the map shows"); UI_ACCEPTANCE_CHECKLIST, under The systems map: tick two
projects of one computer and one of another; "All on HOST"; "All on This
Mac"; a project's name shows it alone; quit and reopen keeps the ticks;
removing a shown project leaves the rest. **Probe:** can the map be made
to show nothing; does a click on a row's eye also select or focus it;
does a host with no projects offer a scope.

## XP3: packed to fit, grouped by computer

**Goal.** Several shown projects fill the window's shape instead of one
column, each computer's projects together under its name.

**Steps.**
1. `Core/Sources/AtlasCore/ArchitectureMap.swift`, `ArchitectureMapPacking`:
   ```swift
   public struct Group { public let id: String            // "" is this Mac, else the host id
                         public let blocks: [(projectID: String, size: GraphSize)] }
   public struct Packed { public let frames: [String: GraphRect]
                          public let labels: [(id: String, frame: GraphRect)] }  // empty for one group
   public static func pack(_ groups: [Group], aspect: Double) -> Packed
   ```
   Shelves, deterministic: a block's cell is its width by `header` plus
   its height; `gap = GraphMetrics.projectGap`; the row width `W` is the
   larger of the widest cell and `sqrt(aspect × Σ (w + gap)(h + gap))`,
   `aspect` clamped to 0.5…3. Each group in order: with two or more
   groups, a label band of 28 above it; its blocks left to right in
   order, a new shelf when `x + w > W` and the shelf isn't empty; the
   next shelf starts below the tallest cell plus `gap`. Groups stack with
   `2 × gap` between. One group with one block is that block at the
   origin, exactly as today. Remove the one-column `pack`.
2. `ArchitectureMapController.blocks(order:collapsed:)` (`:1191`) becomes
   `blocks(groups:collapsed:aspect:)` returning the blocks and the
   labels (`ArchitectureMapGroupLabel { id, frame }`). The file is at its
   limit: this replaces lines, it doesn't add them.
3. `WorkspaceCanvasView.swift` (at its limit; the new drawing goes in
   `Atlas/Views/MapGroupLabels.swift`): the groups are this Mac's shown
   projects, then each host's in the sidebar's order
   (`store.projectIDs(onComputer:)`). `aspect` is canvas width over
   height, kept in `@State` and updated only when the scope changes, on
   Fit, and when the canvas's size comes to rest (where SP3 refits),
   rounded to two decimals, so a divider drag doesn't re-pack. The label
   draws the computer's name (12 pt semibold, muted) in its band when the
   scale is at least 0.25. `worldBounds` includes the bands.
4. Tests (`ArchitectureMapPackingTests`, new): no two frames overlap and
   none overlaps a label; reading order is the given order; groups never
   interleave; a single block sits at the origin; `W` is never under the
   widest block; the same input gives the same output; a tall aspect
   gives one column; 200 blocks pack in under 1 ms.

**Checks.** Core tests; `bash scripts/test_architecture_map.sh`,
`test_file_cards.sh`, `measure_tile_render.sh`; private Debug build;
`verify.sh fast`. **Bar.** The tests; the render probe's p95 unchanged;
visual acceptance pending. **Size.** M. **Docs:** MAP_GUIDE (how several
projects are arranged); checklist rows: four projects of two computers at
fit (two labelled groups, no overlap), collapse one, open a system in one
(the others move, tokens ride along), a narrow and a wide window after
Fit. **Probe:** does opening a system re-pack on every camera tick; does a
collapsed project keep its place in the order; are labels hit-tested as
map.

---

# Half two: the token goes where the agent goes

## XP0: the measuring stick

**Goal.** What the installed Claude Code and Codex actually report for
files outside the starting folder and in an added folder, unpaid, recorded
before XP4 and XP8 rely on it.

**Steps.**
1. `scripts/measure_agent_channels.py` (AC0's stand-in and wrapper):
   add `--scenario folders`. Two disposable repositories, `home` and
   `other`, and a third folder `loose` (no Git). The wrapper script adds
   to the agent's command line `--add-dir <other>` and a recording hook
   beside Noon's (Claude: `--settings` with `PostToolUse` and
   `PreToolUse` commands that append stdin to
   `build/XP0/<run>/hooks/NNN.json`; Codex: `-c hooks.PostToolUse=…` and
   `PreToolUse`, as AC0 added `PostModelRequest`). The stand-in asks, in
   order, for: `Read` of `<other>/b.txt`; `Edit` of it; `Grep` with
   `path: <other>`; `Bash` `cd <other> && cat b.txt`; `Bash`
   `echo x > <other>/c.txt`; `Read` of `<loose>/l.txt` (not added);
   `Edit` of it; then "done". For Codex the edits are `apply_patch`
   calls: one with a path relative to the starting folder
   (`../other/b.txt`), one absolute.
2. Record every hook payload, every request body the stand-in receives,
   and the terminal's screens. Write `build/XP0/<run>/summary.json`
   answering, per agent: do hooks fire for files in the added folder and
   outside it; is `tool_input.file_path` absolute; is `Grep`/`Glob`'s
   `path` absolute; what `cwd` holds after the `cd`; what `apply_patch`
   payloads contain for each path form and whether any per-call folder is
   given; whether any request body contains the added folder's path (the
   model is told); which permission or trust questions appeared and for
   which call; whether `claude --resume <id> --add-dir <other>` and
   `codex resume --last --add-dir <other>` are accepted (run each once
   with `--help`-level parsing or a second stand-in turn).
3. Put the answers in a table under "As measured" in this file and
   correct XP4's and XP8's steps where they differ. Exit 0 after
   recording: a measurement, not a gate.

**Checks.** `python3 scripts/measure_agent_channels.py --scenario
folders --agent claude` and `--agent codex`, exit 0, `summary.json`
written. **Size.** S. **Docs:** this file's table; DEVELOPMENT.md (one
line). **Probe:** is any answer inferred rather than read from a recorded
payload; did the scenario touch anything outside its disposable folders.

## XP4: where a file is **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Goal.** A read, search or edit of a file in any imported project on the
same computer is recorded with that project and which checkout holds it,
for Claude Code and Codex; the task's last touch carries it; the snapshot
sends it.

**Steps.**
1. `Runtime/src/place.rs` (new):
   ```rust
   pub enum Checkout { Folder, Other }             // "folder" | "other"
   pub struct PlaceRef { pub project: String, pub checkout: Checkout }
   pub struct Place { pub at: PlaceRef, pub file_id: String }
   /// The checkout holding `path`: its top folder (the nearest ancestor
   /// with `.git`) and its common Git folder.
   pub fn checkout_of(path: &Path) -> Option<(PathBuf, PathBuf)>
   /// The imported projects (id, root, common folder), read once, read-only.
   pub struct Projects(..);
   impl Projects { pub fn read(data: &Path) -> Option<Projects> }
   pub fn locate(projects: &Projects, workspace: &Path, cwd: Option<&Path>,
                 path: &str) -> Option<Place>
   ```
   `checkout_of` is `outside::common_dir` moved here and also returning
   the top folder (`outside` calls it). `Projects::read` opens
   `<data>/atlas.sqlite3` with `Database::open_read_only` (1 s busy
   timeout) and reads `id, path, common_dir` of the visible projects;
   any failure is `None`. `locate` keeps `elsewhere_in_repository`'s
   guards (empty, NUL, over 4,096 bytes, a relative path joined to
   `cwd`, canonicalized, not inside `workspace`), finds the checkout,
   matches its common folder to a project (none: `None`), takes
   `provider::file_identity(top, path)` (a regular file, no link in its
   path, nothing under `.git`), and says `Folder` when the top is the
   project's registered root, else `Other`. The nearest `.git` wins, so
   a file in an imported repository nested inside another project is the
   inner project's.
2. `provider.rs`, `forward_hook` (`:960–989`): when a file tool's path
   has no `file_id`, call `locate` (reading `Projects` then, from
   `ATLAS_DATA_DIR`; never for a path inside the workspace). A place
   sends the `Outside` packet with `file_id` and `place`; otherwise
   N10's file-less packet when `elsewhere_in_repository`, as now.
   `HookEvent` and `ClaudeActivity` gain `place: Option<PlaceRef>`
   (`serde(default, skip_serializing_if)`). `valid_packet` (`:742`): an
   `Outside` packet has a file exactly when it has a place; a place
   appears on no other event; its project passes `safe_id(.., 128)`.
   `activity_for` (`:793`) keeps the file and place for `outside`.
3. Shell commands, both agents. `shell_reads.rs`: `files` takes the
   roots it may look into as a closure instead of the one workspace;
   the closure answers for the workspace at once and, for any other
   path, loads `Projects` once and accepts paths under a project's root
   or under `<data>/workspaces`. Paths in the workspace are `ShellRead`
   and `ShellSearch` as today; others that `locate` become `Outside`
   packets (`read`, `search`). `shell_writes::targets` (AF1): each
   target that `locate`s becomes an `Outside` `edit`. The limits
   (`COMMAND_LIMIT`, `FILE_LIMIT`, plain literal forms only) are
   unchanged. `codex.rs` (`:1010–1047`): the same, with the payload's
   `cwd` as the command's folder (As measured: it is the command's
   `workdir` on 0.167–0.169, never moved by a `cd` inside the command,
   which `shell_reads` already follows; 0.160–0.165 weren't measured, so
   there a relative path is taken only as the research says, the session's
   folder). `apply_patch` paths (`agents/hooks.rs:555–572` parses them)
   come exactly as the model wrote them, relative ones relative to the
   payload's `cwd` (the task's workspace; no per-call folder): join them
   to that `cwd` before `locate`, and those outside the workspace that
   `locate` become `Outside` `edit`. Claude Code: a `Grep`/`Glob` `path`
   also comes as written (relative stays relative) and its `cwd` moves
   with a `cd` into another working folder and stays there, so every
   relative path joins the payload's `cwd`, never the workspace; 2.1.325
   offers `Grep` and `Glob` only when allowed, so most searches arrive as
   shell commands. A `PermissionRequest` payload (both agents) has no
   `tool_use_id`.
4. `activity.rs`: `Observation` gains `place: Option<PlaceRef>`.
   `validate`: `("claude_hooks" | "codex_hooks", "outside")` is valid
   when its value is and it has a file exactly when it has a place;
   `outside` joins the kinds that may own a file; a place on any other
   kind is invalid. `validate_owner` is unchanged: the record's
   `project_id` stays its task's. In the server's `Event::Activity` arm
   (`server.rs:2940`), a place whose project isn't registered is
   dropped with its file (the record stays N10's count); put the check
   in `place.rs` so `server.rs` doesn't grow. Add a test that an
   `outside` edit of `src/a.rs` never reaches the task's own overlay
   (`live.observe`).
5. `outside.rs`: counts as now; `Outside` gains optional `project` and
   `checkout` of the newest record that has a place. `presence.rs`:
   `State::apply` takes an `outside` record with a file as a touch of
   kind `event.value`, with its `place` on `Touch` (optional); the echo
   rule is untouched.
6. `agents/facts.rs`: wherever a last touch's path is compared or
   printed (`others`, `file`'s `touched_by`, `recent_edits`), skip a
   touch that has a place; the golden texts don't change. XP10 makes
   these facts cross projects.
7. `capabilities.rs`: `activity_places_v1` (regenerate
   `RuntimeCapabilities.swift`). PROTOCOL.md: `place` on activity
   records and `last_touches`, the two fields on `outside`.
8. Tests. `place.rs` units on a fixture of repositories A (registered,
   with a task worktree and a second worktree), B (registered, with one
   worktree), C (not registered) and a loose file: from A's task, B's
   root file is `(B, folder)`, B's worktree file `(B, other)`, A's root
   file `(A, folder)`, A's second worktree `(A, other)`; C, the loose
   file, a folder, a missing file, a path through a link and a path
   under `.git` are `None`; a relative path uses `cwd`; a registered
   repository nested in B wins over B. `provider/tests.rs`: the packets
   for each tool. `scripts/test_activity_places.py` (new, the shape of
   `test_workspace_watch.py`): a real runtime, two registered fixture
   projects, a task in A driven by the fake agents' hook payloads:
   `activity.read` returns `outside` records with the file and place for
   Claude's file tools, both agents' shell reads and writes and Codex's
   patches; `last_touches` carries the place; an unregistered folder
   leaves nothing; removing project B leaves later touches there
   file-less; 200 hook calls for an outside path stay under 30 ms at
   p95 and a call inside the workspace is no slower than on `main`.

**Checks.** `cargo fmt`, `clippy`, `cargo test`; `scripts/test_activity_
places.py`, `test_last_touch.py`, `test_codex_activity.py`,
`test_agent_facts.py`, `test_runtime.py`; `verify.sh fast` and `runtime`.
**Bar.** The tests and timings. **Size.** L. **Docs:** PROTOCOL;
PROVIDER_RELEASE_CONTRACT (the rule and its gaps: plain literal shell
forms only; imported projects only; a program's write outside the task's
workspaces is seen only when a hook names it; terminal providers are
never seen outside their workspace); the worktable's Known limits (the
journal line). **Probe:** can a record ever carry a path outside an
imported project; is the database opened for a path inside the
workspace; can a hook exit non-zero or print for Noon's reasons; does an
`outside` record with a file change any existing consumer of `read` and
`edit` records.

## XP5: the token crosses projects **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Goal.** On the map a task's token stands on the file it last touched in
whichever shown project holds it; a move between projects is drawn as a
move; a project it moves into is added to the map; the card and the row
say where it is and flag a project's own folder.

**Steps.**
1. Core, decoding. `Activity.swift`: `ActivityObservation.place`
   (`{project, checkout}`); `validate` accepts `outside` from both
   agents with a file exactly when it has a place, and a file on
   `outside`; an unknown `checkout` word (lowercase, at most 16
   characters) is kept and shown as another checkout. The activity
   targets (`:355–375`) skip records with a place. `Protocol.swift`:
   `SessionLastTouch.place` and `SessionOutside.project`, `.checkout`,
   all optional. `ArchitectureOverlay.swift`: `ArchitectureTouch.place:
   TouchPlace?` (`projectID`, `checkout: .folder | .other`);
   `observedFiles` turns an `outside` record with a file into a touch
   with its place and never adds it to `read` or `edited` (those light
   the task's own project).
2. Core, new `TaskWhereabouts.swift` (pure):
   ```swift
   public enum TaskCheckout: Sendable { case own, folder, other }
   public struct TaskWhereabouts: Equatable, Sendable {
       public let projectID: String; public let checkout: TaskCheckout
       public let touch: ArchitectureTouch }
   public enum TaskWhereaboutsResolver {
       /// A task's touches by the project they are in: its own project
       /// for a touch with no place.
       public static func byProject(ownProject: String, touches: [ArchitectureTouch])
           -> [String: [ArchitectureTouch]]
       /// Where the task is: its newest touch (`isNewer`), nil before any.
       public static func resolve(ownProject: String, touches: [ArchitectureTouch])
           -> TaskWhereabouts? }
   public enum MapScopeFollow {
       /// Projects to add: for each task in `live` whose project changed
       /// from one the map shows to one it doesn't.
       public static func additions(previous: [String: String], current: [String: String],
                                    live: Set<String>, shows: (String) -> Bool) -> Set<String> }
   ```
   XP9 feeds the same resolver a copy's touches, so write it over lists.
3. `WorkspaceCanvasView.swift` is at its limit: first move
   `agentTokens`, `overlaySessions`, `AgentToken(s)`, `AgentSpot`,
   `sceneKey` and `trace` to `Atlas/Views/MapAgentTokens.swift` in a
   commit that changes nothing else. Then:
   - `overlaySessions(projectID)` returns the project's own tasks and
     every shown task with touches placed in it, the latter with only
     those touches (their read and edited paths from the touches, so its
     tiles light the same way);
   - `agentTokens` places each task once, in the block of its
     whereabouts' project (through that block's `fileHost`, `tileHost`,
     `host`); a file the block doesn't draw parks beside that block; a
     project the map doesn't show parks beside the task's last block;
   - a token keeps its identity across a project change: a spot whose
     project changed while live draws the trail from the old spot to the
     new and springs the token along it; a relayout of the same project
     still replaces without a trail, as UI9 left it.
4. Adding a project. `Atlas/Models/AtlasStore+AgentPresentation.swift`:
   after each snapshot and activity publication, compute each active
   task's project from `agentLastTouches` and call
   `MapScopeFollow.additions`; for each result
   `workspace.widen(to: scope.adding(id))`, a new `WorkspaceModel`
   method that changes the scope, carries the current camera to the new
   scope's key and doesn't bump `focusRevision` (the map doesn't jump;
   Follow moves the camera when it is on). `live` is tasks that are
   active and whose touch `ArchitectureTouch.isLive`, so history
   replayed at launch adds nothing, and a project the user hides again
   stays hidden until an agent next moves into it.
5. Saying it. `locateAgent` goes to the token's project. The row's meta
   (`TaskRowModel.swift:93`) and the card's line
   (`AgentPresenceViews.swift:209–217`, `:265`) come from the
   whereabouts, in `UserText`: "in backend" (a place in another
   project); amber "in backend's own folder, not a copy" (`folder`);
   "in another task's copy of backend" (`other`); for the task's own
   project, "in this project's own folder, not its copy" and "in
   another task's copy"; N10's "Working outside its workspace (…)" stays
   for file-less counts. `agentActivity` reads "Edited api.ts in backend
   › routes". The timeline's `outside` line
   (`SessionActivityPresentation.swift:111`) names the file and project.
6. Tests: `ActivityTests` (the new shapes; N10's shape still valid; a
   place on another kind refused; an unknown checkout word kept),
   `ArchitectureOverlayTests`, new `TaskWhereaboutsTests` (newest wins
   across projects; a change-set touch of the same moment; no touches),
   `MapScopeFollow` (history adds nothing; hidden again stays hidden;
   two agents; a task never on the map adds nothing),
   `AgentPresenceTests`; `bash scripts/test_task_rows.sh`,
   `test_store_idle.sh` (an idle tick still publishes nothing and a
   camera tick still decodes no activity: SP0's counters before and
   after), `test_architecture_map.sh`.

**Checks.** Core tests, the harnesses above, private Debug build,
`verify.sh fast` and `app`. **Bar.** The tests; SP0's counters
unchanged at idle; visual acceptance pending. **Size.** L. **Docs:**
ARCHITECTURE (tokens and places), MAP_GUIDE, NOON_HELP ("An agent in
another project"); checklist rows: a Claude Code task in project A reads
then edits a file of imported project B by its absolute path: the token
crosses to B's tile with a trail, the row reads "in B's own folder, not a
copy" in amber; with only A shown, B is added and the camera stays; hide
B and the token parks beside A naming B; the same with Codex's
`apply_patch` and with `cat`; a file in a folder Noon doesn't hold moves
nothing. **Probe:** does a camera tick recompute placements; can the
scope widen from a replayed touch; does a token ever stand on a
same-named file of the wrong project; does hiding a project fight the
follow.

---

# Half three: a task that works in several projects

## XP6: copies, their records and the start **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Goal.** `session.start` with `also` gives the task one record, one
workspace, one branch and one baseline per extra project, all prepared
before the agent starts and sharing the task's state. A task without
`also` is unchanged.

**Steps.**
1. `database.rs`: `Session.copy_of: Option<String>` (`serde(default,
   skip_serializing_if)`): the task this record is a copy for. No schema
   version change (an optional field, as `agent_tools` was). `sessions`
   helpers in the new `Runtime/src/copies.rs`: `of(db, task) ->
   Vec<Session>`, `is_copy(&Session)`.
2. `server.rs`, `start` (`:1433`): `Start.also: Vec<Also>` (`{id,
   project_id}`, default empty; the app mints the ids as it does the
   task's). Refuse more than 8, a repeated or the task's own project, a
   project that isn't visible, an id that exists for another launch.
   The idempotent path (`exists`) compares `also` too. Validate every
   project's identity (`repository_identity::load`, `validate`) before
   anything is saved. `MAX_RUNNING` counts tasks, never copies. The
   body goes in `copies.rs`; `server.rs` gains a call.
3. A copy's record: `id`, `project_id` of its project, `copy_of`,
   `workspace` `<data>/workspaces/<id>`, `branch` `atlas/<id>`, the
   task's `provider`, `program`, `integration` and `created_at`, `title`
   the task's first line (at most 200 characters), no `args`, draft,
   scope, context or `effective_prompt`, `state` `preparing`. The task
   and all its copies are saved in **one** transaction before any side
   effect (the durable intent).
4. Preparing. The task's own workspace first, as today. Then each copy
   in `also` order, one at a time, through the same worker (`prepare`:
   `OwnerIntent::capture` with the copy's id and project, the project's
   lock, 45 s once locked, the 10-minute queue, `WorkspaceWaiting`), and
   on success the same proofs as `launch` up to `save_prepared_session`
   (`worktree.agrees`, `validate_locked`, `created_owner`, the base
   commit and `worktree_identity:<copy id>`), without `supervise`. Track
   a copy's preparation so it is never counted as a task and never takes
   input, resize, stop or output. The task's `launch` runs when the last
   copy is prepared. The snapshot's `queued` names the task while a copy
   waits for a lock.
5. One mirror. `copies::mirror(db, task)` sets each copy's `state`,
   `archived` and `attention: false` from the task, through
   `save_session`'s transition rule, in the transaction that saves the
   task wherever the task's state is saved (`Started`, `Exited`,
   `Error`, stop, `fail`, the shutdown interrupt, archive). A copy never
   gets a `process_state` journal record. At `Started`, each copy is
   `running` and `live.start(copy id, its project, its workspace)` is
   called, so its project's code graph, map overlay and forecasts hold
   it like any task there.
6. Failure. A copy that fails or times out fails the task (`fail`):
   "Couldn't prepare backend: REASON" with the project's name; every
   copy is `failed`; every workspace already created is kept and listed;
   no agent starts.
7. Requests naming a copy: `session.stop`, `interrupt`, `input`,
   `resize`, `output` and `resume` answer "This workspace belongs to
   another task" (one constant). Review, preflight, merge, files,
   cleanup, reconcile, adopt and incomplete marking take a copy's id as
   any session's.
8. `capabilities.rs`: `task_copies_v1`. PROTOCOL.md: `also`, `copy_of`,
   the mirror, the refusals.
9. Tests, `scripts/test_task_copies.py` (new; fixtures as
   `test_workspace_ownership.py` and `test_operation_lock.py`), written
   first:
   - a task in A with `also` B and C: three records, three worktrees at
     `<data>/workspaces/<id>`, branches `atlas/<id>`, each baseline its
     project's HEAD, `workspace.inspect` reports each owned; the agent's
     process starts once, in A's workspace, after C is prepared;
   - B's repository replaced before the start: refused with nothing
     created; C's creation failing midway (its lock held past the
     deadline; its 20-workspace limit reached, which names C): the task
     failed, A's and B's workspaces kept and inspectable, no process;
   - two tasks started together, `also` in opposite orders: both run;
     eight tasks with two copies each on `measure_load`'s fixture: all
     run within the queue's rule, and a 21st task is refused while
     copies aren't counted;
   - `SIGKILL` of the runtime after the intent is saved, during a copy's
     preparation, and after the launch: on restart every record is
     `interrupted`, every workspace is kept, `workspace.reconcile` and
     the incomplete annotation work per record;
   - stop: all `stopped`; the copy is in B's `project.coordination.read`
     and forecast while running; `project.remove` of B is refused while
     it runs;
   - a copy merged into B's branch by `session.integration.merge` with
     its id (journal and restart recovery as `test_integration.py`);
     cleanup preview and commit (version 2) of that merged copy removes
     its files, registration and branch and nothing of the task's or
     another copy's;
   - `session.start` without `also` produces the record and command
     line it does on `main` (compare the serialized record).

**Checks.** The Rust checks; `test_task_copies.py`; the whole
`verify.sh runtime` tier (the change is cross-cutting) and `fast`.
**Bar.** The tests; every existing suite unchanged. **Size.** L.
**Docs:** PROTOCOL; ARCHITECTURE (a task's copies); ISO.md (one
paragraph: a copy is a session record, so ownership is unchanged).
**Probe:** is any file created before every project is validated; can two
operation locks be held at once; can a copy receive input or be counted
as a task; is any state saved for the task without its copies; does a
failed preparation delete anything.

## XP7: copies through the rest of a task's life **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Goal.** Resume, delete, archive, erase and removal treat a task and its
copies as one, and nothing is lost when they are interrupted.

**Steps.**
1. Resume (`server.rs:1624–1755`): each remaining copy passes the task's
   own checks (`worktree_identity:<id>`, the owner intent, the workspace
   present, an ended state) and is `live.start`ed again; a copy that was
   cleaned up or deleted since is left out and the task resumes with the
   rest; a copy whose ownership contradicts refuses the resume, naming
   its project.
2. `session.delete` of a task with copies deletes them with it when each
   passes the guards a session's delete has today, in one transaction,
   and otherwise refuses as a whole, naming the first project that
   blocks. A copy can be deleted alone under the same guards.
3. A copy whose task's record is gone, or whose `copy_of` an older
   runtime dropped when it saved, is an ordinary ended session: listed,
   mergeable, cleanable. Say so in PROTOCOL.
4. Audit, with a test each: `atlas.erase` (`server.rs:687–760`) and
   `host_remove.rs:73–86` see copies' workspaces as any; project removal
   is blocked by a running copy (`database.rs:687`); the Git panel names
   a copy's branch (`git_panel.rs:111`); `presence::catch_up` and
   `outside::forget` clear a deleted copy's keys.
5. Tests, added to `test_task_copies.py`: resume with all copies, with
   one cleaned up, with one whose workspace folder was replaced
   (refused, nothing changed); `SIGKILL` during resume and during a
   delete of a task with copies (all or nothing); a copy with unmerged
   commits blocks the task's delete and says which project; erase and
   host removal with copies present; a database whose copy has no
   `copy_of` (edit the record in the test) behaves as a session.

**Checks.** As XP6. **Bar.** The tests. **Size.** M. **Docs:**
PROTOCOL. **Probe:** can a delete remove a task and leave a copy with
`copy_of` set, or the reverse; can a resume start an agent with a copy
that failed its checks.

## XP8: the agent reaches its copies, and Noon sees it there **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Goal.** The agent can read and edit its copies without extra
questions; every touch and write there is recorded under the copy, so the
copy's project shows the changed files and the token.

**Steps.**
1. The supervisor's specification gains `copies: [{session_id,
   project_id, name, workspace, folder, git_common_dir}]` (launch and
   resume build it; `folder` is the project's own folder). Absent for a
   task without copies.
2. `supervisor.rs` (`:402–415`): one `workspace_watch::Watcher` per
   copy. `Event::Workspace` and `Event::Activity` gain `copy:
   Option<String>` (default absent). In the server's event handling
   (`server.rs:2895–2975`; move the arm bodies to `copies.rs` if the
   file would grow) an event with `copy` is applied to that record,
   after checking its `copy_of` is this task and it is running:
   `live.observe` and `activity::append` with the copy's `session_id`
   and `project_id` (so `validate_owner` holds as written), while
   `busy.wrote` counts for the task. The Git sampler and Trace2 stay on
   the task's own workspace; record that under Known limits.
3. Command lines, in the observers (never `session.args`):
   `ClaudeObserver::args` and `resume_args` add `--add-dir W1 W2 …`
   before `--` and before `--resume` (the flag takes several paths and
   must be followed by another option); `CodexObserver::hook_args` adds
   `--add-dir W` once per copy. As measured: Claude Code accepts
   `--add-dir` with `--resume` and needs it there (without it a read in
   the folder asks again); `codex resume` accepts `--add-dir` after
   `resume` (where `hook_args` follows `resume --last`), and a resumed
   Codex thread keeps its first writable roots even without it; pass it
   anyway, no `writable_roots` override is needed. Both agents already
   name the added folders to the model (Claude's "Additional working
   directories", Codex's `workspace_roots` and writable roots). With
   default permissions Claude Code still asks for an `Edit` or a shell
   write in an added folder, as it asks in its own workspace ("asks
   before a shell command creates, changes or removes files there"), and
   reads there without asking; Codex asks nothing there. "Without extra
   questions" means no more than in its own workspace. The environment gains
   `ATLAS_TASK_COPIES` (the specification's list as JSON) for every
   provider and, for Claude Code tasks with copies,
   `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1`. A terminal
   provider gets the environment variable only.
4. Hooks (As measured, both agents' hooks fire for files in an added
   folder, with the payload rules XP4 step 3 gives).
   `forward_hook`, Codex's hook and `shell_reads`: a path under a
   copy's workspace (from `ATLAS_TASK_COPIES`, no database read) is an
   ordinary `read`, `search` or `edit` with its `file_id` relative to
   that workspace and `copy: <its session id>` on the packet;
   `ClaudeObserver::poll` and Codex's observer pass it on. `place::
   locate` never returns a place for a path in one of the task's own
   copies.
5. Tests, added to `test_task_copies.py` with the fake agents: hook
   payloads for a copy's files give `read` and `edit` records under the
   copy's id and `last_touches[copy]`; any program's write in a copy's
   workspace gives `workspace_watch/edit` under the copy; the copy's
   project's code graph overlay and `project.map.live` list the changed
   file; the recorded command line has `--add-dir` with each copy before
   `--`, on start and on resume, for both agents; a task without copies
   has neither the flag nor the variables; a path in a project's own
   folder is still XP4's `outside`.

**Checks.** The Rust checks; `test_task_copies.py`,
`test_workspace_watch.py`, `test_codegraph_overlay.py`,
`test_codex_activity.py`; `verify.sh fast` and `runtime`. **Bar.** The
tests. **Size.** L. **Docs:** PROTOCOL (the specification, the events,
the variable); PROVIDER_RELEASE_CONTRACT. **Probe:** can an event name a
copy of another task; does a watcher's write in a copy count as the
task's own file; is `--add-dir` ever placed where it swallows the prompt.

## XP9: starting and seeing such a task

**Goal.** The user starts a task that also works in other projects and
sees one task: one row, one token, its changes per project, its copies
merged and cleaned like any workspace.

**Steps.**
1. `Protocol.swift`: `SessionRecord.copyOf` (`copy_of`, optional).
   `Core/Sources/AtlasCore/TaskCopies.swift` (new, pure): split a
   snapshot's sessions into tasks and `[taskID: [SessionRecord]]` (a
   copy whose task is absent is a task); a copy's name is "TASK ·
   PROJECT"; the task of any id. `AtlasStore+Snapshots.swift`: tasks go
   where sessions go today (`workspace.update`, `reconcileAgents`,
   notifications); copies are kept beside them; `RuntimeDirectory` and
   `fileLookup.retain` keep copies' ids so requests route. The agents'
   roster writes each copy's id with its task's name and number in
   `agent-identities-v1.json`, so the runtime's facts name it as the
   task.
2. `NewTaskView.swift`: under Project, "Also works in": a menu ticking
   other projects of the same computer (hidden when there is none or the
   runtime lacks `task_copies_v1`; at most 8), reading "None" or the
   names. Help text: "The agent gets its own copy of each, to review and
   merge like its main one." The last choice is remembered per starting
   project (`UserDefaults`, `alsoWorksIn.<project id>`, pruned to
   projects that still exist on that computer). The quick composer shows
   the remembered projects as a chip ("+ backend, ui") that a click
   turns off for that task. `runTask` gains `also`; it mints the copies'
   ids with the task's, keeps them in `launchIDs`, and sends `also` only
   when it isn't empty.
3. One task. The row's meta adds "also in backend, ui". The resolver of
   XP5 takes the copies' touches as their projects' own
   (`TaskCheckout.own`); `overlaySessions` of a project includes the
   copies there (under the copy's id, drawn as the task's token and
   color); a copy's changed files light its project's tiles from the
   copy's review snapshot. Coordination pairs, forecasts and links that
   name a copy show its task.
4. Changes (`SessionInspector.swift`, `LiveChangesView.swift`): a task
   with copies has a project switcher above Changes, each entry with its
   count; the chosen project's changes, diff, preflight and Merge are
   today's views on that record's id; the inspection queue's selected
   priority follows it. The row's count is the sum.
5. The Explorer and Go to File list a running task's copies as roots
   ("TASK · backend"). Workspace Cleanup lists a copy like any
   workspace, under its name. Stop, Resume, Archive and Delete act on
   the task. A resumed task whose copy was cleaned up says so on its
   card.
6. Tests: `TaskCopiesTests`; `TaskWhereaboutsTests` with copies;
   `bash scripts/test_task_rows.sh`, `test_session_inspector.sh`,
   `test_inspection_coordinator.sh` (a copy's id routes and takes the
   selected lane), `test_store_hosts.sh` (a host's task with copies).

**Checks.** Core tests, the harnesses, private Debug build, `verify.sh
fast` and `app`. **Bar.** The tests; visual acceptance pending.
**Size.** L. **Docs:** NOON_HELP ("A task that works in several
projects"); checklist rows: start a task in A also working in B; one row
and one token; the token moves to B's tiles without the amber flag; B's
changed files light; Changes switches between A and B; merge B then A;
clean B's copy; resume after that; delete the task. **Probe:** does a
copy ever appear as a task row or get a notification; can Merge target
the wrong project's record; does the remembered choice offer a project
of another computer.

## XP10: told across projects

**Goal.** An agent with copies knows where they are, hears about the
other tasks in each project it works in, and is told when it edits an
original folder.

**Steps.**
1. `agents/text.rs` (golden-tested) and `agents/hooks.rs`: the brief
   (start, resume, compaction) adds one line per copy, at most 8: "You
   also have your own copy of backend at PATH (its original is at PATH).
   Work in the copy: Noon reviews and merges it." A copy missing at
   resume: "Your copy of backend was removed; this task no longer works
   there."
2. `hooks::relative` (`:433–476`) answers `(record, path)` for the task's
   workspace and each copy's; a note about a file in a copy comes from
   `Facts::open_waiting` for that copy's project and id. `agents/mcp.rs`:
   `noon_file` takes a path in a copy; `noon_status` lists the task's
   own project first, then each copy's, within today's bounds (8 tasks
   named in all).
3. One note per project per task per ten minutes, on an edit only, from
   XP4's place: with a copy of that project, "Noon: this file is in
   backend's original folder. Your copy is at PATH; changes here aren't
   reviewed or merged with this task."; without one, "Noon: this file is
   in backend, which this task has no copy of; the change lands in its
   folder directly." Recorded as `advice` like every note.
4. AC2's bars hold: 30 ms at p95, 600 characters, nothing on any
   failure.

**Checks.** `agents/tests.rs` goldens; `scripts/test_agent_facts.py` and
`test_mcp.py` with a copy; `measure_agent_channels.py` (the standing
cost of a task without copies is unchanged; with two copies the brief
grows by the two lines). **Bar.** The equalities and bars. **Size.** M.
**Docs:** AC_SPRINT.md isn't reopened; PROVIDER_RELEASE_CONTRACT and
NOON_HELP ("What agents are told") gain the lines. **Probe:** is a task
of a project the agent has no copy of ever named; can the original-folder
note repeat inside ten minutes; does any text exceed its limit.

## XP11: the proof and the words

**Goal.** Real agents, once each, on two disposable projects; then the
help, the guide and the checklist say what is true.

**Steps.**
1. `scripts/test_real_agents.py`, `test_task_across_two_projects`
   (opt-in, `--provider claude|codex`, one paid run each): repositories
   `shop-api` and `shop-web`; the task starts in `shop-web`, also works
   in `shop-api`: "Add a /greeting endpoint to shop-api and call it from
   shop-web's index.js. Do nothing else." Record under
   `build/XP11/<run>/`: the screens, the command line, the journal for
   both records, where the edits landed (`git status` of both originals
   stays clean), the changes and merge of each project, and the
   questions the agent asked. A second Claude run whose instructions
   give `shop-api`'s original absolute path: record whether the edits
   went to the copy after the brief and the note.
2. From the records, correct this file's "As measured", the provider
   contract's gaps and the worktable's Known limits; findings become
   tickets.
3. NOON_HELP, RELEASE_USER_GUIDE (the next release's section), MAP_GUIDE
   and the checklist are read through once for the three halves
   together.

**Checks.** The two paid runs' records; link and diff checks for the
documents. **Size.** M. **Probe:** is any text but usage read from a
transcript; did any run touch a folder outside its fixtures.

## Order

XP1 → XP2 → XP3 are independent of the rest and can ship first. XP0 can
run while they are in review. XP4 → XP5 need XP0 and XP1. XP6 → XP7 →
XP8 need XP4; XP9 needs XP5 and XP8; XP10 needs XP8; XP11 is last. One
implementation task at a time, the next may start while one is in review
(AGENTS.md).

## Done when

- The user ticks any projects of any computers and the map shows exactly
  those, packed and grouped, and reopens the same way.
- A real Claude Code or Codex task that reads or edits a file of another
  imported project has its token on that file, in that project, with the
  move drawn, the project added when it wasn't shown, and a project's own
  folder said plainly.
- A task started with "Also works in" edits its own copies; each copy is
  reviewed, merged and cleaned as a workspace; a runtime killed at any
  point loses nothing.
- A task without copies is what it was.
- The checklist's rows for the three halves are recorded as pending or
  passed by the user, never inferred.

## Known limits this sprint leaves

Copy each into the worktable when its ticket lands.

- **A task's copies aren't arranged like the originals.** A relative
  path from the task's folder to another project (`../backend`,
  `./backend`) doesn't lead to its copy; the agent is told the copies'
  paths and has them as working folders. A script that hard-codes a
  relative path to another repository fails in a task.
- **Outside the task's workspaces, only what a hook names is seen:**
  Claude Code's file tools, both agents' plainly written shell reads and
  redirects, Codex's patches. A program's own writes in a project's
  folder, and everything a terminal provider does outside its workspace,
  aren't.
- **Only imported projects.** A file in a folder Noon doesn't hold moves
  nothing; a repository nested in a project counts only when it is
  imported itself.
- **A copy's Git activity** (the status sampler, Trace2) isn't observed;
  its writes are.
- **An app or runtime from before XP4 can't read the activity of a
  runtime that recorded work in other projects** (the `outside` record
  now names a file), as with N10 and N11.
- **Copies are prepared one after another**, so a task with several
  large projects starts later than a single-project one.
- **Tokens never cross computers**: an agent can't touch another
  computer's files.

## Sources

Read November 13, 2026.

- Claude Code: `code.claude.com/docs/en/permissions` (working
  directories; additional directories grant file access, not
  configuration), `cli-reference`, `settings`, `permission-modes`,
  `hooks`, `tools-reference`, `memory` (load from additional
  directories), `env-vars`, `worktrees`, `sessions` (what a resumed
  session restores); issues `anthropics/claude-code` 35577, 48252,
  59628, 73824, 77008. `claude --help` of 2.1.323.
- Codex: `learn.chatgpt.com/docs/developer-commands`,
  `agent-approvals-security`, `hooks`, `config-file/config-reference`,
  `changelog` (0.166.0), `environments/git-worktrees`, `projects`;
  `openai/codex` `codex-rs/utils/cli/src/shared_options.rs`,
  `tui/src/additional_dirs.rs`, `core/src/tools/handlers/apply_patch.rs`.
  `codex --help` of 0.167.0.
- Vibe Kanban: `vibekanban.com/docs/workspaces/creating-workspaces`,
  `multi-repo-sessions`; `BloopAI/vibe-kanban`
  `crates/workspace-manager/src/workspace_manager.rs`,
  `crates/db/src/models/session.rs`; issues 705, 2689, 2993.
- Conductor: `conductor.build/docs/guides/repositories/linking-multiple-
  directories`, `concepts/workspaces-and-branches`, `guides/repositories/
  monorepos`.
- Zed: `zed.dev/docs/git`, `docs/ai/parallel-agents`. Cursor: changelogs
  of April 24 and May 13, 2026; `cursor.com/docs/configuration/
  worktrees`; forum threads 160168, 173341, 173435. Paradev:
  `docs.paradev.com/workspaces`. Devin: `docs.devin.ai/onboard-devin/
  environment/blueprints`. Gemini CLI: `geminicli.com/docs/cli/
  cli-reference`. GitHub Copilot: `docs.github.com/copilot/concepts/
  coding-agent/about-copilot-coding-agent`. OpenHands issue 7752; Claude
  Squad issue 56; `draftcode/mwt`; emdash issue 1397.
- Git: `git-scm.com/docs/git-worktree`, `git-add`, `git-clean`; the
  nested-worktree behaviour was tried on Git 2.54.0 in a scratch folder.
- VS Code: `code.visualstudio.com/docs/editing/workspaces/multi-root-
  workspaces`.
