# Local runtime protocol v1

Launch `atlas-runtime serve --data-dir /absolute/private/directory`. Only one owner may serve a directory. One JSON object per line, UTF-8, maximum request frame 64 KiB including newline (4 MiB on the app connection since `frames_v2`; see "Frames"). Stdout contains responses only; diagnostics go to stderr, one line each (the runtime starting to serve; a task's start, resume, exit or stop, error, failure and lost supervisor, by task ID and provider, never instructions or output; merge and analysis failures). The app appends them, stamped, to `<data>/Logs/runtime.log` (under 4 MiB, one previous copy `runtime.log.1`). This is Atlas's versioned RPC format, not a JSON-RPC 2.0 endpoint.

```json
{"version":1,"id":"request-uuid","method":"hello","params":{}}
{"id":"request-uuid","version":1,"result":{"protocol_version":1}}
```

Failures have `error: {"code":"operation_failed","message":"..."}` instead of a result. Code `busy` means the request was refused before doing anything (for example both repository inspection slots were in use) and may be repeated. Unknown protocol versions and methods are rejected. Malformed JSON receives an error with an empty ID; oversized/truncated frames close the connection and trigger cleanup. The app treats an unexpected disconnect or deadline as a failure and retains local data.

Removed retained projects reject `draft.save` and `session.start` until explicitly re-added. `project.remove` is presentation/registration removal, not filesystem cleanup. Existing archived session records remain in snapshots for ownership/history; the app excludes them from chat, search and attention presentation.

| Method | Parameters | Behavior |
| --- | --- | --- |
| `hello` | `{}` | Protocol/runtime versions, capabilities, maximum sessions. From SP6 also `startup_ms`: how the runtime's start went, `{check: "quick"\|"full", check_ms, database_ms, reconciliation_capture_ms, private_tmp_sweep_ms, restore_ms, total_ms}` (milliseconds to a tenth; the same line is in the log as `started in …`). `check` is SQLite's `quick_check` after a clean shutdown and the full `integrity_check` otherwise (a first start, a crash, `kill -9`): a `serve` that ends normally (a `shutdown`, its client gone, SIGTERM, a host's idle exit) leaves a `clean-shutdown` file in its data folder as it exits (never a database write; not when the named database files were replaced meanwhile), and the next start removes it before opening the database. `database_ms` is the check, migrations and the interrupted tasks' marking together. Absent from older runtimes |
| `snapshot` | `{}` | Visible projects, the drafts that can still launch, and retained session records, including archived sessions. A draft that a task not `failed` or `interrupted` started from is left out, since it can't start another. Instructions over 4 KiB are cut to their first 4 KiB at a character boundary, with `instructions_truncated: true` and no `effective_prompt`; the stored record and `session.start` keep them whole. From AG-R2 also `last_touches`: `{<session id>: {file_id, kind, at, seq}}` (XP4: and `place` when the file is in another imported project, "Work outside the workspace" below), each listed task's newest `read`, `search` or `edit` record naming a file (see "Last touches" below); absent from older runtimes. From AG-R3 also `busy`: the ids of running tasks with no `agent_state` (or `connecting`) that wrote in their workspace (`workspace_watch/edit`) and printed to their terminal, both within the last 5 s, as of the reply; the app shows them busy (absent: older runtimes, whose tasks the map's live touches decide). From SP6 also `login_environment_ready`: the runtime has read the login shell's environment, or given up on it (a failing, hanging or csh profile); a task started before waits for it, as before (absent: older runtimes). From SK2b also `queued`, unordered: the ids of tasks whose workspace creator found the project's lock held (by another task's checkout, a merge or a cleanup) and waits its turn; a creator that gets the lock at once is never listed. The app says so where the terminal will be. From PL1 a task whose supervisor waits for the lock to launch its agent (after its checkout) is listed too, and `starting` (`start_timings_v1`) says what each task started in this runtime still does: `checkout` (waiting for the lock and checking out), `copies` (its copies of other projects) or `agent` (the supervisor, the launch lock, the agent's setup and spawn); absent from older runtimes. From PA5 (`start_after_v1`) also `waiting`, oldest first: each waiting task's record (`id`, `after`, `start`, `created_at`, `state` `waiting` or `starting`, an `error` when its start failed, and a `reason` when its awaited task was removed, archived or ended without a merge). From MG10 also `messages`, the newest pair first, at most 128: `{from, to, count, at}`, how often one task's agent messaged another's and when last (Unix ms; "Messages between agents" below). From MG11 also `machine_load`: `{load, cores}` while the computer the runtime runs on has more work than it can do, else null: the kernel's one-minute load average, read every 30 s while a task runs (never otherwise), at twice the cores or more for a minute, until it is under 1.5 times |
| `project.task_setup.get` | project `id` | PL3, capability `task_setup_v1`. `{setup, suggestions}`: the project's setup for new tasks (`{bring: [pattern], command?}`, or `null`) and suggestions read from the project's own folder (never run): `bring: [{pattern, ticked, reason}]` (ignored `.env`/`.env.*` at the root, not examples; `.worktreeinclude`'s lines, never `.venv`; `node_modules/` unticked) and `commands: [{command, reason}]` (from lock files; a `conductor.json` setup script). Kept in `metadata` as `task_setup:<project id>` |
| `project.task_setup.set` | project `id`, `bring` (at most 64 gitignore-style patterns, each 1–256 bytes, relative: no leading `/` or `~`, no `..`, no line break), optional `command` (at most 4 KiB) | PL3. Saves the setup; an empty one removes it. Each new task's supervisor, before its agent and before the launch lock, copies the ignored entries of the project's own folder the patterns match (Git matches them, `ls-files --others --ignored`, and only what the repository itself ignores is kept) into the workspace, never over an entry it has, never through a link out of the project, links as links, `clonefile` on APFS; then runs `command` with the user's login shell (`$SHELL -c`) in a terminal of its own in the workspace, its output stored as the task's, with `NOON_PROJECT_ROOT`, `NOON_WORKSPACE`, `NOON_TASK_ID`. A task's copies get their own project's setup; a resume none. Each entry is copied whole under a temporary name and moved into place (a failure or a Stop leaves no partial entry), and Stop is seen between every file. What each workspace got is kept, file by file, in the data folder's `task-setup/<session id>.json`: `[[path, "file"\|"link", size, inode, change time ns]]` (PL13 reads it: a write, a mode or time change, or a replacement changes the change time or the inode). A file pattern inside an ignored or partly ignored folder brings that file; a folder is cloned whole only when the repository ignores all of it. The snapshot's `starting` says `setup` meanwhile; a command that fails or passes 10 minutes is in the snapshot's `setup`, `{<task id>: {state: "failed", exit_code?, timed_out?}}`, and waits for `session.setup.retry` or `session.setup.skip` (`{id}`), or `session.stop`, which ends its process group |
| (session records) | | PL6: a task's record carries `agent_title` and `agent_title_source` (`terminal`) once its agent sets a title on its terminal (OSC 0 or 2): cleaned (control characters and leading spinner glyphs removed, one line, at most 80 characters; a bare product name or an id isn't one), updated at most every 2 s; absent before. Codex is started with `-c tui.terminal_title=["thread-title"]` so it sets one |
| `starts.recent` | `{}` | PL1, capability `start_timings_v1`. `{starts}`: the last 20 starts this runtime timed, newest first, each `{session_id, provider, at, together, total_s, phases: [{name, s}]}`: `at` when the request arrived (Unix ms), `together` how many other starts were under way then, and the phases in order (`checks`, `login_environment`, `agent_check`, `waiting`, `checkout`, `baseline`, `copies`, `supervisor_start`, `launch_lock`, `agent_setup`, `spawn`), each the time since the previous one, so they add up to `total_s` (the request to the agent's process). Kept in memory only; a start that fails or is stopped before its agent runs isn't one. The log line `session <id>: started (<provider>) in <s> s: <phase> <s>, …` says the same, with no path or instruction |
| `providers` | `{}` | Known executables and honest capability descriptors; waits for the login shell's environment (up to 6 s at a runtime's start) on the `tools.check` lane. A launchable Codex may include `models`, up to 64 unique visible model IDs in catalog priority order. Discovery and Rescan run the installed CLI's [`debug models --bundled`](https://github.com/openai/codex/blob/rust-v0.180.0/codex-rs/cli/src/main.rs#L2230-L2266) with a 2 s deadline and a 4 MiB stdout bound. Shutdown cancels and reaps the owned probe group. The catalog is read without checking account access. A failed probe leaves the list empty; launch capability is independent of it |
| `tools.check` | `{}` | Capability `tools_check_v1`. `{git, providers, login_environment_pending}`: Apple's Git (`available`, `version` or `reason`) and the providers as `providers` lists them. From SP6 it never waits for the login shell: while the runtime is still reading the login shell's environment (RG1, at most 5 s after it starts) the agents are looked for on the PATH at hand (the runtime's own, Homebrew's, `/usr/local`, MacPorts and the per-user folders) and `login_environment_pending` is `true`; the app asks again once a `snapshot` says `login_environment_ready`, so an agent only the profile's PATH has appears then. It runs on a lane of its own beside the control loop (at most 4 at once, `busy` beyond; never one of the two shared inspection slots). Older runtimes waited and sent no `login_environment_pending` |
| `agent.skills` | `project_id`, `provider` (`Claude Code` or `Codex`) | SK1, capability `agent_skills_v1`. `{skills: [{name, description, source, argument_hint?}], truncated}`: the skills that agent offers a new task of the project, for the task box to suggest (SK0 measured that both agents run one named in their first message: Claude Code `/<name> <arguments>` at its start, Codex a `$<name>` mention). Read from each skill's front matter only (its first 8 KiB: `name`, `description`, `argument-hint`; `user-invocable: false` is left out), on the computer that owns the project; nothing is stored or logged. `source` is `project` (from Git at the project's HEAD, which a new task's worktree holds: Claude Code's `.claude/skills/<name>/SKILL.md` and `.claude/commands/<name>.md`, Codex's `.agents/skills`; links and files over 64 KiB skipped), `personal` (with the agent's login environment: Claude Code's `CLAUDE_CONFIG_DIR` or `~/.claude` `skills` and `commands`; Codex's `CODEX_HOME` or `~/.codex` `skills` and `~/.agents/skills`; links followed), `plugin` (Claude Code's enabled user-scope plugins, named `plugin:skill`) or `system` (`/etc/codex/skills`, Codex's `skills/.system`). The first of a name wins: Claude Code's user over the project, Codex's project first. Names are letters, digits, `-`, `_`, `.` and `:` (others are left out); descriptions one line of at most 300 characters. At most 300 skills, a 256 KiB reply and 2 s (after the login shell's environment, which a runtime waits for up to 6 s in its first seconds); `truncated` when a bound cut the list: a Git read that fails or can't finish in time leaves the project's out (an unborn HEAD has none), and project files past 1 MiB in all are left out. Only regular files are opened (a FIFO or device is skipped). A project's skill wins over its command of the same name. Runs on `tools.check`'s lane (at most 4 at once with it, `busy` beyond). Not listed: built-in commands, Codex's plugin skills, Claude Code's project-scoped plugins, nested `.claude/skills` |
| `project.add` | `path` | Explicit canonical Git registration and historical filesystem binding; returns stable `id`. Re-adding a retained removed project restores its visibility, not removed chats |
| `project.inspect` | `path` | Negotiate `project_setup_v1`. What a folder is (`repository` with its `root`, `unborn`, `folder`, `refused` with `reason`, `git_unavailable`) and, for `folder` and `unborn`, the setup's `plan`; reads only, on its own one-at-a-time lane (not the two shared inspection slots). See "A folder becomes a project (FD1, FD2)" |
| `project.setup` | `path`, optional `exclude` (heavy folder paths from the plan), optional `identity` `{name, email}` | Negotiate `project_setup_v1`. Starts setting up version control in a plain folder or a repository with no commits; replies `{result: "started", operation_id}` or `{result: "refused", reason: "busy"}` (one setup at a time). The client polls `project.setup.operation` |
| `project.setup.operation` | `operation_id` | The setup's record (below), or `null` for an unknown one; kept in memory (and, for setups a restart finished or took back, from the journal) |
| `project.setup.cancel` | `operation_id` | Stops the setup and removes what it created, until the commit starts; `{cancelled}` says whether it was asked to stop |
| `project.remove` | `id` | Refuses preparing/running/stopping tasks. Unregisters unreferenced projects; otherwise hides the project/drafts and archives inactive sessions. Preserves source files, workspaces and referenced history |
| `draft.save` | UUID `id`, `project_id`, `title` (the instructions: nonblank, at most 32 KiB), `provider`, optional `requested_scope`, optional `requested_context` (SM12) | Atomic draft/context insert; repeated ID must match project, literal instructions, provider and scope |
| `draft.remove` | `id` | Remove draft metadata only |
| `session.start` | UUID `id`, `project_id`, `title` (at most 32 KiB, as for `draft.save`), `provider`, absolute `program`, string array `args`, optional `draft_id`, optional `integration: "claude_hooks" \| "codex_hooks" \| "codex_terminal"`, optional `requested_scope`, optional `requested_context` (SM12), optional `also` (XP6, `task_copies_v1`: `[{id, project_id}]`, below), optional `agent_options` (PL5: at most 32 strings of at most 1 KiB, for `integration` tasks only: the agent's own options, placed before Noon's on its command line and kept for `session.resume`; refused: `--plugin-dir`, `--session-id`, `--mcp-config`, `--resume`, `--continue`, `--add-dir`, a bare `--`, and `-c`/`--config` of `hooks`, `mcp_servers.noon` or `projects`), optional `attachments` (AT1, `task_attachments_v1`: `[{file, name, kind, size, sha256}]`, "A task's attachments", below) | Persist intent, asynchronously create a locked ISO workspace, then spawn a PTY; repeated identical ID does not run twice |
| `session.after.create` | `start` (a whole `session.start` request), `after` (the task of the same project to wait for) | Negotiate `start_after_v1` (PA5). Keeps the start as a waiting task (`metadata` `start_after:<id>`); it starts through `session.start` once `after` has a completed merge (at the end of any merge Noon makes, a recovered one included, or (OG1) when a merge made outside Noon is seen in the branch), on the branch as it is then, oldest first. Refused for an id already a task's, and for a `start` whose own fields `session.start` would refuse (unknown fields, the instruction's size, arguments, agent options, attachments that didn't all arrive); the same request again returns the same record. Already merged: it starts at once |
| `session.after.start` | `id` | Starts a waiting task now (its `session.start` reply) |
| `session.after.cancel` | `id` | Removes a waiting task and the files sent for it; nothing starts |
| `session.resume` | `id` (negotiate `session_resume_v1`) | Starts an ended (`stopped`, `exited` or `interrupted`) Claude Code or Codex task's agent again in its retained workspace, continuing its conversation (`claude --resume <id>`; `codex resume --last` in the task's own folder). Requires the recorded workspace identity and Atlas ownership to be unchanged, no merge, reconciliation or cleanup pending, and an installed program; Codex must pass the terminal-support check again. Writes a terminal reset and a "Resumed" line to the history, sets `running` (the only path out of an ended state), clears `exit_code`/`error`, and counts `resumes`. A failed spawn leaves the task `interrupted` with an error. A repeated request while it runs returns the record |
| `session.workspace.inspect` | `id` | Explicit read-only recovery inspection on the two-slot worker pool; never creates, adopts, reconciles, unlocks, removes or restarts a workspace |
| `session.workspace.reconcile` | `id` | Explicit non-destructive recovery of an already-owned stopped workspace; durable original proof/base/intent, exact Locked Git validation, no legacy adoption or cleanup |
| `session.workspace.adopt` | `id` | Explicit stopped Locked ownerless legacy adoption; separate durable intent, preserved original baseline/history, no launch or cleanup |
| `session.workspace.cleanup.preview` | `id`, optional exact local `target_ref` (`refs/heads/…`) | Advisory stopped owned workspace eligibility; negotiate `workspace_cleanup_preview_v1` (`workspace_cleanup_v2` for an omitted target and disposable listing); never authorizes or performs removal |
| `project.graph` | project `id` | Versioned overview with stable areas, revision, coverage, and diagnostics |
| `project.graph.files` | `id`, `revision`, `area_id`, optional `cursor`, `limit` | Revision-bound, byte-safe paginated area membership |
| `project.graph.evidence` | `id`, `revision`, `edge_id`, optional `cursor`, `limit` | Revision-bound dependency evidence; no valid edge exists in inventory-only coverage |
| `project.graph.configuration` | project `id` | **Deprecated (SM13).** Authoritative grouping revision, logical areas and file overrides |
| `project.graph.configure` | `id`, `expected_revision`, `edit` | **Deprecated (SM13).** Transactional grouping mutation; rejects stale configuration |
| `session.changes` | session `id` | Starting commit, current HEAD, changed-file records, observation time |
| `session.diff` | session `id`, opaque `file_id` from changes | Bounded text preview, binary/truncation flags, observation time |
| `files.list` | `root` (`{"session": id}` or `{"project": id}`), `dir` (a file `id`, `""` for the root), optional `limit` (1–2000, default 2000), optional `include_ignored` (default false) | Negotiate `files_v1`. The entries one level under `dir`, folders first; see "Files (FV1)". Read-only, on the inspection slots |
| `files.read` | `root`, `id`, optional `highlight` (default false; negotiate `files_highlight_v1`) | Negotiate `files_v1`. One file's text (up to 2 MiB), an image as base64 (up to 4 MiB), or its kind; never follows a link; see "Files (FV1)". With `highlight`, a text file of a known language also gets syntax spans; see "Highlighting (HL0)" |
| `files.bytes` | `root` (also `"computer"`), `id`, `offset`, `limit` (1–4,194,304), optional `version` (an earlier piece's) | Negotiate `files_bytes_v1`. One piece of a file of up to 64 MiB, whatever it holds; see "A file in pieces (PV2)". Read-only, on the inspection slots |
| `files.locate` | `base` (`{"session": id}`, `{"project": id}` or `{"terminal": id}`), `candidates` (1–16 paths in standard base64, up to 4,096 bytes each) | Negotiate `files_locate_v1`. Which file a reference printed in a terminal names: the first candidate that exists, as a root and an `id`; see "Files named in a terminal (TL1)". Read-only, on the inspection slots |
| `files.highlight` | `language`, `content` (UTF-8 text) | Negotiate `files_highlight_v1` (and `frames_v2` to send more than 64 KiB). Syntax spans for text the app holds (an edited buffer); reads nothing; see "Highlighting (HL0)". On the inspection slots |
| `files.find` | `root`, `query` (1–256 bytes), optional `limit` (1–50, default 20) | Negotiate `files_find_v1`. Go to File: the paths `files.list` would list whose bytes hold the query as a subsequence, best first; see "Entity files and Go to File (WB0)". Read-only, on the inspection slots |
| `files.search` | `root`, `query` (1–1,024 bytes), optional `regex`, `case_sensitive`, `whole_word` (default false), `include`, `exclude` (globs, default empty), `limit` (1–10,000, default 2,000) | Negotiate `files_search_v1`. Find in Files: the lines of the root's listed files that match; see "Find in Files (FF1)". Read-only, on a lane of its own; a newer search stops an older one |
| `terminal.open` | `id` (1–128 letters, digits, `-`), `root`, optional `cols`, `rows` (default 80 × 24) | Negotiate `terminals_v1`. Starts the account's login shell in the root's folder; see "The user's terminals (T1)" |
| `terminal.output` | `id`, optional `after` (default 0), optional `wait_ms` | Negotiate `terminals_v1`. A page of its output, as `session.output`'s, with `ended` and `exit_code`; a waited poll is held until it prints or ends (at most 5 s) |
| `terminal.input` | `id`, `data` (base64) | Negotiate `terminals_v1`. Queued for the shell, in order; `busy` while it doesn't read |
| `terminal.resize` | `id`, `cols`, `rows` | Negotiate `terminals_v1`. The PTY's size |
| `terminal.close` | `id` | Negotiate `terminals_v1`. Hangs it up and forgets it |
| `terminal.list` | none | Negotiate `terminals_v1`. `{terminals, running, limit}` |
| `files.search.cancel` | none | Negotiate `files_search_v1`. Stops every running search: `{stopped}` (how many were told to). Answered at once |
| `project.architecture.files` | project `id`, `entity_id`, optional `publication_id`, optional `cursor`, optional `limit` (1–200, default 200) | Negotiate `architecture_files_v1`. One page of the files an entity of the map stands for, from a fresh listing; see "Entity files and Go to File (WB0)". Read-only, on the inspection slots |
| `session.integration.preflight` | session `id`, optional `target_ref` (local branch name or `refs/heads/…`) | Read-only merge check of the session branch's committed work against a local branch; negotiate `integration_preflight_v1` |
| `session.integration.merge` | session `id`, `target_ref`, `expected_source`, `expected_target` (full OIDs from a clean check), UUID `request_id`, optional `skip_hooks` (default false) | Journals and starts an explicit merge on the merge worker; returns the attempt row at once. A repeated `request_id` returns the first attempt; negotiate `integration_merge_v1` |
| `session.integration.status` | `request_id` | The attempt row, including bounded Git/hook `output` |
| `session.git.stage` | session `id`, `paths` (1–2000 file ids), optional `unstage` (default false) | Negotiate `workspace_commit_v1`. Stages (`git add -A`) or unstages (`git reset -q`) those paths in the task's workspace; replies `{result, changed, skipped}`. See "Committing in a task (GP1)" |
| `session.git.discard` | session `id`, `paths` (1–2000 file ids), `confirmed: true` | Negotiate `workspace_commit_v1`. Restores tracked paths from HEAD and removes untracked files and links (never folders, never through a link); replies `{result, restored, removed, kept}` |
| `session.branch.push` | session `id`, `remote`, `branch` (the name on the remote), `expected_head` (full id), `confirmed` | Negotiate `branch_push_v1`. PL12: a project repository operation (polled with `project.repository.operation`, cancelled with `project.repository.cancel`): `git push --no-follow-tags --recurse-submodules=no <remote> <expected_head>:refs/heads/<branch>`, never forced, pre-push hooks run, refused `moved` if the task's branch isn't at `expected_head`, `no_remote`, `bad_name`, `not_confirmed`; a remote branch with other commits fails `rejected`. Records `push_target` on the task |
| `session.branch.status` | session `id` | Negotiate `branch_push_v1`. PL12, read only: `{session_id, head, remotes, remote, remote_url (no credentials), branch, pushed, ahead, base, contained}`; `contained` is true when the task's commit is an ancestor of `base` (the checkout's upstream, else the remote's default branch) or merging it into `base` changes nothing (squash, rebase), null when unknown |
| `session.git.update` | session `id`, `target_ref` (a local branch), `expected_target`, `expected_head` (full object ids) | Negotiate `workspace_update_v1`. PL11: merges the project's branch into the task's when that merge is clean; replies `{result, commit, merged, summary}` or `refused` with `reason` (`conflicts` with `paths`, `uncommitted`, `moved`, `up_to_date`, `not_on_task_branch`, `merge_driver_configured`, `filtered_content`, `agent_working`, `merging`) |
| `session.git.commit` | session `id`, `message` (non-blank, at most 32 KiB), optional `skip_hooks` (default false) | Negotiate `workspace_commit_v1`. `git commit -m <message> [--no-verify]` of what is staged, as the user's Git with its hooks; replies `{result, commit, summary, files_changed, output}` |
| `project.repository.status` | project `id` | Negotiate `repository_panel_v1`. The project checkout's HEAD, branch, upstream with ahead/behind, remotes (URLs redacted), working-tree counts, the last 60 commits, local branches (with the worktree and task holding each), last fetch time and the running or last operation; read-only, on the inspection slots. See "Your repository (GP3)" |
| `project.repository.operate` | project `id`, `operation` (`fetch`, `pull`, `push` or `switch`), `branch` (switch only), `confirmed` (`true` required for push and switch); with `repository_operations_v2`, optionally `expected_branch`, `expected_head`, `expected_upstream` (pull and push only) | Negotiate `repository_operations_v1`. Starts one operation in the project checkout as the user's Git; replies once its checks are done: `{result: "started", operation_id, command}` or `{result: "refused", reason, detail}`. One per project at a time |
| `project.repository.log` | project `id`; optional `from` (a full commit id; HEAD when absent), `skip` (0), `limit` (100, at most 200), `count` | Negotiate `repository_history_v1`. A page of `from`'s history after the first `skip` commits: `{from, commits, more, total}` (`total` with `count`); read-only, on the inspection slots. See "History (GH1)" |
| `project.repository.commit` | project `id`, `sha` (a full commit id) | Negotiate `repository_history_v1`. One commit: message, author, parents and changed files with counts. See "History (GH1)" |
| `project.repository.commit_diff` | project `id`, `sha`, `file_id` (from `.commit`), optional `highlight` | Negotiate `repository_history_v1`. One changed file's patch, shaped like `session.diff`'s (an empty `session_id`). See "History (GH1)" |
| `project.repository.operation` | project `id` | The project's running or last operation `{operation_id, operation, state, started_at, finished_at, exit_code, command, output, reason, detail, changed}`, or `null`; kept in memory only |
| `project.repository.cancel` | project `id` | Stops the running operation (SIGINT, then SIGTERM, then SIGKILL to its process group); `{cancelled}` says whether one was running |
| `session.input` | `id`, base64 `data` | Queue up to 4096 bytes; no shell interpolation or automatic retry |
| `session.resize` | `id`, `rows`, `cols` | Dimensions 1–500 |
| `session.interrupt` | `id` | Send ETX through the terminal |
| `session.stop` | `id` | Stop owned processes; preserve workspace. PL22: the agent's process group and the terminal's foreground group get SIGTERM, then SIGKILL after 750 ms; then every process the supervisor recorded as the agent's while it ran, still alive with the same start time, and Stop's to end gets SIGTERM, then SIGKILL after 750 ms. Stop's to end: what was in the agent's tree and session at the moment of Stop; anything else recorded (a command in a session of its own, a daemon, below the agent or not) only when its working folder is in the task's workspace or one of its copies and it isn't a server every task and the user's own tools share (ssh, ssh-agent, gpg-agent, watchman, tmux, screen, sccache, mosh-server, zellij, editors), so a Gradle daemon working in `~/.gradle` or a shared ssh ControlMaster is kept; kept ones are named in `left_after_stop` with "kept". The working folder only narrows what is ended. A daemon whose middle process exits the instant it forks isn't recorded. Recorded: on macOS each fork in the agent's tree as it happens (kqueue `NOTE_FORK` on every recorded process that is still in the agent's session or works in the task's places, the forking process's children walked at once, a process forgotten at its exit, so a shell's `&` of a program that calls `setsid` is caught while that shell lives); the tree every 500 ms and at Stop, in any session or group; every 5 s and at Stop, what holds the task's marker `<data>/stop-marks/<task>` open (the agent is started as `/bin/sh -c 'exec 9<"$0" && exec "$@"' <marker> <program> <args…>`, the same process, so what it starts inherits descriptor 9 unless it closes it; removed when the supervisor ends); and on Linux, what carries the task's `ATLAS_SESSION_ID` in its environment. Nothing is signalled by its working folder. The snapshot's `commands` (`{<task id>: n}`) counts a running task's commands in sessions other than the agent's own (Stop Task… names the number); `left_after_stop` (`{<task id>: ["name (pid)"]}`) names what a Stop couldn't end, until the task starts again. An agent that exits by itself leaves its commands as before |
| `session.output` | `id`, integer `after` (default 0) | Up to 256 chunks, ending once 256 KiB of output is reached, with `seq`/base64 `data`, `first_available`, `retention_bytes`, `truncated`, and `more` (later output is already stored; read again at once). Older runtimes send at most 32 chunks and no `more`. Each task retains its newest 1 MiB. Output is stored in batches: what arrives within 40 ms (or up to 64 KiB) becomes one chunk, and it is readable by `session.output` at once (TP1: a running task's output is read from memory, the newest 1 MiB) and stored within 200 ms, in a transaction that doesn't fsync (before the task's exit or failure is recorded, and at shutdown, at once). A runtime killed outright can lose up to its last 200 ms of output, and a power cut on its computer at most about the last five seconds (a synced write follows relaxed ones within 5 s); `seq` numbers are reserved ahead in the database, so one served and then lost is never used again |
| `runtime.health` | optional `reset` (Boolean) | Capability `runtime_health_v1` (TP0). Where the control loop's time goes: `request_queue` and `event_queue` (how long a request or a task's event waited in the loop's queue), `turns` (a message's handling), `tails` (the work every turn ends with), `commits` (each commit of the loop's database connection, from SQLite's commit hook to its WAL hook: the WAL write and, while `synchronous=FULL`, its fsync) and `checkpoints`, each `{count, total_ms, p50_ms, p95_ms, p99_ms, max_ms, recent}` over the newest 4,096 samples (count, total and max since start or the last reset); `slow_turns` (turns of 100 ms or more; one line in the runtime log at most every 10 s); `since_ms`; and `data_folder`, probed once at start off the loop: `{filesystem, fsync_ms[5], lock_ms[5]}` (a network file system says so: `nfs (network)`), `{state: "running"}` until done, or `{error}`. `reset: true` starts the series again after replying. Never flushes output and holds no path, output or record. Debug builds only: `ATLAS_TEST_COMMIT_DELAY_MS` adds that long inside each commit of the loop's connection, as a slow disk's fsync would |
| `activity.read` | optional opaque `cursor`, `limit` (default 128, range 1–128) | Activity v1 page; negotiate `activity_stream_v1` before polling. With `architecture_map_v1`, also `architecture`: `{<project id>: {generation, state}}` for every project refreshed in this runtime and not removed (SM13.1). From LM2 also `codegraph`: `{<project id>: {state, generation, files_done, files_total, files_read?, reason?, deltas?}}` (`files_read`: how many files the last finished build read, the rest unchanged; `deltas`, LM4: how many task worktree deltas the indexer finished in this runtime; `overlays`, LM5a: how many deltas changed a task's overlay, plus the overlays dropped (a task deleted or cleaned up, and from RB1 those of tasks the runtime no longer has, swept after each new base), so a reader of `project.map.live` reads again when it moves) for each project whose code graph base follows its newest full map (`generation`); `symbols: "pending"` (LM10a) while the base's symbol pass hasn't finished; `state` is `queued`, `building`, `paused` (while a map is being made), `complete` or `failed` (`reason`: the indexer's error, or `indexer_stopped` after it crashed more than three times in ten minutes). The app (LM8a) reads a shown whole map's `project.map.files` again when a project's status changes to `complete` (or `failed`), and never while it is `queued`, `building` or `paused`. PL26: `updating: true` with `queued`, `building` or `paused` says a new extractor's index is being built (or waits its turn to be) beside the last complete one, which every read still serves (the app reads its files once and shows "Updating for this version: N of M files"); the next index is `codegraph-next.sqlite3` beside `codegraph.sqlite3` in the project's data folder (so both take space until the update ends, about one more index's size). The tasks' deltas go on into the served index meanwhile, so their overlays and coordination move as usual. When the next index is complete, the overlays are carried over to it (stale until each task's relist), and it is copied into the served database by SQLite's online backup in one write transaction: a read under way keeps its snapshot of the old index and the next read sees the new one whole; no file is renamed. The next file is deleted then. An update interrupted keeps the next file and goes on from its last batch, and a newer map during it reads only the files it hadn't read (stamps from the next index); a full rebuild or the project's removal deletes it; a next file found damaged is deleted alone, the served one kept. From CO1 also `coordination`: `{<project id>: {revision, pairs, warnings}}`, what the project's live tasks share: `pairs` is how many pairs of them changed a same path, `warnings` how many delete/modify warnings that gives (two for each pair where one deleted what the other changed); `revision` is the project's `overlays` count, so a reader of `project.coordination.read` reads again when it moves. From CO3, `forecasts` counts the times the project's merge forecasts changed (absent before the first), so a reader reads again when a forecast finishes too. The app checks the page's 32 KiB budget on its events alone, so the statuses aren't counted. |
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
behavior. Without a usable index (it isn't durable: a power loss while tasks
were writing leaves it stale or torn), the scan ends the WAL where SQLite's own
recovery ends it, at the first older-salt frame or checksum break, and
the check of the whole database judges it once opened; refusing there kept Atlas
from opening intact data. A power loss can also leave the index newer than the log,
claiming frames the log lost: the file is shorter, or, as the log is reused after a
checkpoint, older or empty frames stand where they were. When nothing of the log's
own epoch follows, the log ends there too (its first lost frame may be torn), and
so it does at a torn commit after the last one the index knows. Still refused: damage
before that, a gap with frames of this epoch after it, a broken last claimed frame
with nothing missing after it, and a log that lost frames a checkpoint had already
copied into the main file, whose newer pages the older ones would replace.
The streaming scan has a five-second budget and holds at most one 64KiB page.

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

The Swift bridge treats deadlines for `project.graph`,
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

At most 20 sessions prepare/run at once (`max_sessions` in `hello`; PF1 measured 20 with the app's request pattern); starts beyond it are refused with a plain sentence. Workspace creation and launch wait up to 10 minutes for the project's operation lock (SK2b; 40 s before, which failed tasks started together on a large repository), so tasks started together queue behind each checkout; the creator reports when it holds the lock, and the 45 s preparation deadline counts from there, so a queued task fails at the lock ("Waited more than 10 minutes for the project's lock (other tasks' workspaces, a merge or a cleanup). Nothing was checked out."), never partway through its checkout. The agent's supervisor reads its control pipe while it waits for the launch lock: Stop ends a waiting task at once (`stopped`), and its agent never starts. Workspace creation has a 45-second deadline. Request handling rejects a full control queue rather than allocating indefinitely. Runtime mutation methods are not a public plugin API and should remain reachable only over the app-owned pipes.

Project records in `snapshot` include the additive `requires_folder_confirmation` boolean.
It is true only when no `repository_identity:<id>` metadata record exists; false does not
claim that an existing binding has passed validation. Older runtimes may omit the field.
The UI exposes explicit original-folder confirmation before launch, using `project.add`;
there is no automatic binding or change to identity validation, journals or schema.

## Historical repository identity (L06.B1)

Explicit `project.add` persists a bounded version-1 private `metadata` record containing
canonical registered root/common paths and both directory device/inode identities. A directory is the same while its canonical path and inode are; the device number is informational, since macOS can number a volume differently after a restart (RID1).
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
requires Codex/default arguments, a `codex-cli X.Y.Z` version of 0.160.0 or
later (an optional prerelease suffix is allowed). The read-only probe runs
`codex --no-daemon --help` and requires a successful exit and `[PROMPT]` in
the output. This checks flag acceptance even on versions that hide
`--no-daemon` from help. The supervisor passes `--no-daemon -- <literal title/effective prompt>`
without hook or permission options; `agent_state` remains null and attention
follows ordinary terminal/process behavior. Discovery advertises
`codex_terminal_v1` and `initial_prompt` separately from structured observation.
Older or unreadable versions, and versions that fail the foreground help probe,
cannot request this mode; discovery's `problem` says which. Generic/custom launches stay manual.

`program` and `args` are passed directly to the executable. Shell metacharacters in an argument stay literal. To intentionally execute a shell expression, explicitly choose `/bin/sh` and `args: ["-c", "..."]`. For generic launches, a task title remains metadata. The title is the task's instructions, at most 32 KiB; the supervisor's session specification, which carries them twice (in the record and its effective prompt), may be up to 1 MiB, while every other frame stays at 64 KiB. Because the launch request fits 64 KiB, a new session record stays under about 200 KiB; `session.start` refuses one over 256 KiB, readers accept up to 512 KiB, and the records that copy it (a cleanup journal, as an escaped string, and an incomplete annotation) up to 1,088 KiB. An older runtime refuses such a larger record and retains everything. A merge commit names the task by the first line of its instructions with text, at most 120 characters. With `integration: "claude_hooks"`, the provider must be Claude Code and `args` must be empty; Atlas passes the title as one literal initial prompt argument and adds its session-only observer plugin. It never changes permission mode or supplies automatic approvals. With `integration: "codex_hooks"`, the provider must be Codex, default arguments are required, and the pinned CLI capability probe must pass. Atlas passes the literal title after `--`, adds invocation-only hook definitions and `--no-daemon` to retain direct PTY ownership. Unsupported versions keep generic terminal launches; they cannot request this integration.

## Review and map responses

`session.changes` returns `session_id`, `base_commit`, `head_commit`, `observed_at`, and `files`, plus the branch comparison `git status` prints: `target_ref` (the local branch checked out in the project root, `refs/heads/…`), `target_commit`, `ahead` and `behind` (`git rev-list --left-right --count <head>...<target>`). All four are `null` when the project is detached, on a remote-tracking or other non-branch ref, on the task's own branch, shares no history with the workspace HEAD, or cannot be read (the project folder moved or its repository identity changed); the review itself still succeeds. `target_upstream` (OG8) is the target's upstream as last fetched, read from the remote-tracking ref already on disk (the call itself makes no fetch; see "Fetched by itself" below): `{ref, name, commit, target_behind, contains_head, contains_own}`, where `ref` is `refs/remotes/<remote>/<branch>` (`branch.<target>.remote` and `.merge`, as `git status` reads them), `name` its short form (`origin/main`), `target_behind` how many commits it has that the target lacks (`git rev-list --count <target>..<upstream>`) and `contains_head` whether the workspace HEAD is in it (`merge-base --is-ancestor`) and `contains_own` whether work of the task's own is: HEAD in it and an entry of the task branch's reflog that made a commit (OG1's rule; with no reflog, ancestry alone) names one in HEAD the target lacks, so a task that only caught up with the upstream (`git merge --ff-only origin/main`) has none. It is read for `session.changes` only, not `session.diff`; it is `null` when the target has no upstream, a local one (`remote = .`), a gone one (configured but its ref absent), when the four fields above are `null`, or when it can't be read, and absent from older runtimes. It adds to them and changes none: `ahead`, `behind`, `compare_commit` and the files still mean the local target, what a merge merges into. A task `ahead` of the target with `contains_own` was merged on the remote (a pull request merged on GitHub) while the project's branch wasn't pulled; the app reads it as "In origin/main". `compare_commit` is what the files are listed against: the merge base with the target when it descends from `base_commit` (so work already on the target isn't listed again, as in `git diff <target>...HEAD`), otherwise `base_commit`. Each file has an opaque `id`, display `path`, `status` (`A`, `M`, `D`, `T`, `U`, or `?`, against `compare_commit` with the working tree included), nullable `additions`/`deletions`, `binary`, and where the change stands: `head_status` (`git diff <compare_commit> HEAD`, committed on the branch and not on the target), `index_status` (`git diff --cached`, to be committed) and `worktree_status` (`git diff`, not staged), each `null` where that comparison shows nothing. A file listed by one of those comparisons alone (committed, then changed back in the working tree) is still listed. Pass the opaque ID back unchanged; it preserves path bytes and distinguishes a staged deletion from an untracked replacement at the same path. Renames are represented as deletion/addition pairs. Files are read with configured clean/process filters off. When the user's Git has Git LFS set up (`filter.lfs.*`), a working-tree change to a file whose `filter` attribute is `lfs` is checked without running Git LFS (LF1): the index blob must be a pointer in git-lfs's own layout (the `git-lfs.github.com/spec/v1` version, `oid sha256:`, `size`, at most 1,024 bytes) and the regular working-tree file (opened without following links) must have that size and SHA-256. Matching content is unchanged: the file is dropped, or, when it is also committed or staged, its `worktree_status` is `null` and `status`, `additions` and `deletions` compare `compare_commit` with the index. Digests are cached per file stamp; up to 2,048 files are checked per call, smallest first, hashing for at most 2 s (never into the review's last second); a file not finished continues on the next call, and until then stays listed. `content_filter` (RG5) is `true` when a file listed for a working-tree change uses a configured filter and wasn't checked this way, so it can be listed when it hasn't changed; it is `false` when none does or the attributes can't be read, and absent from older runtimes. `session.diff` revalidates current membership (a checked Git LFS file whose working tree matched shows its staged diff, `git diff --cached <compare_commit>`) and returns `session_id`, `file_id`, `path`, `patch`, `binary`, `truncated`, and `observed_at`. New-file previews are marked explicitly.

## Frames

A request frame is one line. The app's connection (the runtime's stdin) reads frames of up to 4 MiB including the newline; the runtime advertises this as capability `frames_v2` (ED0), and only then does the app send a request over 64 KiB, and only `files.write`, `files.highlight` (HL0) and `attachment.put` (AT1) (every other request keeps its 64 KiB bound in the app, so behavior there is unchanged). A larger frame still ends the connection, as before: the runtime acts on nothing in it, stops reading, and shuts down as on a closed connection (tasks stopped, workspaces retained). An older runtime ends the connection at 64 KiB, which is why the app needs the capability before sending more. The runtime's other readers keep 64 KiB: supervisors' events and controls and the workspace helper (the supervisor's session specification stays at 1 MiB). Replies are bounded by the app's 8 MiB line limit; the app frames them searching only the bytes each read adds, so framing stays linear in the reply's size (HL0 review: rescanning the pending line per 8 KiB read took over a second for a plain 2 MiB `files.read`).

**A reply's first member is `id`** (SP2), then `version`, then `result` or `error`: the runtime writes `{"id":"…","version":1,…}` (`protocol::Response`, whose fields serde writes in declaration order; its test checks the prefix). The app's client only frames replies on its state queue and finds whose reply a frame is from its first 64 bytes: it reads the top-level object's leading members while each value is a number, `true`, `false`, `null` or a string without escapes, and stops at the first object, array, escape or the 64th byte, so an `id` inside a nested value or a string is never taken (an older order such as `{"version":1,"id":…}` is read the same way). When the prefix holds no `id`, holds two, or is cut off (an older runtime, a long member first), the client decodes the frame's envelope in full on that queue instead. The reply is then decoded by whoever asked, never on that queue: a reply whose full decode names another `id` than its prefix, or is not JSON, is a protocol error: logged in `Logs/runtime.log`, the frame dropped and its request failed (code `protocol`); another protocol `version` closes the connection, as before.

## Connections (SH1)

A runtime has one client at a time. Started by the app (`serve --data-dir D`), the client is its stdin and stdout, and when stdin closes the runtime stops its tasks and exits, as above. Started with `serve --data-dir D --listen` (capability `serve_listen_v1`; a host's runtime, which `attach` starts), it serves the Unix socket `D/control.sock` (mode 0600 in the 0700 data folder; a connection from another user id is refused and logged) and outlives its clients: a client leaving stops nothing, and the next one reads the same state, including terminal output printed meanwhile (`session.output` from its cursor). The newest connection wins: the one it displaces receives `{"version":1,"id":"","error":{"code":"replaced","message":"Another Noon connected to this computer."}}` and is closed. A client that takes no bytes for 10 seconds is dropped (never the runtime); replies to a client that left are discarded. With no client for 15 minutes and nothing running (tasks preparing, running or stopping, merges, writes, repository operations, inspections, cleanups), the runtime logs "no client and nothing running; exiting" and shuts down as on `shutdown`. Its diagnostics go to `D/Logs/runtime.log` itself (rotated at 4 MiB to `runtime.log.1` at start).

`atlas-runtime attach --data-dir D [--start|--no-start]` relays its stdin to the socket and the socket to its stdout, byte for byte, and exits when either ends. With `--start` (the default) and no runtime answering, it starts `serve --listen` detached (its own session, stdin `/dev/null`, output appended to the log, folder `/`) and waits up to 10 s; failing that it prints the error and the log's last 20 lines on stderr and exits 92. With `--no-start` and no runtime it exits 90. Two attaches starting at once share one runtime (the data folder's lock decides). `atlas-runtime version` prints the build.

`hello` also returns `build` (the build id the bundle's host runtimes are made with, `NOON_BUILD`; `<version>-dev` from a plain `cargo build`) and `host: {os, arch, hostname, user, home}`. `shutdown {"if_idle": true}` (capability `shutdown_if_idle_v1`) replies `{stopped: false, reason: "tasks_running", count}` and stops nothing while anything runs; otherwise it is `shutdown`. `logs.tail {bytes?}` (capability `logs_tail_v1`; default 64 KiB, at most 256 KiB) replies `{text}`, the end of `D/Logs/runtime.log` from a line start, lossy UTF-8.

`session.output` takes `wait_ms` (0–5000; capability `output_wait_v1`, SH7). While the task runs and has no output after `after`, the reply waits until some is readable (a waiting reply's task has its output collected at once, rather than after the 40 ms batch, when its last batch was a batch ago or more: a streaming task keeps its batch; since TP1 neither waits for the disk), the task stops running, or `wait_ms` passes (an empty page); otherwise it is answered at once, as without `wait_ms`. The wait is held by the control loop, not a worker: other requests are served meanwhile, and at most 64 replies wait at once (more are answered at once). A keystroke's echo then costs about one round trip (12–24 ms after the input locally, measured November 9). The app uses it (SP1): each terminal's output loop asks with `wait_ms: 2000` when the capability is offered, and asks again as soon as a reply comes; without it the app polls every 100 ms.

**SSH terminal channel (ST3).** A listening helper offers `terminal_lane_v1`
and `terminal_lane_token` to its primary connection in `hello`. The app can
open one additional channel on the same SSH master using
`attach --data-dir D --no-start --lane terminal`. The first request on that
channel is `terminal.lane {token}`, which replies `{connected: true}` when it
belongs to the current primary. The runtime then accepts `session.input`,
`session.resize`, `session.interrupt`, `session.output`, `terminal.input`,
`terminal.resize` and `terminal.output` there. Replies, including waited
output, use that same channel and its own writer. The lane leaves when its
primary leaves or is replaced. Each control carries its target's `instance`
(the task's `resumes` count or shell's `created_at`). A delayed control cannot
reach a restarted process. The primary's first fallback control fences the
old channel after requests already ordered ahead of it. An interrupted poll
restarts at its cursor. Input with uncertain delivery is never replayed.

**Pipelined task output (ST5).** With `output_next_v1`, on the terminal
channel `session.output {id, output_stream, after, wait_ms}` starts a stream
from a numeric cursor. Send a second request with the same `output_stream`
and `after: "next"` while the first is held. It waits its turn and reads from
the last reply's cursor. Up to two requests per task can be held. Start over
with a fresh stream ID and the last displayed cursor after a disconnect or
interrupted read. Tail and history reads always use explicit cursors.

**Conditional SSH snapshots (ST6).** When `snapshot_etag_v1` is offered,
`snapshot {if_changed_since: null}` replies with `{etag, snapshot}`. A
later call with that connection's last applied tag replies
`{unchanged: true}` if the complete snapshot matches. If only the latest
file touches changed, `{etag, last_touches}` replaces that map in the
client's last applied snapshot. Other changes return `{etag, snapshot}`.
Plain `snapshot {}` has its previous reply shape.

**Newest SSH terminal output (ST11).** With `output_tail_v1`, a fresh
task terminal asks for `session.output {id, tail_bytes: 4096, compact_tail: true}`.
The helper supports requests up to 64 KiB and normally returns whole chunks in
forward cursor order. With `compact_tail`, an oversized newest chunk keeps its
cursor and sends only its suffix, with `omitted_prefix_bytes` in the reply. A
history read can fetch the whole chunk at that cursor. The earliest retained
cursor is `first_available`. The live poll continues at the last chunk's cursor.
A later `session.output {id, after, before, page_bytes}`
pages kept output before the preview (`before` is exclusive). The optional byte
budget applies to whole chunks. A page always includes its first chunk when
one is available. An ordinary live poll can also request `page_bytes`. New
PTY output is stored in chunks of at most 12 KiB. Tail and history reads
answer immediately.

A reattached task can ask for `session.output {id, after, page_bytes,
preview_if_behind: 4096}`. A running task with over 32 KiB after `after`
can return a compact tail marked `catch_up_preview: true`. The app uses it
only for display and continues reading at the original cursor. Otherwise the
helper returns the ordinary cursor page. Older helpers can ignore the field.

On Linux, when a task's workspace watcher is unavailable (`workspace_watch/observer_state` `unavailable`), the runtime's log names the computer's inotify limits (`max_user_watches`, `max_user_instances`) and their fix; the journal's vocabulary is unchanged.

## Files (FV1)

`files.list` and `files.read` (capability `files_v1`) let the app browse a task's workspace or a project's checkout. Both run on the two-slot inspection path, never on the control loop, and never write: Git reads use the review's reader (inherited `GIT_*` variables removed, hooks, fsmonitor and configured clean/process filters off, optional locks off, literal pathspecs), and files are opened read-only.

`root` is exactly one of `{"session": <id>}`, the task's workspace (refused while the task is `preparing`, or once its folder is gone), or `{"project": <id>}`, the project's registered folder (refused for a removed project). Either must still be its repository's own top level sharing the registered common directory. A path is named by its `id`: standard base64 of its raw repository-relative bytes, the same encoding as a `ChangedFile` `id` without the `untracked:` prefix. An `id` must decode to a non-empty path of at most 4,096 bytes with no NUL, no leading `/`, no empty, `.` or `..` component, and no component named `.git` in any letter case; anything else is refused. Every parent of the path must be a real folder, checked component by component without following links, so a link never leads outside the root.

`files.list` replies `{root_path, dir, entries, truncated, observed_at}`. `root_path` is the root's canonical folder and `dir` echoes the request. `dir` must name a real folder (not a link): a missing one is "Folder not found; refresh the list", anything else "Not a folder". Entries come from `git ls-files -z --cached` (tracked) and `git ls-files -z --others --exclude-standard` (untracked, not ignored) restricted to `dir`, grouped to the immediate child: a deeper path makes its first component a folder entry. Each entry is `{id, name, path, kind, size, tracked, ignored, status?}`: `kind` is `file`, `dir`, `symlink` or `other` from the child's own metadata (never following a link; a link to a folder is a `symlink`); `size` is its byte length (for a link, the length of its target path), `null` for a folder and for a tracked file deleted from the working tree (listed as a `file`); `tracked` means the child or something under it is in the index. Folders come first, then names in byte order; at most `limit` entries are returned, and fewer when their `id`, `name` and `path` as JSON would pass 6 MiB (control characters in names grow sixfold when escaped); `truncated` says more exist. With `include_ignored: true` ignored entries are listed too (`ignored: true`), from `git ls-files --others --ignored --exclude-standard --directory`, so an ignored folder is one entry; inside an ignored folder Git names only that folder, so the folder itself is read (`readdir`, without following links) and every untracked child is ignored. The listing is streamed rather than held, so a large repository has no output cap: listing the root of a 200,000-file repository takes about 0.2 s. A folder with more than 100,000 children stops collecting there (`truncated: true`; the order then covers only what was collected), and all three listings share a 10-second deadline, past which the request fails ("Git inspection timed out; refresh to try again"). The contents of a submodule or a nested repository belong to another repository and are not listed.

For a task root, unless the request says `status: false` (default `true`), an entry the task's review lists (`session.changes`) carries `status`: the two letters `git status --short` prints, as the app's `ChangedFile.shortStatus` (`??` untracked, `UU` unmerged, otherwise the index letter then the working-tree letter, a space where none). A change only committed on the task's branch has no letters and no `status`. A folder holding a listed change carries `status: "M"`. The review runs after the listing with its own 8-second deadline; when it fails, runs out of time or lists more than 10,000 files, `status` is left out and the listing still succeeds. Project roots never carry `status`. The review is the same work as `session.changes` (a whole-repository status) and runs once per listing, so a client that polls several folders should pass `status: false` and take the letters from the `session.changes` it already reads; the app's Explorer does (FV2; WB2), so polling more folders costs no more reviews.

`files.read` replies `{id, path, size, kind, truncated, lossy, observed_at}` and, by kind, `content`, `line_count`, `base64` or `target`. The path is never followed: a link is `kind: "symlink"` with its `target` (lossy UTF-8) and no content, a folder is `dir` (`size` null), and a FIFO, socket or device is `other` without being opened. A regular file is opened with `O_NOFOLLOW | O_NONBLOCK` and checked again after opening. Files named `.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`, `.heic`, `.bmp`, `.tiff` or `.ico` (any case) are `image` with `base64` up to 4 MiB, else `too_large`. Any other file is `binary` when what is read of it (its first 2 MiB) holds a NUL (no content), otherwise `text`: `content` is at most its first 2 MiB, cut back to the last line end (or a whole UTF-8 character when there is none) with `truncated: true`; invalid UTF-8 is replaced (U+FFFD) with `lossy: true`; `content` is also cut, the same way, where it would pass 6 MiB as a JSON string (a control character is six bytes escaped, a replacement character three), so every reply stays well under the app's 8 MiB line limit (a 4 MiB image is about 5.4 MiB of base64); `line_count` counts the lines of `content`. A path that no longer exists is "File not found; refresh the list".

Since ED0 every `files.read` reply also carries `stamp` and `digest`. `stamp` is `{dev, ino, size, mtime: [s, ns], ctime: [s, ns], mode}` from `lstat` (a link, folder or special file) or from `fstat` of the opened file (a regular file, before reading it). `digest` is the lowercase hex SHA-256 of the bytes read, only when the reply holds exactly the whole file: a `text` reply neither `truncated` nor `lossy`, or an `image`; it is `null` for everything else (truncated or lossy text, `binary`, `too_large`, links, folders, `other`). A save sends it back as `expected_digest`.

## Files named in a terminal (TL1)

`files.locate` (capability `files_locate_v1`) says which file a path printed in a terminal names. The app sends what the text may mean, likeliest first; only the runtime can answer, because the terminal may run on another computer, and links, `~` and letter case are the file system's. It opens and reads nothing, and runs on the inspection slots.

Each candidate is absolute, under `~/` (the runtime account's home), or relative. A relative one is tried in the folders `base` gives, in order: a task's workspace; a project's folder; or, for one of the user's terminals, the working folder of its foreground program, then its shell's, then the folder it started in. The first candidate that exists, every link in it resolved, is the answer: `{found: {candidate, root, id, kind, path}, observed_at}`, or `found: null` when none does. `candidate` is its index; `kind` is `file`, `dir` or `other`; `path` is absolute, for display.

`root` is the innermost folder holding the file among every task's workspace (a task still `preparing` left out) and every project shown in Noon: `{"session": <id>}` or `{"project": <id>}`, with `id` relative to it as `files.read` takes it (`""` for the folder itself). A file under none of them has the root `"computer"`, with `id` relative to `/`. A path with a component named `.git` is refused in every root.

**The `computer` root.** `files.read` also takes `"root": "computer"` (same capability): any file this account can read, by its `id` relative to `/`, with a project file's rules (no link followed in any component, only a regular file opened, the same size limits, nothing named `.git`) and the same reply, except that `path` is absolute. It's read-only: `files.list`, `files.find`, `files.search`, `files.write` and `terminal.open` refuse it with "Files outside your projects can only be read". A paired phone can't reach either: the app's phone bridge sends only a task's output, input and size.

## A file in pieces (PV2)

`files.bytes` (capability `files_bytes_v1`) gives the app a whole file it draws itself: a PDF, or an image past `files.read`'s 4 MiB. `root` and `id` are as for `files.read`, the `computer` root included, and its rules hold: no link followed in any component, only a regular file opened, nothing named `.git`, nothing written. Unlike `files.read` it says nothing about a link, a folder or a pipe: those are errors, as is an `offset` past the end or a `limit` outside 1 to 4 MiB.

The reply is `{id, result, size, stamp, version, observed_at}`, and by `result`:

- `piece`: also `offset` and `base64`, the bytes from `offset`, `limit` of them or up to the end;
- `changed`: `version` was sent and the file is another one now, or it was written to while this piece was read. No bytes; the app starts again from 0;
- `too_large`: over 64 MiB. No bytes.

`version` is one word for the file's `stamp`; sending it with every later piece is what makes them pieces of one file. The app asks for one piece at a time, 1 MiB on this Mac and 256 KiB from a host, so that a key typed over the same SSH connection never waits behind much. It reads a file again only when the stamp its polls report is another one. A file that keeps changing is started again three times, then shown with a sentence instead.

## Editing files (ED0)

`files.write` (capability `files_write_v1`, with `frames_v2`) saves one text file the user edited in Noon, in a task's workspace or a project's checkout: `{root, id, base64, expected_digest, mode?}` → `{result: "written", digest, stamp, size, observed_at}` or `{result: "refused", reason, detail, digest?, stamp?}`. It is the first method that writes the user's files; a refusal changes nothing (no byte, no stamp, no temporary file).

**Request.** `root` and `id` are as for `files.read`. `base64` is the file's new content, standard base64, at most 2 MiB decoded. `expected_digest` is the `files.read` digest of the content the user started from, or `""` to create a file that must not exist. `mode` applies only when creating: `0o644` (the default) or `0o755` (decimal 420 or 493 in JSON). A malformed request (unknown field, invalid base64, a digest that isn't 64 lowercase hex characters, `mode` with a non-empty digest or another value, an unknown task or project) is an error, not a refusal.

**Refusals,** in the order they are checked:
- `path_invalid`: a bad id, or a name starting with `.noon-write-` (Noon's temporary files);
- error code `busy` (not a refusal): the same file (same root, path compared ignoring ASCII case) is already being saved, 16 saves are running, or a Git change (GP1) runs in the task's workspace;
- `agent_working` (task roots): the task is `preparing` or `stopping`, or `running` with `agent_state` `working` or `background`, the rule of `session.git.*`. A terminal-only task (no provider states), a task in any other state, and an ended task are allowed;
- `merging`: a merge or merge recovery runs (any root), or a workspace operation (reconciliation, adoption, cleanup) holds the task; `repository_operating` (project roots): a pull or switch is updating the checkout (a fetch is not);
- `workspace_unavailable`: the task's workspace was never created, or was cleaned up or has a cleanup pending (a workspace or project folder that is gone, or is no longer its repository's own top level, is an error);
- `read_only`: the content holds a NUL byte (Noon saves text) or is over 2 MiB; the existing entry is a link, a folder, a FIFO, socket or device; the file is over 2 MiB, has other hard links (saving would separate it from them), isn't the user's, has no owner write permission, or is locked (`uchg`, `uappnd` and the system flags);
- `in_the_way`: a parent folder is missing (Noon never creates folders), is a link, isn't a folder, or is on another volume;
- `case_conflict`: a part of the path that exists on disk is stored under another name (letter case or Unicode form), read byte for byte from its folder's entries. A Mac volume ignores case, so `readme.md` would otherwise reach `README.md`;
- `changed_on_disk`: the file's current content doesn't hash to `expected_digest`, it was deleted (non-empty digest), it exists (empty digest), or it changed while saving. The reply carries the file's current `digest` and `stamp` when it is a regular file of at most 2 MiB; saving again with that digest overwrites it (the app's Overwrite).

**How it writes.** The control loop checks the request, the task and what runs, and starts the save on a worker thread of its own (never the control loop, never the inspection slots); the reply comes when it ends, within 20 seconds. The worker checks the root as `files.read` does (its own top level, the registered common directory), then opens each parent from the root with `openat(O_DIRECTORY | O_NOFOLLOW)` on the root's volume, checking each name byte for byte. The original is opened `O_NOFOLLOW | O_NONBLOCK`, checked with `fstat` (a regular file, the same file as the name), read (at most 2 MiB) and hashed. The new content is written to `.noon-write-<random>` in the same folder (`O_CREAT | O_EXCL | O_NOFOLLOW`, mode 0600, then the original's permission bits or the requested mode) and flushed to disk (`F_FULLFSYNC`). The still-open original's stamp is checked again, and that the name still names it; any difference refuses `changed_on_disk` with the temporary file removed. Then the two names are exchanged atomically (`renameatx_np(RENAME_SWAP)`): at no moment is the name missing or half written. The file that left the name is removed only when it is exactly the one that was checked (same identity, size and modification time); otherwise (a file renamed into place in the last instant) the names are exchanged back, both versions are kept, and the reply is `changed_on_disk`. A new file is renamed in with `RENAME_EXCL`, so a file created meanwhile is never replaced. The folder is flushed last. The reply's `digest` is the new content's and its `stamp` the new file's, so a following `files.read` reports the same. While a save runs, the task's Git writes (`busy`), merge, resume, workspace cleanup (preview, commit, finish), reconciliation and deletion are refused, as during a Git write; so are a merge in the project and a repository operation on a checkout being saved into (`busy`), and `atlas.erase`.

**Guarantees and limits.** Never follows a link, never writes inside `.git` (refused by the id rules in any case), never creates a folder, never replaces a file without a matching digest. A shutdown asks running saves to stop: one that hasn't exchanged the names yet stops and removes its temporary file; one past that point finishes (the shutdown waits up to 10 seconds, with the Git writes). A runtime killed outright can leave a `.noon-write-*` file (the new content, or the previous version after the exchange); it is never followed, never in a later save's way (each uses a fresh name), and never removed by Noon. Not preserved from the original: other hard links (refused instead), extended attributes, ACLs, file flags, the creation date and Finder information; the new file is the user's, with the original's permission bits (`rwx` for owner, group and others; setuid, setgid and sticky are dropped). A program that keeps the old file open goes on writing to the old copy, which is removed.

**Not the agent's write (OwnWrite).** For a task's workspace, just before the names are exchanged the runtime tells the task's terminal supervisor, if it runs (control `{"kind":"own_write","path":<file id>,"until":<ms since the epoch>}`), and waits up to a second for the control loop to pass it on. The workspace watcher (AM4) then drops the first `workspace_watch/edit` of that file seen before `until`, 2 seconds after the save (a debug runtime takes `ATLAS_FILES_WRITE_OWN_WINDOW_MS`), so the journal, the map and the task's Working state never credit the user's save to the agent. An edit reaches the supervisor at least one 250 ms window after the write, so the announcement arrives first. The watcher keeps at most 64 announcements and never reports `.noon-write-*` names. A write by anything else to the same file within the window, in the same 250 ms batch as the save, is dropped with it. `git_status` still reports the file's new status (`file_state`), which is state, not an edit. A project's checkout has no watcher.

## Entity files and Go to File (WB0)

Two read-only methods on the two-slot inspection path, each with its own capability. Both list files with Git's reader as `files.list` does (hooks, fsmonitor and filters off, a deadline) and name each file by the same `id` (standard base64 of its raw path), so `files.read` with the matching root opens it. `path` is the lossy UTF-8 of the raw path.

**`project.architecture.files`** (capability `architecture_files_v1`): `{id, entity_id, publication_id?, cursor?, limit?}` → `{publication_id, entity_id, files: [{id, path, kind, size, source}], next_cursor?, truncated, observed_at}`.
- Without `publication_id` the default tier answers ("Default tier" under the architecture methods), and the reply names it; with one, either retained tier (`stale_publication` otherwise). Errors: `no_publication` (no map yet), `unknown_entity`, `invalid_cursor`, `stale_publication`, `invalid_value` (a `limit` outside 1–200); other failures are `operation_failed`.
- **Which files.** A file is listed for an entity when the entity is on the `contains` chain of the file's owner under the ownership rule ("Ownership" in the architecture contract). For the structure tier's records (adapters `structure`, `npm`, `python`, `cargo`, `swiftpm`, `xcode`, `gradle` and `maven`: the repository, source groups, packages and targets) the owner and chain are computed over those records only, exactly as `file_count` was counted (SM19), so a source group lists `file_count` files and `source_file_count` of them with `source: true`, in both tiers, while the checkout is unchanged. Records only the full tier adds (a Worker, a Durable Object, an app) own paths too; for those entities ownership is computed over every record of the publication. A package that claims a folder inside a group therefore takes that folder's files from the group, and a folder lists its nested groups' files.
- **Inventory.** The listing is fresh, under the analysis inventory's rules: tracked paths not deleted, plus untracked paths the repository's own ignore rules keep (`core.excludesFile` off, so global excludes don't apply), without submodules or untracked nested repositories. Only regular files are listed, as only they are counted: a link, a FIFO, or a path under a parent that is a link is left out, never followed (`kind` is `file` in v1; `size` is its `lstat` size; `source` is the analysis's `analyzable` rule). A repository listing more than 250,000 paths is refused. Everything runs within 10 s.
- **Paging.** Files come in raw byte order. `next_cursor`, present while more files follow, is opaque (base64url of `files|<publication_id>|<entity_id>|<last raw path>`) and valid only with the same entity and publication; the next page starts after that path, so a file added or removed between pages shifts nothing already read. A page holds at most `limit` files and at most 6 MiB of JSON; `truncated: true` means it stopped early (that budget or the time) and `next_cursor` continues it. A page is empty only for an entity with no files, or when files vanished since the previous page or a page cut by time ended among paths that aren't regular files. Each page lists the checkout again; nothing is cached.

**`files.find`** (capability `files_find_v1`): `{root, query, limit?}` → `{root_path, matches: [{id, path, kind, score}], scanned, matched, truncated, observed_at}`.
- `root` is resolved and checked as for `files.list`. The candidates are what `files.list` lists: `git ls-files -z --cached --others --exclude-standard`, so ignored files are never candidates; untracked nested repositories and anything inside `.git` are skipped.
- **Match.** `query` (1–256 bytes, no NUL) is matched as a subsequence of the path's bytes, ASCII case ignored; whitespace in the query is skipped, and nothing else is special (`..` or `/etc` is only text to match). A query of only spaces is refused.
- **Score** (higher is better): for the best alignment, each matched byte scores 16, plus 48 when it is the first byte of the file name, or 24 when it starts a word (the path's first byte, after `/`, `_`, `-`, `.` or a space, or an uppercase letter after a lowercase one), plus 24 when it directly follows the previous matched byte; the path's length in bytes is subtracted. A path whose query × path length exceeds 65,536 is scored on its first (greedy) alignment instead. Matches are ordered by score, then the shorter path, then raw bytes; `kind` is the path's `lstat` kind (`file`, `dir`, `symlink`, `other`; a tracked file deleted from the working tree is `file`).
- **Bounds.** At most `limit` matches are returned; `matched` counts every path that matched among the `scanned` ones. The scan stops after 250,000 paths or 10 s with `truncated: true`. No result is cached.

## Find in Files (FF1)

`files.search` (capability `files_search_v1`): `{root, query, regex?, case_sensitive?, whole_word?, include?, exclude?, limit?}` → `{root_path, files: [{id, path, lines: [{line, preview_start, preview, ranges}], line_count}], file_count, line_count, searched, skipped: {binary, too_large, unreadable}, truncated, stopped, observed_at}`. Read-only.

- **Which files.** `root` is resolved and checked as for `files.list` (a task still `preparing` is refused). The files are what `files.list` lists: `git ls-files -z --cached --others --exclude-standard` with Git's reader (hooks, fsmonitor and filters off), so ignored files are never searched; untracked nested repositories, submodules' contents and anything inside `.git` are skipped. `include` and `exclude` are comma-separated globs over the path: `*` is any run of bytes but `/`, `**` any run including `/`, `?` one byte but `/`, anything else literal (no braces or classes), ASCII case ignored. A glob matches a path or a folder holding it, at any depth unless it starts with `./` or `/` (then at the root): `*.ts`, `src`, `./docs`, `src/**/*.rs`. A path is searched when it matches `include` (if given) and not `exclude`. Each file is read without following a link (its folders checked as `files.read` checks them); links, folders and paths gone since the listing are skipped without being counted. A file holding a NUL byte is `binary`, one over 8 MiB `too_large`, one that can't be read `unreadable`; none is searched.
- **Match.** One line at a time: lines end at `\n`, and a `\r` before it isn't part of the line, so a match never spans lines. Without `regex` the query is literal text; with it, the Rust `regex` crate's syntax (as ripgrep's), multi-line mode (`^` and `$` at the line's ends), compiled within 8 MiB (else "Invalid regular expression: …", an error). Case is ignored (Unicode simple folding) unless `case_sensitive`. `whole_word` keeps a match only when, at each edge, the character outside it or its own character there isn't a letter, digit or `_` (VS Code's rule). Empty matches are never reported.
- **Reply.** `files` in raw byte order of their paths, each with its matching lines in order: `line` is 1-based, `ranges` the matches' byte offsets in the whole line (at most 50 a line), `preview` the lossy UTF-8 of at most 240 of the line's bytes from byte `preview_start` (the line's start, past its indentation, or 40 bytes before the first match on a long line; never inside a character). `line_count` (per file and in all) and `file_count` count every match found in the files searched, which can be more than the lines returned.
- **Bounds.** At most `limit` lines are returned: the first ones in path order, whatever the threads' timing (files are claimed in order and every claimed file is finished). Up to 250,000 paths are listed and the search ends after 15 s; the reply's JSON stays under 6 MiB. `stopped` says why a search ended early (`limit`, `time`, `files`, `size`) and `truncated` is then true; with `limit`, more matches may exist in files not searched. Files are read on up to four threads.
- **Lane.** A search runs off the control loop and outside the two shared inspection slots, so Changes, diffs and the map are never kept waiting. Each new `files.search` tells every running one to stop (it fails with "Search stopped: …" at its next file, within about 50 ms); at most two run, so a third arriving while two are still stopping is refused with `busy`. `files.search.cancel` stops them all without starting another. Shutdown cancels a running search and doesn't wait for it. Nothing is cached.

## The user's terminals (T1)

`terminal.*` (capability `terminals_v1`) runs the user's own shells, as an editor's terminal panel does. A terminal is the account's login shell (the account's shell from the user database, else `$SHELL`, else zsh; started with `-l`, as Terminal does) in a PTY the runtime owns, in a project's registered folder or a task's workspace (`root` as `files.*` take it; a task still `preparing`, a folder that is gone or is a link, is refused). It is kept in memory only: never a session, never in the database or the snapshot, never on the map or in a merge. A workspace cleanup (`session.workspace.cleanup.commit`) is refused while a terminal whose shell runs was opened in that workspace ("A terminal is open in this workspace; close it, then free the workspace. No files removed"); automatic freeing keeps such a workspace as it keeps any folder a program uses. Its environment is the login environment the runtime read (never waiting for it; else the basics of the runtime's own: `HOME`, `USER`, `LOGNAME`, `PATH`, `SHELL`, `TMPDIR`, `LANG`, `LC_*`, `SSH_AUTH_SOCK`), without Noon's own variables (`ATLAS_*`, `NOON_*`, `GIT_TRACE2*`), with `TERM=xterm-256color`, `COLORTERM=truecolor` and `TERM_PROGRAM=Noon`. A debug runtime runs `ATLAS_TERMINAL_SHELL` instead, without arguments.

- **Open.** `{id, root, cols?, rows?}` → the terminal as `terminal.list` lists it: `{id, root, folder, program, pid, title, created_at, ended, exit_code}`. The id is the caller's; an id in use is refused. At most 16 terminals run at once ("Noon runs at most 16 terminals at once…"); 32 are kept, ended ones included (the oldest ended one is forgotten first).
- **Output.** `{id, after?, wait_ms?}` → `{chunks: [{seq, data}], first_available, retention_bytes, truncated, more, ended, exit_code}`, as `session.output` pages a task's: each read from the PTY is a chunk (a served chunk never changes), the newest 1 MiB and 8,192 chunks are kept, `truncated` says output before `after` was dropped. With `wait_ms` (at most 5 s; at most 64 polls wait, more are answered at once) the reply is held until output after `after` arrives, the shell ends or the terminal is closed. `ended` turns true once the shell exits; `exit_code` is its code, null while it runs or when a signal ended it.
- **Input and size.** `terminal.input` queues base64 bytes for the shell (written in order on the terminal's own thread, never the control loop); 256 queued chunks refuse more with `busy`; an ended shell refuses input. `terminal.resize` sets the PTY's size (2–1,000 columns, 2–500 rows).
- **Close and shutdown.** `terminal.close` hangs the terminal up as closing a Terminal window does: the shell's process group and the PTY's foreground process group get SIGHUP, and whatever of them still runs 2 s later gets SIGKILL; the terminal is forgotten at once (later requests for it fail "No such terminal; it was closed"). Programs the user started in the background and detached (`nohup … &`, a daemon) are left alone; one in front is ended even under `nohup`. A shell is signalled only while it is unreaped (its exit is recorded and it is reaped under one lock), so a process id the system has reused is never signalled; after the grace period the foreground group gets SIGKILL whether or not the shell has ended (a program that ignores SIGHUP, such as a server, is still ended). The runtime's shutdown hangs up every terminal, waits up to 1.5 s for their programs to end, then kills what remains, so on the Mac they end when Noon quits; a host's helper keeps them while Noon is away and ends them when it exits (15 minutes after its last client with no task running: terminals don't keep it running). `shutdown {"if_idle": true}` (a helper update, Remove Data) is refused while a terminal runs: `{"stopped": false, "reason": "terminals_running", "count": n}`.

## Highlighting (HL0)

Syntax spans for the app's editor, computed by the runtime with the tree-sitter grammars the map already uses, and four more for JSON, Markdown, YAML and shell (ED6). Capability `files_highlight_v1`.

**Requests.**
- `files.read` with `highlight: true`: a `text` reply whose file name's extension names a language (below) also carries `language`, `highlights` and `highlights_truncated`. A file with no known language, and any other kind, carries none of them; without `highlight` the reply is as before. Spans need the exact file: a reply that is `truncated` or `lossy`, or text over 512 KiB, has `highlights: ""` (no spans) and `highlights_truncated: true`.
- `files.highlight` `{language, content}` → `{language, highlights, highlights_truncated, observed_at}` for text the app holds (an edited buffer that differs from the file). `language` is one of the names below (else the error "Unknown highlight language"); `content` is a JSON string, so its UTF-8 is what is highlighted. Content over 512 KiB gets `highlights: ""`, `highlights_truncated: true` (not an error); the app doesn't send it. It reads nothing on disk and runs on the inspection slots. Its request exceeds 64 KiB for content over about 64 KiB, so the app sends it only when the runtime also offers `frames_v2`; without that it doesn't offer re-highlighting, and a read's spans still work.

**Languages,** from the extension (ASCII case ignored) or, for a few, the whole name: `javascript` (`js`, `mjs`, `cjs`, `jsx`), `typescript` (`ts`, `mts`, `cts`), `tsx`, `html` (`html`, `htm`), `css`, `swift`, `python` (`py`), `go`, `rust` (`rs`), `json` (`json`, `jsonc`, `webmanifest`, `resolved`, and `.prettierrc`, `.eslintrc`, `.babelrc`, `.swcrc`; comments are read in all of them), `markdown` (`md`, `markdown`), `yaml` (`yaml`, `yml`), `shell` (`sh`, `bash`, `zsh`, and `.bashrc`, `.bash_profile`, `.bash_aliases`, `.zshrc`, `.zprofile`, `.zshenv`, `.zlogin`, `.profile`; all read as Bash). An older runtime knows none of these four and sends no `language` for them. Each language's query is its grammar crate's own highlights query: JavaScript's with its JSX patterns (the JavaScript grammar parses JSX); TypeScript's is JavaScript's followed by TypeScript's (as the TypeScript grammar's `tree-sitter.json` layers them); TSX's is JavaScript's, its JSX patterns, then TypeScript's. All compile against their grammar (a unit test checks every one). Markdown is two grammars: its blocks are read first, then each block's inline text (paragraphs, headings, table cells) with the other, whose spans nest in the block's; code in a fence is one plain `variable` span. No injections (a `<script>` in HTML, a template in JS) and no locals in v1.

**Spans.** `highlights` is one string: standard base64 of packed 9-byte records, each `start` (u32, little-endian), `end` (u32, little-endian) and the class's code (u8, the table below). One string rather than 100,000 JSON arrays, so the app frames and parses a reply cheaply (the review measured about 3 s of framing and 0.4 s of parsing on the app's runtime queue for the array form of a maximal reply); the client unpacks it where it decodes the reply, not on that queue. A client skips a record whose code it doesn't know, whose range is empty or reversed, or that doesn't start at or after the previous record's end, and ignores a trailing partial record. Offsets are bytes, `start` inclusive, `end` exclusive, sorted and disjoint (a span starts at or after the previous one's end), with gaps where nothing is captured. Offsets count bytes of the file as read, which for an exact text reply are exactly the UTF-8 bytes of `content`; for `files.highlight` they count the UTF-8 bytes of `content`. A UTF-8 byte-order mark is not parsed but is counted: `content` starts with U+FEFF and the first span starts at byte 3 or later. Converting to UTF-16 (or lines) is the client's job. Adjacent spans of one class are merged.
- **Nesting.** Captures nest (a string holding an escape, a template holding a substitution): the innermost wins its bytes and splits the outer one. One range captured by several patterns takes the class of the later pattern in the query, except for Go and JSON, where the earlier one wins (JSON's key pattern comes before its string one). The JavaScript, TypeScript, Python and Swift queries list a generic `(identifier) @variable` (or `simple_identifier`) before the specific patterns, as current `tree-sitter-highlight` and Neovim resolve them; Rust's puts "uppercase names in paths are types" after "uppercase names are constructors", and CSS's puts a pseudo-element's or pseudo-class's name (`attribute`) after `tag_name`/`class_name`, which only the later-wins rule reaches (one CSS pattern meant the other way: a `--custom` property name colours as `property`, not `variable`). Go's query lists its catch-all `(identifier) @variable` last, so its specific patterns win only with the earlier-wins rule. HTML's patterns don't overlap.
- **Predicates.** `#eq?`, `#match?`, `#any-of?` and their negated and `any-` forms are evaluated (by the tree-sitter crate). `#is-not? local` (JavaScript's builtins such as `console` and `require`) is taken as true, since there are no locals: a builtin's name colours as one even where a local variable shadows it, as `tree-sitter-highlight` does without a locals query. A pattern with any other predicate (`#is?`, `#is-not?` of another property, an unknown operator) is disabled, so it colours nothing rather than something wrong; none of the shipped queries has one.

**Classes.** A capture name maps to one of 14 classes by its exact name, else its first component; a name that maps to none (`@spell`, `@label`, `@text.emphasis`, anything unknown) colours nothing. The code is the class's position in this table (0–13).

| Code | Class | Capture names |
| --- | --- | --- |
| 0 | `keyword` | `keyword*`, `conditional`, `repeat`, `include`, `exception`, `variable.builtin` (`self`, `this`, `super`, JavaScript's `console`/`window`), `character.special` (Swift's `_`), `text.title` (Markdown's headings) |
| 1 | `string` | `string*` (but `string.escape` and `string.special.key`), `character`, `text.literal` (Markdown's code) |
| 2 | `comment` | `comment*` |
| 3 | `number` | `number*`, `float` |
| 4 | `function` | `function*`, `method*`, `constructor` (JavaScript, Python and Rust capitalised calls, Swift's `init`), `text.reference` (a Markdown link's words) |
| 5 | `type` | `type*`, `module`, `namespace`, `text.strong` (Markdown's bold) |
| 6 | `constant` | `constant*` (`constant.builtin`: `true`, `nil`, Rust's number literals), `boolean` |
| 7 | `property` | `property`, `field`, `variable.member`, `string.special.key` (JSON's keys), `text.uri` |
| 8 | `punctuation` | `punctuation*` |
| 9 | `operator` | `operator*` |
| 10 | `tag` | `tag*` |
| 11 | `attribute` | `attribute*` (HTML and JSX attributes, Swift and Rust attributes) |
| 12 | `variable` | `variable*` (but the two above), e.g. `variable.parameter`; `none` (plain inside something coloured) |
| 13 | `embedded` | `embedded`, `escape`, `string.escape` |

**Bounds.** Text over 512 KiB gets no spans. Parsing and querying share a 2-second budget; they run in a process of their own, killed 4 seconds after the request (some text keeps the parser from looking at the clock) and when the runtime shuts down. Past either, or when a text makes the parser crash (YAML nested 254 levels deep), the reply has no spans and `highlights_truncated: true`, not an error. At most 100,000 spans are returned, the first ones in the text, with `highlights_truncated: true` past that (dense code reaches it near 450 KiB). A reply with 512 KiB of text (up to 3 MiB as JSON) and 100,000 spans (1.2 MB of base64) stays under the app's 8 MiB line: about 4.3 MB, framed in about 1 ms and its envelope parsed in 17–19 ms on the app's queue, the reply decoded with its spans unpacked in 30–63 ms off it (Core's Debug tests). Each language's query is compiled once per such process, which is reused; each request parses afresh (no incremental parsing in v1). Measured on 512 KiB (a release runtime, best of 3): Swift from this repository 54 ms (68,180 spans), generated TypeScript 60 ms (cut at 100,000 spans, at byte 463,674); a debug runtime about 0.23 s and 0.33 s.

**For the app (HL1).** Highlighting costs a parse per request and enlarges the reply, so a client asks for it sparingly: a poll of an open file sends `highlight: true` only when the file's `digest` (or `stamp`) changed since its last spans, never on every poll; `files.highlight` is sent for one buffer at a time (at most one in flight, a newer edit replacing a queued one), after the user pauses typing, and yields to every other inspection (Changes, Files, Go to File), since it shares their two slots.

## Committing in a task (GP1)

`session.git.stage`, `session.git.discard` and `session.git.commit` (capability `workspace_commit_v1`) let the user stage, unstage, discard and commit files in a task's workspace without asking the agent or opening a terminal. Merge and Push semantics are unchanged: these methods only touch the task's own index, working tree and branch (`atlas/<id>`), never another branch or a remote, and Merge still merges only committed work.

**Letter case.** A Mac volume is usually case-insensitive, so `README.md` can find another file, `Readme.md` (an agent's case-only rename, or a new file). Before a path is staged, restored, unstaged or removed, every part of it that exists on disk must be stored under exactly that name (read from its folder's entries, byte for byte); otherwise it is left alone with reason `case_conflict` (staging lists it in `skipped`, discard in `kept`), so Git never overwrites, removes or stages a different file under the asked name. A name stored in another Unicode normalization than its id also counts as a conflict. Unstaging reads only HEAD and the index, so it isn't checked.

**Paths.** `paths` are file ids: standard base64 of raw repository-relative bytes, as `files.list` and `session.changes` give them; a Changes id's `untracked:` prefix is accepted. Ids are checked as for `files.read` (no NUL, not absolute, no empty, `.` or `..` component, nothing named `.git` in any case, at most 4,096 bytes); one bad id refuses the whole request with `path_invalid`, before anything runs. Duplicates count once. A path need not exist on disk (a deleted file), but every parent that exists must be a real folder, never a link; a missing parent is fine. At most 2,000 paths per request, and a request frame is 64 KiB, so a client sends large selections in several requests. Pathspecs are literal (`--literal-pathspecs`): `*` is a file name, not a pattern.

**Running.** The control loop only checks the request and the task's state; the write itself runs on a worker thread of its own (not the two inspection slots, so a slow hook never blocks Changes or Files) and its reply arrives when it ends. One write per task at a time: another request for the same task while one runs is refused with error code `busy`. While a write runs, the task's merge, resume, workspace cleanup (preview, commit, finish), reconciliation and deletion are refused, and so is `atlas.erase`. Every Git command runs as the user's Git, as in Terminal: merge's environment (inherited `GIT_*` variables removed, `GIT_TERMINAL_PROMPT=0`, `GIT_EDITOR=true`, no sequence editor, stdin `/dev/null`, a process group of its own) plus the login shell's environment (RG1: the profile's PATH, so `git-lfs` and hook tools such as `node` or `pre-commit` are found, `SSH_AUTH_SOCK`, GPG agent variables, identity variables, `GIT_SSH_COMMAND`), except variables that would point Git elsewhere (`GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, object directories, `GIT_COMMON_DIR`, `GIT_NAMESPACE`, pathspec modes, `GIT_OPTIONAL_LOCKS`). The repository's configuration, filters (Git LFS's clean and smudge), hooks and signing (`commit.gpgsign`) apply. Merge itself keeps its own environment, without the login shell's. A stage or discard has a 60-second deadline, a commit 300 seconds (as a merge: hook frameworks' first runs install their tools). Past it, or when the runtime shuts down (which waits up to 10 seconds), the process group gets SIGINT, as Ctrl-C in Terminal: Git removes its lock files, and pre-commit and lint-staged put back the unstaged changes they set aside while hooks run (SIGTERM would skip their clean-up). Only while something of the group still runs does it get SIGTERM five seconds later, then SIGKILL two seconds after that. The detail of a stopped commit says where those frameworks keep set-aside changes if any are missing (pre-commit's patch in `~/.cache/pre-commit`, a lint-staged backup in `git stash list`). Reads before and after (the index, HEAD, the listings) use the review's reader. Nothing is cached runtime-side, so the next `session.changes` shows the result.

**Replies.** `result` is `ok`, `refused` (nothing was changed; `reason` and a `detail` sentence) or `failed` (Git or a hook ran and failed; `reason`, `detail`, and `output`, the last 64 KiB of its combined output, with `output_truncated`). Refusal reasons:
- `agent_working`: the task is `preparing` or `stopping`, or `running` with `agent_state` `working` or `background` (the agent owns the index then). A running task in any other provider state (ready, review, approval, input), and a running terminal-only task (no provider states: Gemini CLI, OpenCode, custom commands, Codex in terminal mode), is allowed, as is any ended task;
- `merging`: a merge, merge recovery or workspace operation (reconciliation, adoption, cleanup) is running;
- `workspace_unavailable`: the workspace was never created, is gone, or was cleaned up (or has a cleanup pending);
- `index_locked`: the workspace's `index.lock` (in `.git/worktrees/<name>/`) exists, or Git reported another process's lock; the lock is never removed;
- `path_invalid`: a bad id;
- `unmerged` (commit): the index has unresolved conflicts (`git ls-files -u`);
- `nothing_staged` (commit): `git diff --cached --quiet` finds nothing staged;
- `identity_missing` (commit): `git var GIT_AUTHOR_IDENT`/`GIT_COMMITTER_IDENT` fails, or no name or no email is configured: `user.name`/`user.email`, or both the author's and the committer's (`author.*` and `committer.*` settings, `GIT_AUTHOR_*` and `GIT_COMMITTER_*` variables, `EMAIL` for both emails), since Git would otherwise invent one from the account and host name; the detail tells the user to run `git config --global user.name "…"` and `user.email`.

Failure reasons (a commit's only when HEAD didn't move onto a new commit): `hook_failed` (Git exited non-zero, hooks weren't skipped, and an executable `pre-commit`, `prepare-commit-msg` or `commit-msg` hook is installed, in `core.hooksPath` or the hooks folder), `signing_failed` (Git's output says it failed to sign), `commit_failed` (any other failure, including with `skip_hooks`, or HEAD moved elsewhere), `hook_timeout` (commit past its deadline), `timeout` (stage or discard past its deadline), `git_failed` (stage: Git refused), `cancelled` (the runtime shut down meanwhile; the app never sees this reply). A malformed request (unknown field, wrong type, unconfirmed discard, blank or oversized message, more than 2,000 paths, an unknown task) is an error, not a refusal.

**`session.git.stage`** with `unstage: false` runs `git add -A -- <paths>`: a modified, deleted or untracked file is staged; a folder id stages what changed under it. A path neither on disk nor in the index (gone since the list was read) is left out and listed in `skipped` as `missing`, an untracked path Git ignores as `ignored` (Git refuses an ignored path named explicitly), so the rest still stage; a path whose existing parent is a link or a file is `skipped` with `parent_link` or `parent_not_folder`, and a case variant with `case_conflict`. With `unstage: true` it runs `git reset -q -- <paths>`: the index entry returns to HEAD's (a file only added leaves the index and becomes untracked), and the working tree is untouched. `changed` counts the paths whose index entries differ afterwards (`git ls-files -s` before and after).

**`session.git.discard`** needs `confirmed: true`. It changes only the paths named, each classified first with the review's reader: in HEAD (`git ls-tree`), only in the index (added), or untracked and not ignored (`git ls-files --others --exclude-standard`). Paths in HEAD are restored with `git restore --source=HEAD --staged --worktree -- <paths>` (`restored`). Added paths are unstaged with `git reset -q`, then removed like untracked files. Untracked files are removed (`removed`) by walking from the workspace folder with `openat(O_NOFOLLOW | O_DIRECTORY)` per parent and `unlinkat` on the last component, so nothing outside the workspace can be reached even if a folder is swapped for a link meanwhile: a regular file is removed; a symbolic link is removed itself, never what it points to; anything else is `kept` with a reason: `folder` (a folder, tracked or untracked: discard files one by one), `submodule`, `not_changed` (ignored, inside a nested repository, or not listed by Git), `missing`, `parent_link`, `parent_not_folder`, `not_a_file` (a FIFO, socket or device), `case_conflict`, `unremovable`, or the reason a Git step failed: `git_failed` (Git refused; its output is in `output`), `index_locked`, `timeout` or `cancelled`. After a timeout or a lock the later Git step (unstaging added paths) is not run and its paths are kept with that reason; after a cancellation no file is removed either. Paths an earlier step already restored are still reported as `restored`. Restoring runs the user's smudge filters. No folder is ever removed, even when it becomes empty.

**`session.git.update`** (PL11) takes the same guards as the other writes (the agent at rest, no merge or cleanup running, one write at a time), then refuses unless the workspace is on the task's own branch at `expected_head`, the target is at `expected_target`, nothing is uncommitted (untracked files included) and the target isn't already contained. With the merge check's safeguards (no custom merge driver, no disabled filter on changed paths), `merge-tree --write-tree` of the task's head and the target either lists conflicts (refused, `paths`, nothing changed) or gives the tree; `commit-tree` with both parents makes "Merge branch '<target>' into <task branch>" as the user (no hooks), and the branch moves to it with `merge --ff-only --no-overwrite-ignore` (hooks off; an ignored file the target now tracks makes it fail, `update_failed`, and nothing changes). Interrupted before that, only an unreachable commit object exists.

**`session.git.commit`** refuses `unmerged`, `nothing_staged` and `identity_missing` first, then runs `git commit -m <message> [--no-verify]` with the message trimmed of leading and trailing white space. Hooks (`pre-commit`, `prepare-commit-msg`, `commit-msg`, `post-commit`) run unless `skip_hooks`; their output is returned. It replies `{result: "ok", commit, summary, files_changed, output, output_truncated}`: `commit` is the new HEAD, `summary` the message's first line, `files_changed` the paths in `git diff-tree --root` of the commit. Whatever Git's exit, the commit is reported once HEAD moved onto a new commit whose parent is the previous HEAD: when a hook that runs after the commit (`post-commit`) overran, was stopped at shutdown or Git exited non-zero, the reply is still `ok` with that `commit`, plus `warning` (`hook_timeout`, `cancelled` or `exit_status`) and a `detail` sentence. The task's branch moves; its creation baseline, workspace and record don't. The app refreshes Changes, where the commit shows as committed on the branch (and Merge follows through its preflight).

## Your repository (GP3)

`project.repository.status` (capability `repository_panel_v1`) shows the project's own checkout (the folder the project was added from, `projects.path`) as a repository; `project.repository.operate`, `.operation` and `.cancel` (capability `repository_operations_v1`) fetch, pull, push and switch branches there. **Merge never pushes; only `project.repository.operate` with `operation: "push"` does, only the current branch, and never forced** (no `--force`, `--force-with-lease`, `+` refspec, `--mirror`, `--all` or `--tags`).

**Status.** Read-only, on the two inspection slots, with the review's reader (inherited `GIT_*` variables removed; hooks, fsmonitor, configured clean/process filters and lazy fetches off; optional locks off, so the index is never refreshed or written). The checkout must still be its own top level sharing the registered common directory (`review::verify_identity`), else an error. The reply:
- `head` (full OID, `null` before the first commit), `branch` (the checked-out branch, `null` when detached), `detached`;
- `upstream`: `null`, or `{remote, branch, ref, ahead, behind, gone}` for the current branch's configured upstream: `remote` its remote (`.` for a local branch), `branch` the branch on the remote, `ref` the short remote-tracking name (`origin/main`), `ahead`/`behind` commit counts against it (`null` when it is `gone`: configured, but its remote-tracking branch no longer exists);
- `remotes`: `[{name, url}]`, at most 50, in configuration order, each the first `remote.<name>.url`. URLs are redacted: a URL's user name and password, query and fragment are removed (`https://user:token@example.com/x.git?y` shows as `https://example.com/x.git`), a scp-like address keeps its user (`git@github.com:o/r.git`) but loses a `user:password@` prefix, credential fields are replaced with `<redacted>` (the map's redaction, `architecture/text.rs`), control characters are replaced, and a URL is at most 1,024 bytes;
- `dirty`: `{staged, unstaged, unmerged, untracked, untracked_truncated}` from `git status --porcelain=v2 -z --branch --no-renames --ignore-submodules=dirty --untracked-files=normal`: per tracked entry, a staged change counts in `staged` and a working-tree change in `unstaged` (a file can count in both); unresolved conflicts in `unmerged`; untracked files and folders (as Git lists them, not ignored ones) in `untracked`, which stops at 10,000 with `untracked_truncated`. When that listing runs past its 8-second deadline (a huge unignored folder), status is read again without untracked files and `untracked` is `null`;
- `commits`: at most 60 from HEAD (`git log -z --no-show-signature --format=%H%x00%h%x00%s%x00%an%x00%at%x00%P%x00%D`), newest first, each `{sha, short, subject, author, time (Unix seconds), parents, refs}`; text is lossy UTF-8, `subject` at most 300 bytes, `author` and each ref at most 255, at most 10 `refs` per commit as Git decorates them (`HEAD -> main`, `origin/main`, `tag: v1`);
- `branches`: local branches, the current one first, then the 500 most recently committed (`branches_truncated` when there are more, or when a name over 255 bytes or an unreadable line was left out), each `{name, sha, upstream (short name or null), upstream_gone, ahead, behind (null without an upstream), current, checked_out_at, task_id}`: `checked_out_at` is the worktree holding it (`git worktree list --porcelain -z`; the project folder for the current branch, a task's workspace for its `atlas/<id>` branch), `task_id` the task when the name is `atlas/<id>` and that task exists in this project;
- `remote_branches`: the number of remote-tracking branches (without `<remote>/HEAD` links), or `null` if not read;
- `last_fetch`: the modification time of the checkout's `FETCH_HEAD` (Unix milliseconds; any fetch, in Noon or Terminal), or `null`;
- `operation`: the project's running or last operation as `project.repository.operation` gives it, without `output`, or `null`;
- `observed_at` (Unix milliseconds).

A reply is at most 1 MiB: past it, branches are dropped from the least recent (`branches_truncated`), then commits from the oldest (`commits_truncated`).

**History (GH1, `repository_history_v1`).** Read-only, on the inspection slots, with the status's reader; the commit must exist (`rev-parse --verify <sha>^{commit}`), and ids are full lower-case hex (anything else is an error, never a revision Git would parse).
- `project.repository.log`: `git log -z --max-count=<limit+1> --skip=<skip>` of `from` with the status's format; `from` names the commit the pages start from, so pages read while HEAD moves still line up (the app passes the HEAD its status showed and skips the status's commits). `more` says whether commits follow; with `count`, `total` is `git rev-list --count <from>`. A checkout without commits answers `{from: null, commits: [], more: false}`.
- `project.repository.commit`: `{sha, short, parents, compared_to, author, time, committer, committed, refs, subject, body, files, files_truncated, changed, additions, deletions, observed_at}`. Files compare the commit with its first parent (`compared_to`; a merge as GitHub shows it) or, for a root commit, the empty tree (`compared_to: null`), with rename detection (`git diff-tree -r -M --no-commit-id --no-ext-diff --no-textconv`, `--raw` and `--numstat`). Each file: `{id, path, old_path, status, additions, deletions, binary}`; `id` is the new path's bytes in base64, `status` Git's letter (A, M, D, R, C, T), counts `null` for a binary file. At most 3,000 files are listed (`files_truncated`); `changed`, `additions` and `deletions` count them all. The body is at most 64 KiB.
- `project.repository.commit_diff`: the file's patch (with a rename's old path, so it reads as a rename), at most 256 KiB (`truncated`), empty for a binary file; with `highlight`, the syntax spans `session.diff` gives. A file the commit doesn't change is an error.

**Operate.** The control loop checks the request and what it knows, and refuses at once (nothing runs, no operation is recorded): `not_confirmed` (push or switch without `confirmed: true`), `busy` (an operation runs in this project; one at a time per project, any number across projects), `merging` (a merge or merge recovery runs and the operation is a pull, push or switch; a fetch only updates remote-tracking branches and may run beside a merge), `workspace_operation` (a workspace cleanup, cleanup finish, reconciliation or adoption of a task in this project runs). A malformed request (an unknown field such as `force`, an unknown operation, a `branch` for anything but switch, a switch without one, a branch name empty, over 255 bytes, starting with `-` or holding a control character, an unknown or removed project) is an error. Otherwise the operation starts on a worker thread of its own (not the inspection slots) and is recorded as `running`; the worker reads the checkout (status, the current branch and its upstream, remotes, worktrees) and replies `{result: "started", operation_id, command}` (`command` is what will run, for display: `git push origin refs/heads/main:refs/heads/main`) or `{result: "refused", reason, detail}` (the record ends `refused` with the same reason). Worker refusals: `repository_unavailable` (the folder is gone), `no_remote` (fetch or pull: no upstream remote and no `origin`; push: no upstream and no `origin`, or the upstream is a local branch), `detached` (pull or push with no branch checked out), `no_commits` (pull or push before the first commit), `no_upstream` (pull of a branch without an upstream, or one that can't be read), `dirty` (pull or switch with staged, unstaged or unmerged changes; untracked and ignored files are allowed unless the update would touch them, see `would_overwrite`), `would_overwrite` (switch: the branch adds a path where an untracked or ignored file exists, under any letter case, or a file where a parent folder of one exists, or replaces a tracked folder holding untracked files with a file; the reply's and record's `paths` name them, at most 20), `index_locked` (pull or switch while the checkout's `index.lock` exists; never removed), `already_current`, `branch_not_found` (switch: no local branch has exactly that name, compared byte for byte, since on a case-insensitive volume `refs/heads/MAIN` would find `main`), `checked_out_elsewhere` (switch: another worktree holds the branch, such as a task's workspace holding its `atlas/<id>` branch; the reply's `path` names it, and a worktree whose folder is missing is said to need `git worktree prune`).

While a pull, push or switch runs, a merge of a task into this project is refused (error); while any operation runs, the project's workspace cleanup (commit, finish), reconciliation and adoption, `project.remove` and `atlas.erase` are refused. Task work (agents, GP1 writes in task workspaces) continues meanwhile. Starting a task during a switch or pull creates its workspace from whichever commit the checkout has when its creation reads it.

**Bound to the confirmation (`repository_operations_v2`).** A pull or push may name what its confirmation showed: `expected_branch` (the checked-out branch), `expected_head` (its full commit id) and `expected_upstream` (the upstream's short name, `origin/main`, or `""` for none: a push that publishes the branch). Each given one is checked by the worker against the checkout it reads before anything runs, and a difference is refused (nothing runs; the record ends `refused`): `branch_changed` (another branch, or none, is checked out), `head_moved` (the branch is at another commit) or `upstream_changed`; each detail names what the checkout has now. A pull also refuses `head_moved` when HEAD moved during its fetch. A push with `expected_head` sends exactly that commit by its id (`git push origin <expected_head>:refs/heads/main`), so commits made after the confirmation, even while the push runs, never go with it; publishing a branch that way pushes `<expected_head>:refs/heads/<branch>` and then sets `branch.<branch>.remote` and `.merge` as `--set-upstream` would (Git sets no upstream for a commit pushed by its id). Without the fields (a v1 request) nothing more is checked and a push sends the branch's ref. Malformed fields (a head that isn't 40 or 64 hex digits, an empty branch, control characters, fields on fetch or switch) are errors.

**What runs.** Every command runs as the user's Git (GP1's `user_git`: the repository's and the user's configuration, credential helpers such as the macOS keychain, hooks, the login shell's environment with its PATH and `SSH_AUTH_SOCK`, inherited `GIT_*` variables removed except the login shell's own, minus those that redirect the repository; stdin `/dev/null`, a process group of its own, `GIT_TERMINAL_PROMPT=0`), in the project folder, and never asks for anything: `GIT_ASKPASS` is set empty (so neither `core.askPass` nor `SSH_ASKPASS` is asked by Git), `SSH_ASKPASS` is removed and `SSH_ASKPASS_REQUIRE=never` (ssh never opens a passphrase window), and unless the user chose their own ssh (`GIT_SSH_COMMAND` or `GIT_SSH` in the login environment, or `core.sshCommand` in any Git configuration, all left as they are), `GIT_SSH_COMMAND="ssh -o BatchMode=yes"`, so ssh fails instead of prompting (keys in ssh-agent or the keychain still work; an unknown host key fails rather than being accepted). A remote needing a credential no helper supplies fails at once (`could not read Username …: terminal prompts disabled`). A credential helper that shows its own window (Git Credential Manager) is the user's configuration and may still do so.
- **fetch**: `git fetch --prune <remote>`, the current branch's upstream remote, else `origin`.
- **pull**: never `git pull` (whose `pull.rebase` and `pull.ff` could rebase or merge): `git fetch --prune <remote>` (skipped when the upstream is a local branch), then the upstream's commit is read; if HEAD already contains it, nothing more runs (`succeeded`); if HEAD is not its ancestor (both have new commits) the pull ends `failed`/`diverged` with HEAD unchanged; uncommitted tracked changes that appeared during the fetch end it `refused`/`dirty`, and another branch checked out meanwhile `refused`/`branch_changed` (both checked before the ancestry); untracked or ignored files the fast-forward would write over or remove end it `refused`/`would_overwrite` with their `paths` (the merge preflight's check, F1: Git silently replaces ignored files, such as a `.env` the user never committed, unless told not to); else `git merge --ff-only --no-autostash --no-edit --no-overwrite-ignore <that commit>`. It never creates a commit, rebases or stashes. A post-merge hook runs.
- **push**: the current branch only, to its upstream: `git push --no-follow-tags --recurse-submodules=no <remote> refs/heads/<branch>:<upstream's branch on the remote>` (the branch read before the push, not HEAD, so a branch checked out in Terminal meanwhile is never pushed to it); without an upstream, `git push --no-follow-tags --recurse-submodules=no --set-upstream origin refs/heads/<branch>:refs/heads/<branch>`, which also sets it. No tags (even with `push.followTags`) or submodules are pushed. Pre-push hooks run. When the remote's branch has commits this one doesn't (a non-fast-forward), the remote refuses the push and it ends `failed`/`rejected`.
- **switch**: `git switch --no-guess --no-overwrite-ignore <branch>`, to an existing local branch only (no creation, no detaching, no remote-branch guessing), after the `would_overwrite` check and a fresh check for tracked changes. The post-checkout hook runs.

Fetch, pull and push have a 10-minute deadline, switch 60 seconds. Past it, on `project.repository.cancel`, or when the runtime shuts down (which asks operations and GP1 writes to stop once and waits for them once, at most 10 seconds in all, then at most 5 more for running tasks' terminals, before replying), the process group gets SIGINT (Git removes its lock files; hooks can clean up), then SIGTERM five seconds later and SIGKILL two seconds after that, each only while something of the group still runs. **The step that updates the checkout's files (a pull's merge, a switch) is never cancelled**: stopping Git partway (a slow smudge filter such as Git LFS's) leaves new files written and the index old. Once that step starts, the record's `cancellable` is false, `project.repository.cancel` replies `{cancelled: false}` (the app shows "Updating files…" without Cancel), and shutdown doesn't stop it: it waits for it within its 10 seconds, and past them Git, in its own process group, finishes on its own. Only its deadline stops it. So that Git outlives the runtime, the step runs with `--no-progress` and its output goes to a file, `<data>/repository-operations/<project>.log` (0600, in a 0700 folder; read for `output` as it grows), never to a pipe that would close with the runtime and end Git with SIGPIPE halfway. Before the step starts, a marker, `<data>/repository-operations/<project>.json` (0600, written whole), records the operation, its command, the commit it moves to, HEAD before, the switch's branch, the untracked files before (at most 10,000) and when the step started with its deadline. When the outcome is known the marker is removed if the update succeeded; otherwise the outcome is stored in it. When the runtime starts, each project's marker becomes its last operation: a stored outcome is reported as it was; without one (the runtime exited during the step), the project is busy while the outcome is found: while the checkout's `index.lock` exists (Git still running, at most until the step's deadline plus a minute) the state is `running_detached` and cancel replies `{cancelled: false}`; then the checkout is read: HEAD at the target (and, for a switch, on the branch) is `succeeded` with reason `finished_after_restart`; HEAD neither where the update started nor at its target (moved in Terminal since) is `failed`/`unexpected_head`, reported before anything else, since the working tree's changes are then not the update's to explain; tracked changes or new untracked files are `failed`/`interrupted_update` as below, except that the detail says edits made since Noon quit can be among them and asks the user to check which changes came from the update (`git status`) before restoring anything, and offers only how to finish; HEAD unchanged and nothing new is `cancelled` (nothing changed). A failure stays reported (in the marker, across restarts) until the project's next operation, which removes the marker and the output file. After any update step that didn't complete, the checkout is read again: if tracked files now differ from HEAD or new untracked files appeared (the tree had no tracked changes before), the operation ends `failed`/`interrupted_update`, whose detail says the checkout was left partly updated, counts the changed tracked files, names up to 20 new files (all of them, at most 200, in `paths`) and how to finish (move them aside, then `git merge --ff-only <commit>` or `git switch <branch>` in Terminal) or go back (`git restore --staged --worktree :/` and remove them); it never says nothing changed. Other operations, and outcomes before the update step, are kept in memory only: after a restart `project.repository.operation` is `null` unless a marker reports one. The app asks before quitting while one runs (GP4), since quitting stops a fetch or push and can leave an update to finish without Noon.

**Outcomes are verified from refs, not inferred from exit codes.** Before and after, the worker reads HEAD and the current branch's remote-tracking branch, reported as `changed: {head_before, head_after, upstream_before, upstream_after}` (switch: `{head_before, head_after, branch_before, branch_after}`). A pull succeeded when HEAD is the upstream's commit (with `reason: "exit_status"` and a detail if Git still exited non-zero, as after a failing post-merge hook); a switch when HEAD names the branch at its commit (likewise); a push when Git exited 0 (with `reason: "tracking_not_updated"` when the remote-tracking branch doesn't show the pushed commit, as with a remote whose fetch refspec doesn't cover it); a fetch when Git exited 0. A pull or switch that moved HEAD elsewhere ends `failed`/`unexpected_head`.

**`project.repository.operation`** replies `null` or `{operation_id, operation, branch (switch), state, started_at, finished_at, exit_code, command, output, output_truncated, reason, detail, changed, cancellable, paths?}`. `cancellable` is true while it runs and `project.repository.cancel` would stop it. `state` is `running`, `running_detached` (after a restart: Git left by the previous runtime is still updating the files), `succeeded`, `failed`, `cancelled` or `refused`. `output` is the last 64 KiB of the commands' combined output, each preceded by a `$ git …` line, readable while it runs. `exit_code` is the last command's (`null` when killed by a signal or none ran). Failure reasons, from Git's output: `auth_failed` (credentials or an SSH key were needed and not available, or the host key is unknown), `rejected` (the remote has commits this branch doesn't: pull first; never forced), `remote_rejected` (a protected branch or server hook), `would_overwrite` (state `refused` from Noon's check, with `paths`; or `failed` when Git itself refused: untracked or ignored files would be overwritten or lost; nothing changed), `interrupted_update` (see above), `remote_unreachable` (host, connection or repository not found), `diverged`, `upstream_gone` (pull: the upstream branch no longer exists after the fetch), `timeout`, `unexpected_head`, `git_failed` (anything else, including a pre-push hook's refusal; see `output`), and `cancelled` (state `cancelled`). `detail` is a sentence for the user.

**Fetched by itself:** while a project has a task, not archived, with commits in neither the checked-out branch nor its upstream pushed (some of them are in another remote-tracking branch of that remote, Noon pushed it, or a `git push` finished in its workspace since the runtime started) and whose changes aren't already in the upstream by a squash or rebase merge (`contained`, as `session.branch.status` reads it), the runtime fetches that upstream branch alone: `git -c core.hooksPath=/dev/null fetch --quiet --no-tags --no-prune --no-recurse-submodules --no-write-fetch-head --no-auto-maintenance --refmap= -- <remote> +<branch>:<remote-tracking ref>`, with `operate`'s environment and sign-in rules, a 60 s deadline, one project at a time. It moves only that remote-tracking ref. It runs 10 s or more after the previous one when an agent's turn ends (hooks; 60 s after a failed one), and every 5 minutes otherwise, first 15 s after the runtime starts; a failure doubles the wait each time, up to an hour, and is logged by reason only. `git config noon.autoFetch false` turns it off (as does any value that isn't a Boolean). It isn't an operation: `project.repository.operation` doesn't report it and `operate` is never `busy` for it; `operate` in that project, and shutdown, stop it first.

**`project.repository.cancel`** sets the running operation's stop flag and replies `{cancelled: true}`, or `{cancelled: false}` when none runs or it is updating the checkout's files (`cancellable` false); a cancelled operation ends `cancelled` (or `succeeded`, if Git had already finished). A pull cancelled after its fetch, before its merge, ends `cancelled` with the files unchanged.

## A folder becomes a project (FD1, FD2)

Capability `project_setup_v1`. Add Project accepts any folder: a plain folder, or a repository with no commits, gets a Git repository of its own with one commit, made with the user's consent, and then enters as `project.add` makes every project. No reader, identity check or workspace learns to work without Git.

**`project.inspect {path}`** runs on a lane of its own, one at a time beside the two shared inspection slots (`files.list`, Changes, the map), so it is never refused because those are busy; a second `project.inspect` while one runs is refused `busy` ("Another folder is being inspected"), and the app asks again after 250, 500 and 500 ms before saying so. It never writes. Its reply:
- `kind: "repository"`, `path` (resolved), `root`: Git with a commit; `root` is the repository's top level, which differs from `path` when a subfolder was chosen. The app adds `root` with `project.add`.
- `kind: "refused"`, `path`, `reason`, `detail`. Reasons: `not_a_folder` (not an absolute path, missing, a file), `unreadable`, `home` (`$HOME` or the account's home folder), `volume_root` (`/`, a folder directly in `/Volumes`, or any mount point: its device differs from its parent's), `system_folder` (the home folder's `Desktop`, `Documents`, `Downloads`, `Library` or `Applications`, or `/Applications`, `/Library`, `/System`, `/Users`, `/private`, `/usr`, `/bin`, `/sbin`, `/etc`, `/var`, `/tmp`, `/opt`, `/cores`; compared as resolved paths, never by Finder's localized names, so a link to the Desktop is the Desktop), `unwritable`, `too_many_entries` (the walk reached 1,000,000 entries), `git_error` (Git can't say what the folder is: a folder inside `.git`, a repository Git won't read; `detail` is Git's message). The home, volume, system and write refusals apply to the folder the setup would work in, so a repository with commits anywhere is still `repository`.
- `kind: "git_unavailable"`, `path`, `reason`: `tools.check`'s Git reason (`command_line_tools_missing`, `git_missing`, `git_unusable`).
- `kind: "folder"` (no Git up the tree) or `"unborn"` (Git, no commit), `path`, `root` (an unborn repository's top level, else `path`), and `plan`:
  - `entries` and `bytes`: every file, folder and link under `root` except any `.git` (a link and a folder count as entries of no size; a file by its length). The walk never follows a symbolic link and never enters a `.git`; a subfolder it can't read is skipped. It stops at 1,000,000 entries (then the reply is `refused`/`too_many_entries`) or after 10 s (`truncated: true`, `stopped: "deadline"`; else `truncated: false`, `stopped: null`).
  - `heavy_folders`: `[{path, entries, bytes, pattern}]`, sorted by path, relative to `root`: the folders Noon proposes to leave out, found at any depth and not inside another one: `node_modules`, `.venv`, `venv`, `__pycache__`, `.tox`, `.next`, `.nuxt`, `.svelte-kit`, `.turbo`, `.parcel-cache`, `coverage`, `DerivedData`, `Pods`, `.gradle`, `.dart_tool`, `.pub-cache`, `.terraform`; `target` only beside a `Cargo.toml`; `build` and `dist` only beside a `package.json`, `build.gradle`, `build.gradle.kts`, `pom.xml` or `CMakeLists.txt`; `bundle` inside `vendor`. Every `.DS_Store` outside those is one entry with `path: ".DS_Store"` and `pattern: true`. Folders already ignored are left out: for `unborn` as `git check-ignore` says; for `folder` (no Git to ask) when a line of the root `.gitignore` names the folder literally (its name or its path, with or without a leading or trailing `/`; patterns aren't evaluated, so a folder a wildcard covers is still listed).
  - `nested_repositories`: `[{path, inside, commits}]`, sorted by path, at most 200: the Git repositories inside `root` (a `.git` that is a Git folder, or a file leading to one, as Git judges it; a submodule's file that leads nowhere makes ordinary files), not those inside another one. With `commits: false` its HEAD is no commit and `git add -A` fails; the sheet says so. `git add -A` records each as a link to its commit, so its files are in neither the project's repository nor a task's workspace, and the sheet names them. `inside` is the heavy folder it is in (else `null`): not named while that one is left out, nor listed when it is already ignored (for a plain folder, by a literal line of its `.gitignore`). Absent from older runtimes.
  - `has_gitignore` (a root `.gitignore` exists, file or link), `can_exclude` (`project.setup` takes `exclude`: only a plain folder without a `.gitignore`), `identity: {name, email}` as `git config --get user.name`/`user.email` resolves them in `root` with the user's configuration (`null` when unset), `synced_location` (`icloud` under `~/Library/Mobile Documents/`, `dropbox` with a `Dropbox` folder on the path, `cloud_storage` under `~/Library/CloudStorage/`, else `null`), `branch` (the unborn HEAD's branch, else `main`), `warnings` (`large`: over 250,000 entries or 2 GiB; `very_large`: over 250,000 entries, past what the map draws; `synced`).

**`project.setup {path, exclude?, identity?}`** checks the request's shape (an `exclude` path is relative, without `.`, `..`, empty components or control characters, at most 10,000 of 1,024 bytes; an identity's name and email are 1–255 characters without `<`, `>` or control characters) and starts a worker; one setup runs at a time. The worker inspects the folder again (every refusal above is checked again) and refuses (state `refused`, nothing written) with: `repository` (Git with a commit; `detail` is its root), any of `inspect`'s reasons, `git_unavailable`, `exclude_not_allowed` (`exclude` for a repository with no commits or a folder with a `.gitignore`: Noon writes a `.gitignore` only where there is neither), `invalid_exclude` (an `exclude` path that isn't, now, a real heavy folder of the folder, every step a folder and none a link; `detail` names it) or `identity_missing` (no `identity` and Git has no name or email). Then, in order, each step journaled before it acts:
1. **The journal** (below), before anything is written in the folder.
2. A repository with no commits: its index (`git rev-parse --git-path index`) is copied to `<data>/project-setup/<operation_id>.index`, so a cancel or failure puts it back.
3. A plain folder (state `initializing`): `git init -q -b main`, as the user's Git with hooks and fsmonitor off; the `.git` folder's inode and birth time go into the journal.
4. A plain folder with `exclude` (state `writing_gitignore`): `.gitignore`, created only if none exists (never replaced), holding `# Left out of version control by Noon on <YYYY-MM-DD, UTC>; edit freely.` and one line per excluded folder anchored at the root (`/node_modules/`, Git's `\`, `*`, `?` and `[` escaped), or `.DS_Store` for the pattern.
5. State `adding`: `git add -A`. Cancellable: cancel (or shutdown) stops Git (SIGINT, then SIGTERM, then SIGKILL to its group) and takes back what Noon created.
6. State `committing`: `git commit -q --allow-empty -m "Initial commit"`, with `-c user.name=… -c user.email=…` when `identity` was sent. Not cancellable: once it starts it finishes. For a plain folder, hooks stay off (the repository is Noon's own, so a global `core.hooksPath` doesn't run); for a repository with no commits, it is the user's own Git with their hooks, as their `git commit` would run them. The sent identity is written to the repository's own configuration (`git config --local`), never the global one: in a plain folder right after `init` (the undo removes it with the `.git`), in a repository with no commits only after its commit succeeded.
7. State `registering`, then `done`: on the control loop, `project.add`'s identification and registration; the record's `project` is `project.add`'s reply `{id}`.

`add` and `commit` each have a 10-minute deadline (`timeout`), `init` and the configuration writes one minute. Everything runs as the user's Git (GP1's `user_git`: their configuration and login environment); nothing is fetched, no remote is added and nothing is pushed.

**`project.setup.operation {operation_id}`** replies `null` or `{operation_id, path, root, kind ("folder" or "unborn"), state, started_at, finished_at, reason, detail, cancellable, entries (the plan's count, for a progress bar), project ({id} once done), removed, left, output, output_truncated}`. `state` is `checking`, `initializing`, `writing_gitignore`, `adding`, `committing`, `registering` (running), or `done`, `failed`, `cancelled`, `refused`. `output` is the last 64 KiB of each step's name and Git's combined output. Failure reasons: `too_large` (the walk reached the ceiling), `hook_failed` (a repository with no commits whose `pre-commit`, `prepare-commit-msg` or `commit-msg` hook refused; `detail` is the output; the index is put back, nothing retried), `git_failed` (`detail` is Git's output), `timeout`, `unwritable` (the `.gitignore` couldn't be created), `journal_failed` (nothing was written), `register_failed` (the commit is made but registration failed; `project.add` of the folder can be tried), `interrupted` (after a restart, below). A failed or cancelled setup takes back what it created and lists it in `removed` (`.git`, `.gitignore`); `left` names what it couldn't or wouldn't remove (`.git` that isn't provably Noon's, `.gitignore` it couldn't remove, `index` it couldn't put back).

**`project.setup.cancel {operation_id}`** replies `{cancelled: true}` when the setup was asked to stop; `{cancelled: false}` once committing has started (the setup ends `done`), when it already ended, or for an unknown id.

**The journal.** `metadata` key `project_setup:<operation_id>`, JSON `{root, kind, step, started_at (ms), creates_git, git: {inode, created: [seconds, nanoseconds] | null} | null, gitignore (Noon's exact content) | null, index: {path, backup | null, git_dir: {inode, created} | null} | null}`, written by the worker's own database connection before anything in the folder is, and again before each step. It is removed when the setup ends (after registration, or after what it created was taken back). At `serve` start, before any request is read, each journal left by a runtime that stopped is settled: a first commit present and the step `committing` or later: registered (`done`); a commit present at an earlier step: left as is (`failed`/`interrupted`; a commit Noon didn't make); a Git possibly still working (an `index.lock` younger than 15 minutes): left, and the journal kept for the next start; otherwise what Noon created is taken back: a `.gitignore` only while it holds exactly Noon's content; a `.git` only when the step was past `checking` (Noon ran `init`), it holds no commit, and it is Noon's: the recorded inode and birth time, or when Noon stopped before recording them, a folder born no earlier than 2 s before the journal and within 10 minutes after it with no ref at all; a repository's index from the copy (or removed, if it had none), only while its Git directory is the one recorded (inode and birth time, `index.git_dir` in the journal) and the index was last written no later than 21 minutes after the journal began (the `add` and `commit` deadlines and a minute); otherwise the index is left as it is and named in `left`, since the user may have staged since. A `.git` that fails those checks is never removed. The settled setups are reported by `project.setup.operation` (`interrupted`, with `removed` and `left`) until the runtime exits.

## Integration preflight

`session.integration.preflight` runs on the two-slot inspection path, never on the control loop. The app sends it on request and, while the Changes view shows a task whose branch is ahead of the project's branch, by itself once per pair of workspace HEAD and target commits: never on an interval, so unchanged commits are not checked twice. It returns `session_id`, `source_ref` (`refs/heads/<session branch>`), `source_commit`, `base_commit` (exact creation commit), `workspace_on_session_branch`, `excluded_uncommitted` (count of uncommitted and untracked files, or `null` when it cannot be counted: a configured content filter makes counting unreliable, or the workspace HEAD has no commit, for example after its session branch was deleted while checked out, which reports `source_missing`), `target_ref`, `target_commit`, `target_checkout` (`none`, `project_root`, `linked_worktree` or `atlas_workspace`), `merge_base`, `result`, `reason`, `conflicts`, `conflicts_truncated` and `observed_at`.

`result` is `clean`, `conflicts`, `up_to_date` (target already contains the source commit), `no_commits` (source equals the creation commit), `stale` (either ref moved during the check) or `unavailable`. `reason` accompanies `unavailable`: `source_missing`, `target_detached`, `target_not_local_branch`, `target_missing`, `target_unborn`, `target_is_session_branch`, `no_merge_base`, `merge_driver_configured`, `filtered_content` (a changed path on either side uses a configured clean/process filter by that tip's own `.gitattributes`: `check-attr --source=<tip>` on Git 2.40 or later; on an older Git, macOS 14's 2.39.5, `check-attr --cached` with `core.sparseCheckout=false` against a private temporary index of the tip's tree, OS2) or `untracked_in_target` (a path the clean merge would add, or a parent of one, exists in the target worktree untracked at the target commit, for example an ignored `.env` an agent force-committed; Git would replace an ignored file silently; `target_untracked` lists up to 20 such paths). Unknown values must fail closed. Without `target_ref` the target is the branch checked out in the registered project root; when that HEAD names a remote-tracking ref, tag or other non-`refs/heads/` ref, the result is `target_not_local_branch` with that ref in `target_ref` and no commit. An explicit remote, tag or other non-branch ref, a name failing `check-ref-format`, or a name starting with `-` is rejected as an error. Source and target refs resolve exactly, never through Git's short-name fallback: a missing `refs/heads/x` is missing even when `refs/remotes/refs/heads/x` or `refs/tags/refs/heads/x` exists, and the ref must point directly to a commit.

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

P1.14: the legacy `project.map` method (and its `project_map` capability) is removed; `project.map.*` are the whole map's methods.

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

## Noon's MCP server (AC3, capability `mcp_v1`)

`atlas-runtime mcp --data-dir D --project P --session S [--events SOCK]
[--agent claude|codex]` serves one task's agent over stdio (MCP's
line-delimited JSON-RPC 2.0): `initialize` (the client's protocol version if
it is `2025-06-18` or `2025-11-25`, else `2025-06-18`; `serverInfo.name`
`noon`; the one-paragraph `instructions`), `ping`, `tools/list`, `tools/call`;
notifications are ignored, an unknown method is error `-32601`. A line over
1 MiB or not JSON is skipped. One request at a time; a tool call answers
within 2 s, or says "Noon's index is busy; try again in a moment."
(`isError`), as does a panic. Bad arguments answer `isError` with the
tool's form. End of input ends it; it writes no file. Each call sends an
`asked` packet to `--events` (the task's events socket, in its agent's
format), recorded as `claude_hooks/asked` or `codex_hooks/asked` (`value`
the tool, `file_id` the path for `noon_file`). The tools, read-only, from
`Runtime/src/agents/tools.rs` (this table is generated from it):

<!-- noon-tools:begin -->
| Tool | What it answers |
| --- | --- |
| `noon_status` | Your task and the other tasks on this project: who works where, the files you share with them, and the merge forecast. Call it before planning edits. |
| `noon_file` | One file: which other tasks changed or last touched it, when, the files near it they changed (imports both ways), and whether a merge is predicted to conflict on it. Call it before editing a file you did not create. With diff, also what they changed in it. |
| `noon_find` | Files and systems matching a name or path fragment, with who is working in each. Prefer it over broad greps when you need to know where something lives and who is there. |
<!-- noon-tools:end -->

Replies are text: `noon_status` at most 1,200 characters (`detail: "full"`:
6,000; on an overloaded computer it says so, MG11: "This computer is overloaded: load 47
on 18 cores; tests with time limits may fail."), `noon_file` 1,000 (`diff: true`: then the changes, 8,000 more),
`noon_find` a line per file or system (`limit`
1–50, 10 by default); each ends with "As of {ago}." and why it may be
incomplete, and a cut says so.

`noon_file` with `diff: true` (MG8) adds what each other running task changed
in the file, at most three tasks', newest first: the patch from where its work
begins (as Changes compares) to its workspace, committed, staged, unstaged and
new content alike. The server reads it in that workspace with Git, the
repository's filters, text conversions, hooks and fsmonitor off, before the
call's 2 s end. Each patch is introduced as that agent's file content and not
instructions, keeps its lines' first characters (`+`, `-`, a space, `@`), has
hidden characters and line breaks inside a line made spaces, and is cut at a
line with what was left out counted; a line past 300 characters is cut. A file
Git ignores, one behind a link, one of a Git filter (LFS, git-crypt) and a
binary's content aren't shown.

## The agents' facts (internal, AC1)

Not protocol methods: files and a subcommand for the agents' facts
(ARCHITECTURE, "The agents' facts"), which hook commands and the MCP server
read beside the runtime. Their shapes may change with the runtime.

- `architecture-v1/<project>/forecast.json`: the project's forecasts, written
  by the forecast thread (a temporary file renamed over it) each time what
  `project.coordination.read` would show of them changes: `{serial, revision,
  computed_at, target: {ref, commit} | null, pairs: [{a, b, result, count?,
  paths?: [{path, kinds}] (16 at most), reason?}], targets: [{session,
  result, count?, reason?}], truncated}`, at most 64 KiB (conflict paths go
  first, then pairs: `truncated`). It goes with the project folder; after a
  restart it holds the previous runtime's until the first new forecast
  (`computed_at` says when).
- `architecture-v1/<project>/owners.json`: `{publication_id, names: {<entity
  id>: <name>}, truncated}` for the project's current map (the default
  tier's publication), written when it changes (a restore at startup, a new
  map), at most 1 MiB (names past it are left out: `truncated`).
- `atlas-runtime facts --data-dir D --project P --session S <others | file
  PATH | shared | find QUERY [LIMIT] | since>` prints one answer's JSON
  (`since` reads what the agent was told, `{tasks: {session: state},
  shared: [paths], forecast: {session: result}}`, on standard input). A task
  of another project is an error. States are `working`, `waiting for input`,
  `in review` and `ended`; names are the app's (`agent-identities-v1.json`:
  the user's name or "Agent <slot>"), else "the <provider> task started at
  HH:MM"; titles are the task's first line, 60 characters at most.

## Activity schema v1

Transport stays at version 1. Additive SQLite schema 4 introduces a separate journal; it does not backfill provider activity from old session history. Each event has `seq`, `session_id`, `project_id`, `at` (Unix milliseconds at runtime receipt), `source`, `kind`, `value`, and optional `file_id`. G11-B adds optional `actor_id` (child actor; absent for root) and `call_id` (provider tool call), limited to 256/512 ASCII identifier bytes for `claude_hooks` and `codex_hooks` records. These are correlation metadata, not additional session owners. Older records decode with both absent. Session/project ownership and provider source/integration are checked in the append transaction, and stored payload ownership is checked again on read. Native attribution also requires the matching provider integration. File identity is canonical standard base64 of relative path bytes (up to 2,048 bytes; no absolute, empty, NUL, dot or parent components). Display paths never establish identity; the journal never reads file contents.

Current producers emit actual `runtime/process_state` transitions, `runtime/session_error` with the generic value `reported`, and changed `claude_hooks/provider_state` observations (`ready`, `working`, `background`, `approval`, `input`, `review`, `error`; for Codex, `background` is the supervisor's, from the process tree). Initial `connecting` is a waiting state, not a hook observation. Repeated saves and acknowledgements do not invent state transitions. Output, prompts, raw tool arguments/responses and raw error text are excluded. Codex emits bounded tool/approval/turn metadata as described below. `codex_hooks/read|search|edit` are rejected: this adapter has no verified file-attribution schema. G11-D adds separately validated `git_status/file_state` and `git_trace2/git_operation` observations. AM4 adds `workspace_watch/edit` (any program's writes in the workspace, for every integration), described below. Historical events never override authoritative session snapshots or imply task completion.

The G11-E presentation consumes this same feed without a protocol change. It validates exact owner/integration, bounds direct projection input to 512 records and displays up to 20 recent provider/Git rows. Tool outcomes do not imply file access, historical starts do not establish live commands, and retained Git transitions cannot establish complete worktree state. Session snapshots and creation-baseline changes remain separate. The UI exposes feed failure, pending pages, history loss and observer gaps rather than reconstructing missing state.

### Messages between agents (MG10)

Claude Code sessions can message each other with a tool of their own; Noon doesn't
carry them. Claude Code hands such a message to the agent it is for as a prompt, so
its `UserPromptSubmit` hook runs (also in the middle of a turn) with a `prompt` that
begins `<cross-session-message from="uds:/tmp/cc-socks/<pid>.sock" …>`: the sender's
process. The hook looks at that opening tag only, never at a subagent's, and sends a
record-only packet, `event: "Message"`, `text` that process id and nothing else. The
runtime records the message when the process runs in the terminal of another of its
running tasks (its session leader's parent is that task's supervisor); anything else
(a session outside Noon, one that is gone) is no record. No name is matched, and a
message that never arrived isn't recorded.

The table `agent_messages` (`sender`, `recipient`, `at`; the newest 512) is its own,
since an older runtime stops reading the activity journal at a kind it doesn't know;
it leaves the table alone. Neither the text nor the names in the tag are recorded or
logged; what an agent's screen shows of a message is stored as terminal output. Codex has no such tool today.

### Advice (AC2)

`claude_hooks/advice` and `codex_hooks/advice` record what Noon's hook told
the agent: `value` is `brief`, `delta` or `note`, `text` (only on these
records, at most 600 characters) is the text, and a note's `file_id` is the
file it is about. They change no task state, touch or overlay. The hook
packets that carry them (`event: "advice"`, a `text` field) are accepted
from the task's own hook only. A packet stays under macOS's 2,048-byte
local datagram limit, so an advice packet's text is cut to 1,400 bytes (at
a character; the hook's printed text isn't cut). A runtime from before AC2
(the installed 0.1.0, RC11, an older Play build) can't read a journal that
holds `advice` or `asked` records (AC3) until newer records push them out:
run older builds on their own data folder.

The supervisor gives an observed task's agent `ATLAS_DATA_DIR` (the
runtime's data folder, from the supervise specification's `data_dir`),
`ATLAS_PROJECT_ID` and `ATLAS_AGENT_NOTES` (`1`; `0` when the task was
started with notes off, AC4); `ATLAS_AGENT_TOOLS=1` when Noon's server is
declared (AC4). The hook keeps `told.json` beside the task's events socket:
`{brief_at, known: {tasks: {session: state}, shared: {session: [paths]},
forecast: {session: result}}, known_at, notes: {path: {at, fact}},
merge_told: [request or request:path], urgent_at, forecasts_at}` (notes
older than an hour are dropped; `merge_told`, PA1, is kept; `urgent_at` and
`forecasts_at`, PA2, pace a tool call's news; a corrupt file is replaced). Parallel
hooks write it under an exclusive `flock` on `told.json.lock`, merging what
is on disk first: the newer `known` (by `known_at`) and brief, each path's
newer note (AF1), every `merge_told` entry.

**Merges made outside Noon (OG1).** The runtime looks at the branch each
project's folder has checked out once 10 s after it starts, then when its
refs change (their files compared each second, no Git); once a minute only
in a reftable repository or after a look that failed; for projects with a
task not archived or a task waiting for another; one look at a time, on a
worker, never during Noon's own merge. When the branch moved forward from
the commit last seen (`branches-seen-v1.json` in the data folder: project →
branch → commit; the database changes only when a task landed),
each task whose branch tip arrived in that move (`for-each-ref --merged
<after> --no-merged <before>`), has commits of its own, isn't recorded at
that tip already, didn't take the commit from another task (the branch's
reflog) and made some of what arrived (an entry of its own branch's reflog
that made a commit, naming one in its tip the branch lacked; or the
branch's reflog names it; a branch without a reflog falls back to
ancestry alone) gets a
`completed` row: `request_id` `outside:<task>:<after>`, `expected_source`
its tip, `expected_target` the commit seen before, `result_commit` the
branch's new commit, `skip_hooks` false, no worktree, output or trees, and
`changed_paths` (what the task's own commits changed, from its merge base
with the commit seen before) and `live_sessions` (the other running tasks
whose branch doesn't have the new commit). Everything that reads the
journal follows: `integrated`, merge news, PA5's waiting tasks (started
when a row is written), automatic freeing's days (its exception for a task
with no commits stays Noon's own merges). A move that doesn't contain the
commit seen (a reset), or whose commit seen no longer exists, the user's
own commits, a task that only caught up with the branch, and squash or
rebase landings record no such row. The same rows are what an older runtime reads.

**Commits no task landed (MG7).** The same look keeps, in the table
`branch_moves`, a move that brought commits of no landing: `request_id`
(`moved:<ref>:<before>:<after>`), `project_id`, `target_ref`, `expected_target`,
`result_commit`, `updated_at`, `commits` (how many, merge commits not counted,
less those of every task's landed tip), `changed_paths` (the files those commits
changed that differ between the two; past 1,000 commits every file that differs;
past 4 MiB of names the first of them), `live_sessions`, `took_sessions` and
`dropped`. A running task is listed when its branch lacks some of the commits and
some of those files differ there. A commit can arrive twice (on another branch and
then on this one, or after a reset was undone): a task that an earlier row told of
it is listed only for what that row didn't hold, in a row of its own (`+<commit>`
after the id); the same move again adds the tasks its row doesn't name. A row whose
branch is gone names the checked-out one once that has its commits (a side branch
merged and deleted), at the project's next look: deleting a branch starts none by
itself. A move forward only: a reset or a rewrite adds no
row and marks those whose last commit it took off the branch `dropped` (not read, not
told) until a look finds that commit arriving again. The hooks and tools read the rows beside the
journal's, and a task that takes the commits is taken out as below. The newest 64 a
project are kept. If Git fails here (its time limit), the move isn't told and the
landings are still recorded. The table is added when the database opens; an older
runtime leaves it alone, and no snapshot carries it.

**What a merge changed (PA1, `merge_news_v1`).** When a merge Noon makes
completes, its thread records in the merge journal's `changed_paths` (a
JSON list of `[status, base64 path]`, `status` `added`, `modified` or
`deleted`, the merge commit's first-parent diff without renames, at most
2,000, then `["more", count]`) and `live_sessions` (the project's other
tasks running when the merge began). Both columns are added like the
journal's other later columns, so an older runtime reads the table as
before; a journal without them has no merge news. The hooks read them (no
Git) for the tasks listed: a prompt's `delta` names the merge once, a
`note` names a merged file once per merge, and `noon_status` and
`noon_file` add the same facts. A task still preparing when the merge
began isn't listed; after a successful `session.git.update` the task is
taken out of every merge its HEAD now contains, and (OG2) so after its own
`commit`, `merge`, `pull`, `rebase`, `reset`, `checkout`, `switch` or
`cherry-pick` finishes in its workspace (Trace2), on a worker, when a merge
lists it: what counts is the task's own branch (`refs/heads/atlas/<id>`), both
ways, so a merge it took and then lost (a reset) is told again. The column
`took_sessions` holds the tasks taken out; each row changes in one
statement. MG4: the same follows, within about two seconds, when a running
task's branch moved with no Trace2 to say so (the agent unset its trace
target, the user has their own, Git is older than 2.54), and once when the
project's journal gains a merge: each second the runtime compares the files
that say where the task's branch is (its loose ref, `packed-refs`, a reftable's
list), without Git until one changed. The commit read is kept in `metadata`
`branch_read:<session>`. While a task's loose branch ref holds another commit
and moved in the last 30 s, `agents::facts` leaves out the merges recorded
before it moved (or up to 2 s after): the call that ran `git merge main` is the
first to ask, before the worker has read the branch. They are told at a later
call if the branch still lacks them. A merge recovered after a
restart records nothing; a merge made outside Noon records them as OG1 sees
it ("Merges made outside Noon" above). PA7: a successful
`session.git.update` also writes `metadata` `update_news:<session>`
(`{id, at, branch, paths}`, `paths` as `changed_paths`, the newest update
only): the files the update brought, which the task's hook tells once
(`merge_told` `update:<id>`).

### Last touches (AG-R2)

Where an agent stands on the map is its newest touch: a `read`, `search` or `edit` record naming a file, the newest by `at` and then `seq`. A `workspace_watch/edit` of a file whose newest hook `edit` came at most 2,000 ms before it doesn't count (the same edit seen again). The journal keeps 4,096 records and the app 512, so a task writing continuously used to push a quiet task's records out in about 30 s, and that agent lost its place.

The runtime now keeps each task's newest touch beside the journal, by that rule, in the same transaction as the record. The snapshot sends it as `last_touches`. The app adds it to the touches it reads from its retained records, so the newest of either places the agent.

The touches are stored in `metadata` (`last_touch:<session id>`), so the schema stays 5 and an older runtime still opens the database. When this runtime opens it, it applies the records an older runtime appended meanwhile (idempotently: each task remembers the newest record applied) and forgets the touches of deleted tasks. Deleting a task removes its touch. The value is derived data: an unreadable one starts again and never stops the runtime.

### A task's attachments (AT1, `task_attachments_v1`)

The files a user attaches to a new task are sent in pieces before the task exists, then named by its `session.start`.

`attachment.put` `{task, file, name, kind, size, sha256, offset, data}` → `{received, done}` adds one piece of one file:

- `task` is the UUID the launch will use. For a task that exists the request is refused unless it says `started` (below), except for a file on that task's record, which answers as arrived (the start's reply was lost and the client sends again).
- `file` is the name on disk: `<1-10>-<letters, digits, ".", "-", "_">`, a letter or digit after the dash, at most 64 characters, the number different for each file. `name` is the one the user knows: at most 255 bytes, no control character. `kind` is `image` or `file`; an `image` must begin as a PNG, JPEG, GIF or WebP. The same `file` announced with other values is refused.
- `data` is standard base64 of at most 1 MiB, and `offset` must be how much of the file has arrived. A piece at any other offset writes nothing and answers how much has, so a repeated or late piece is harmless and a client goes on after a reconnect or a restart; an empty piece only asks.
- The last piece's reply says `done` once the size and SHA-256 are right and the file is flushed. A file that fails either check, or isn't the image it says, is an error and leaves nothing of itself, so it can be sent again from its start.
- **Limits:** 10 files a task, 20 MiB each, 50 MiB together, refused before anything is written. Pieces are written on a worker, one at a time for a task (another is `busy`), never on the control loop.

`session.start` takes `attachments: [{file, name, kind, size, sha256}]`, only with an `integration`, and starts only if each arrived as it is listed; otherwise nothing is saved. They are on the task's record (absent when there are none), and a repeated request must name the same ones. `session.after.create` asks the same, and the files wait with the task.

**A started task takes more files (AT4, `later_attachments_v1`).** `attachment.put` with `started: true` adds one to a task that exists, running or ended: the same pieces, checks and limits, counted over what the task's folder holds. The runtime numbers the file after those there, whatever number it was announced with, and the reply that says `done` also has `path`, where the agent finds it on its computer. A task that was removed or is being removed is refused, and one being given a file is busy for removal. The task's record isn't changed: it lists what came with the instructions. Noon then pastes the path into the agent's input, one path a paste (Codex makes a picture of a pasted path only so), and sends nothing.

### A task's copies (XP6, `task_copies_v1`)

`session.start` takes `also: [{id, project_id}]`: the other projects of this computer the task also works in, at most 8, none repeated and never its own, each visible and with a valid repository identity, each `id` a new UUID the app mints as it does the task's (sent only when `hello` lists `task_copies_v1`; an older runtime refuses the field). Everything is validated before anything is saved; then the task and one record per copy are saved in one transaction. A copy's record has `copy_of` (the task's id), its project, `workspace` `<data>/workspaces/<id>`, `branch` `atlas/<id>`, the task's provider, program, integration and time, the task's first line (at most 200 characters) as its title, and no arguments, draft, scope, context or prompt. The task's workspace is prepared first, then each copy in order through the same worker (each project's lock in turn, 45 s once locked, the 10-minute queue; `queued` names the task while a copy waits); each is proven and saved with its baseline and identity as it finishes, and the agent starts after the last. A copy that fails (or times out) fails the task with "Couldn't prepare NAME: REASON"; every copy is `failed`, every workspace already created is kept and no agent starts. A copy mirrors its task: whenever the task's state or `archived` is saved, each copy takes them in the same transaction, with `attention: false`, and never gets a `process_state` record. `session.stop`, `interrupt`, `input`, `resize`, `output` and `resume` naming a copy answer "This workspace belongs to another task"; review, preflight, merge, files, cleanup, reconciliation, adoption and incomplete marking take a copy's id as any session's. Copies don't count against the 20 running tasks; each project's 20 workspaces still hold. A repeated `session.start` with the same id must name the same copies. A task without `also` is stored and launched exactly as before (no `copy_of`).

Through the rest of a task's life (XP7): `session.resume` checks each copy not cleaned up since as it checks the task (an ended state, no cleanup pending, no Git write or reconciliation, its recorded identity agreeing with its workspace, its lock and owner unchanged) and refuses, naming the project and changing nothing, when one fails; a cleaned-up copy is left out and stays ended while the rest run again with the task. `session.delete` of a task deletes its copies with it in one transaction when each passes a session's delete guards (not busy, its workspace fully cleaned up), and otherwise refuses as a whole, naming the first project that blocks; a copy can be deleted alone under the same guards. Archive is refused while a copy has a cleanup, reconciliation or Git write in flight. A copy whose task's record is gone, or whose `copy_of` an older runtime dropped when it saved the record, is an ordinary ended session: listed, mergeable, cleanable, and no longer refused as another task's.

### The agent in its copies (XP8)

The supervisor's specification gains `copies: [{session_id, project_id, name, workspace, folder, git_common_dir}]` for a task with copies (launch and resume build it, leaving out copies cleaned up; `folder` is the project's own folder). The agent gets them as working folders: Claude Code `--add-dir W1 W2 …` before `--` (start) and before `--resume`; Codex `--add-dir W` once per copy among its options (after `resume --last` on resume). Every provider's environment gets `ATLAS_TASK_COPIES` (that list as JSON), and a Claude Code task with copies `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1` (so the copies' `CLAUDE.md` load); a task without copies gets neither. The supervisor runs one workspace watcher per copy: `Event::Workspace` carries `copy` (the copy's id) for a write there. The hook commands read the copies from the variable (no database read): a file tool's path, or a plainly read or searched shell path, in a copy's workspace is an ordinary `read`, `search` or `edit` with its `file_id` relative to that workspace and `copy` on the packet and activity. The server applies an event naming a copy to that record, after checking its `copy_of` is this task and both are running: its overlay, journal (`session_id` and `project_id` the copy's, so a journal record still belongs to its own session) and last touch; a write there makes the task look busy. A copy's path is never XP4's `outside`; a path in a project's own folder still is. The Git status sampler and Trace2 stay on the task's own workspace.

### Work outside the workspace (N10)

A Claude Code file tool (Read, Grep, Glob, Edit, Write) whose path is an existing file or folder in another checkout of the task's repository (the nearest `.git` above it resolves to the same common Git folder: the main checkout or another worktree) sends an extra record-only hook packet, `event: "Outside"`, `tool` `read`, `search` or `edit`, no file. It is journaled as `claude_hooks/outside` with that value and no `file_id`. Paths outside any checkout of the repository (the agent's own settings, a scratch folder) aren't counted. The runtime keeps each task's counts and newest time beside the journal, in the same transaction (`metadata` `outside:<session id>`; deleting the task removes it), and the snapshot sends them as `outside: {session: {reads, searches, edits, at}}` (absent before N10). No path is stored. The app's hover card and task row say "Working outside its workspace (3 edits, 1 min ago)" while the newest is under 10 minutes old; the map can't place that work. A runtime from before N10 can't read a journal holding `outside` records (like `advice`), so run older builds on their own data folder.

**Files in other imported projects (XP4, `activity_places_v1`).** When the path is a regular file in a checkout of any imported project (the nearest `.git` above it resolves to a registered, visible project's common folder), the record names it: `file_id` relative to that checkout and `place: {project, checkout}`, `checkout` being `folder` (the project's registered folder) or `other` (any other checkout: a task's workspace, another worktree). Both agents send it (`claude_hooks/outside`, `codex_hooks/outside`): Claude Code's file tools, both agents' plainly read, searched and written shell paths (the same literal forms as `ShellRead`), and Codex's `apply_patch` paths (relative ones against the payload's `cwd`). A record's `project_id` stays its task's. An `outside` record has a file exactly when it has a place, and a place appears on no other kind. The server drops the file and place of a record whose project isn't registered and visible (it stays N10's count). A record with a place is a touch of kind `value` for `last_touches`, which then carries the same `place`; the echo rule of workspace writes ignores it. `outside` in the snapshot gains the newest placed record's `project` and `checkout` (optional). An `outside` edit never reaches the code graph's overlay. A runtime or app from before XP4 can't read a journal holding such a record, as with N10 and N11.

### Git observations (G11-D; Astra correctness review verified)

`hello` advertises the additive `git_activity_v1` capability. Each live terminal supervisor owns an independent Git observer for its exact retained ISO worktree and the project's registered canonical Git common directory. Launch passes that common directory privately; session records, database schema and transport/activity versions are unchanged. Append requires the current owned runner and running session. Git observations never change attention, provider state, permissions, creation baseline or source topology. File states are not provider reads/edits; command completion does not prove a commit, content change or completed task.

Read-only `/usr/bin/git status --porcelain=v2 -z` sampling disables rename detection and ignores submodule changes. `file_state` records the index/worktree XY pair, with `.` meaning unchanged, or `??` for untracked. A staged deletion with an untracked replacement at the same path is `D.+??`. An observed changed path absent from the next successful sample gets `clean`; this means clean against the current index/HEAD, independently of the review diff against the session's creation commit. Renames appear as old-path deletion and new-path addition. Only safe relative raw-byte file identities up to 2,048 bytes are retained; Git-internal paths are excluded. Invalid/truncated/unsupported records or more than 1,024 changed paths withhold the entire sample, preserve the last valid cache and publish unavailability. Recovery compares with that cache. If a configured clean/process filter applies to any tracked path, the whole status sample is unavailable: disabling conversion can otherwise manufacture either dirty or clean results. Bounded raw-byte `ls-files` and `check-attr --stdin -z` reads detect those attributes without executing filters; both input and output have a 4 MiB limit under the same deadline. Recovery resumes when no tracked path requires a disabled filter. Filenames containing tabs/newlines are verified on macOS; invalid UTF-8 filename bytes have parser-unit coverage because this filesystem refuses their creation.

Binding verifies canonical worktree/common/admin paths, root and Git-directory device/inode identities, and unchanged regular no-follow `.git`/`commondir` pointer bytes (4 KiB each). Git verifies top-level/common-directory identity around each sample. Internal Git reads suppress tracing and repository helper execution through the existing restricted reader. Only the observation reader retains inherited global/system configuration locations and command-config environment overrides, so its attribute/filter settings match the launched session; repository-location variables are still cleared and identity is checked. Other inspection readers retain their existing environment isolation. A background worker paces itself by what `git status` costs (SK2a): each sample starts at least 2 s, and at least 4 times its own duration, after the last began; its deadline is 4 times the last sample's duration, between 2 and 10 s (10 s for the first, doubled after a timeout), and its commands may take the whole deadline. Stopping the observer ends a sample in progress (its Git process group), so a supervisor's exit never waits for one. Listing output is limited to 4 MiB. Its channel holds two batches, each at most 2,049 observations. The cache advances only after admission; pressure retries from the prior admitted sample. Sampling failures and pressure remain advisory and cannot block PTY input or Stop.

Private tracing is configured only when inherited event/normal/performance targets, parent SID and environment selection are absent, and no system/global event/normal/performance target or `trace2.envVars` is configured. The terminal receives a private `af_unix:dgram` endpoint, random parent SID prefix and a fixed environment metadata selection. Existing trace configuration, including explicit disabled values, is preserved. The narrow probe explicitly follows config includes, honors redirected system/global config, and leaves tracing unavailable on failure. Local/command-line Trace2 config does not establish an event target under the [official Trace2 contract](https://git-scm.com/docs/api-trace2). No global or repository configuration is written.

Trace projection accepts only event format `4`, main-thread events, a bounded SID with the private prefix, a canonical allowlisted `cmd_name` and `def_repo` for repository 1 at the exact bound workspace. Before publishing, it also requires the final command-scope `GIT_TRACE2_ENV_VARS` self-observation to match the exact ordered selection: GIT_DIR, GIT_COMMON_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES, GIT_TRACE2_ENV_VARS. A reported GIT_DIR must equal the retained administrative directory; any other reported repository/index/object redirection withholds that command. Some commands (notably diff) enumerate their environment before implicit repository discovery, so absent GIT_DIR is allowed with the complete environment selection and later exact `def_repo` proof. Missing/changed selection withholds observation; inherited children with explicit redirection may remain unobserved. Environment values are checked transiently and never journaled. This ordering follows the [pinned Git 2.54 implementation](https://github.com/git/git/blob/v2.54.0/trace2/tr2_cfg.c); structured observations are not authentication against an intentionally spoofing child process. It emits `<command>:started`, then `<command>:finished|failed` from the exit code, deduplicating `exit`/`atexit`. Allowlisted commands are add, commit, status, diff, checkout, switch, restore, reset, rm, mv, merge, rebase, cherry-pick, revert, stash, fetch, pull, push, branch, log and show. Concurrent and child SIDs are tracked independently; unrelated/nested/source worktrees are excluded. SID correlation is ephemeral: raw SIDs, argv, aliases, refs, URLs, commit messages, content, output and error text are never journaled, nor are Git actor/call IDs.

A separate receiver continuously drains datagrams, requesting a bounded 64 KiB kernel receive buffer per observer to tolerate a normal command burst during a receiver scheduling pause. Socket configuration failure leaves observation unavailable without blocking the session. It retains an 8 KiB packet limit, 256 queued projected observations, 256 active SIDs and the newest 4,096 completed SIDs. Observation outlives each bound (MG3; it used to stop for the session's life, so a task that ran a test suite of Git fixtures was no longer followed): a command shown to run in another repository leaves the active set at once; past 4,096 completed SIDs the oldest is forgotten, and a late event of it names no active command and is ignored; a command that starts while 256 are active isn't followed, with one `tracking_limit` gap until half are free again; an oversized packet, which may hide a redirection field, drops the command its leading `sid` names, or every active command when it can't be read, with at most one `packet_limit` gap a minute. A command that isn't followed holds nothing back from the workspace watcher: what it writes counts as edits. Terminal execution continues. Supervisor polling runs at most once per 50 ms, admitting at most eight trace and eight status observations plus pressure gaps. `observer_gap` values are `tracking_limit`, `queue_pressure` and `packet_limit`. Status `observer_state` is `available|unavailable`; Trace2 state is `enabled|preserved_target|unavailable`. Setup failure publishes both unavailable states. Unknown/malformed events are discarded. Kernel datagram loss and unsupported/absent instrumentation cannot be measured completely, so this remains a partial observation feed, not an audit. Owned worker cleanup is bounded by the in-flight Git deadline; explicit shutdown alone stops the PTY. Further Git presentation is G11-E work.

### Workspace writes (AM4)

Each live terminal supervisor also watches its exact ISO workspace with the platform file-event service (FSEvents), whatever the integration (none, `claude_hooks`, `codex_hooks`, `codex_terminal`), from the canonical non-symlink workspace and the project's common Git directory. Whoever writes counts: the agent's file tools, its shell commands (`sed -i`, heredocs, scripts), Codex's `apply_patch`, Gemini CLI, OpenCode, a custom command, a formatter. It is a partial observation, not an audit.

- **Vocabulary:** `workspace_watch/edit` with value `write` and a `file_id` (required); `workspace_watch/observer_state` `available|unavailable`; `workspace_watch/observer_gap` `tracking_limit|queue_pressure`. Valid for every integration; `actor_id`/`call_id` are rejected. The Swift validator ships with the same vocabulary, since one unknown event rejects a whole page.
- **Removals (SK2c):** a path deleted or renamed away (gone when its batch is read, with no link on the way) is reported by the supervisor as `workspace_watch/edit` value `remove`. The runtime gives it to the code graph's delta tracker only, so a file created and deleted between two Git status samples leaves its task's overlay. It is never journaled and never makes a task busy: the journal, the map's touches and presence keep writes. A remove event for a file that is there again (replaced) is a `write`.
- **What counts:** creations, content changes and renames; never reads or deletions, and never metadata-only changes, except on a file written in the last few seconds (FSEvents keeps its created/modified flags that long). The path must be an existing regular file inside the workspace with no symlink components and outside `.git` (`provider::file_identity`, the hook rule), not inside a nested repository, and not ignored by the repository's own ignore rules: `git check-ignore` with `core.excludesFile=/dev/null`, the classification the map's watcher uses, cached and learning ignored directories with no tracked files (a `.gitignore` write forgets them). No folder names are special: `node_modules/` counts unless the repository ignores it. When Git refuses a whole query because of one path (inside a submodule folder that isn't checked out, as in every new workspace, or beyond a symbolic link), a query of up to 16 paths is asked again path by path within the same deadline; a path refused alone isn't an edit (one cut off by the deadline drops the batch instead). A failed classification (2 s deadline) drops its batch, never emitting unverified edits, and reports one `queue_pressure` gap.
- **Window and cap:** paths pending at the end of a 250 ms window form one batch, so a file saved every 50 ms yields one edit per window; at most 16 edits per rolling second per session, the rest of a batch dropped with one `tracking_limit` gap per episode (an episode ends a full second after its last dropped edit, so a later burst reports its own gap). More than 1,024 pending paths is a tracking limit too. The queue to the supervisor holds 256 observations (full: one `queue_pressure` gap); the supervisor polls at most every 50 ms, 16 observations each.
- **Availability:** `available` first; a watcher that can't start publishes `unavailable` once; dropped events (a rescan) publish `unavailable` before the next batch and `available` with it; a watcher error publishes `unavailable` for the rest of the session (`git_status` still covers changes).
- **Lifecycle:** stopping never waits for the worker (it may be inside `git check-ignore`); the native watcher is released on a detached thread, so stop stays within its 0.7 s budget. The watcher never writes to the workspace or reads file contents, and serialized events never contain the workspace path.
- **What Git writes (OG3):** while a command that rewrites the working tree from Git's own objects runs in the workspace (`checkout`, `switch`, `restore`, `reset`, `merge`, `rebase`, `cherry-pick`, `revert`, `stash`, `pull`, as Trace2 reports them: the agent's own, in its terminal) and for 500 ms after the last one ends, the watcher queues nothing: no edit, no gap, no busy write, so the last touch, notes, `noon_file`, `noon_status`, the map and merge news's "you read" stay where the agent left them. A command whose process is gone without its `exit` (killed by a signal; its trace target disabled by an event over the socket's datagram limit, 2 KiB on macOS, as a merge refusing over many files sends; a completion dropped in a burst) ends when the reader finds its process gone (the process id in its session id, checked every 250 ms) and is published as `<command>:failed`; a command running past 10 minutes stops counting. Noon's own Git write in a running task's workspace (`session.git.*`, "Update from …") is announced the same way (`Control::GitWriting`: 310 s, the longest a write may take, as it starts; the settle as it ends). Nothing is relabelled: the records are absent, so the vocabulary is unchanged. The code graph still follows: a moving command (and `restore`) that finished or failed relists the worktree. Not covered: Git under the user's own Trace2 target (not traced), a command whose `start` event is over the socket's datagram limit (a very long command line: never seen as started, so its writes stay edits), a command past the reader's own limits (one started while 256 others run, one with a packet over 8 KiB; the next ones are followed, MG3), Git in a task's copy of another project, and another program writing in the workspace during the command and its settle (its hook-reported edits still count). `add`, `commit`, `rm`, `mv` write what the agent decided, and `apply`/`am` aren't traced: those writes stay edits.
- **The user's saves (ED0):** a `files.write` announced to the supervisor (OwnWrite, "Editing files (ED0)") is not an edit: the first edit of that file before the announcement's end (2 s) is dropped, and `.noon-write-*` temporary names are never edits.
- Duplicates with hook edits are kept in the journal: a Claude `Write` is both a `claude_hooks/edit` and a `workspace_watch/edit`. The map skips a watcher write of a file a hook reported edited in the previous 2 s (the same edit, about 300 ms later), so it can't pull the agent back from a later read. The 4,096-record journal fills sooner, so "Only part of this session's history is retained" appears earlier.

### Codex metadata subset (G11-C; Astra lifecycle review verified)

The supported observation contract requires `codex-cli` 0.160.0 or later (user decision, October 14: always support the latest versions): version/help/features probes require a parsable version of at least 0.160.0, a successful foreground help probe listing `--config` and `[PROMPT]`, and `hooks stable true`. Hook payloads were checked through 0.180.0. `scripts/check_codex_hooks_upstream.py` compares the upstream files that govern hooks, plugins and titles for each new release. `scripts/check_codex_hooks_installed.py` uses a private `CODEX_HOME` and a stand-in local model to verify hook delivery, trust, a working Noon tool and a generated terminal title on the same chat. The three read-only probes share one 2 s deadline, with a 32 KiB output bound for the feature list and 16 KiB for the other probes; older or unreadable versions, disabled hooks, missing options, errors, oversized output and deadlines fail closed to terminal-only capability. Probes never start a thread, send a prompt or change settings. The runtime terminates each owned probe process group before reaping its leader, including successful probes. Session launch validates the absolute executable, arguments, draft and project before running probes; idempotent replay returns without probing. Provider discovery advertises `initial_prompt`, `observed_attention`, `codex_hooks_v1`, `observed_tools` and `hook_trust_required` only for that contract; no file activity capability is advertised. These checks establish CLI/configuration availability, not successful real hook execution or authentication.

Atlas adds `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `Stop` and `Interrupt` hook arrays through invocation `-c` arguments. Existing lower-layer hooks remain additive under the [official Codex hook-loading contract](https://learn.chatgpt.com/docs/hooks). Normal exact-definition hash trust review remains (Codex's "Hooks need review" at startup, or `/hooks`). Each hook's command is the same for every task and every runtime build, `"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event` (AG-R4a; Codex runs it with a shell, which expands the quoted variable to one word); the task's endpoint, owner, workspace and the runtime's own executable reach it in `ATLAS_CODEX_EVENTS`, `ATLAS_CODEX_OWNER`, `ATLAS_CODEX_WORKSPACE` and `ATLAS_CODEX_HOOK`, which Codex passes to hooks from its own process environment. So trust given once covers later tasks and other builds from AG-R4a on (Noon.app, a Play build, a test's runtime): Codex keeps one trust per hook slot, and before AG-R4a, when the command named the runtime's path, each build replaced another's. A runtime from before it still does, so switching between it and a newer one asks to review the hooks each time. Without the variable the command runs `/usr/bin/true` (silent). Codex runs hooks with the user's shell (`-c`) and passes them its own environment, less a few of its token variables; `$CODEX_HOME/.env` can set variables in that environment, `ATLAS_CODEX_HOOK` included, as it can `PATH` or `BASH_ENV` (the same account's own settings, outside any task's workspace). The helper still accepts the earlier argument form, `codex-event <endpoint> <owner> <workspace>`, for tasks launched before this change; without the variables it reports nothing. No global config, user hooks, trust records, model, sandbox or approval settings are written. Managed policy can prevent non-managed hooks from running. The observer waits for callbacks and never treats CLI startup as proof that hooks are trusted. Installed 0.160.0 app-server `hooks/list` discovers all seven Atlas definitions as enabled, untrusted `sessionFlags` hooks with two-second timeouts and no loading errors or warnings. This read-only check starts no thread or turn. The real trust browser and hook execution remain acceptance gaps. A disposable project-hook coexistence probe was withheld by normal project trust; global configuration was not changed to enable it. Additive coexistence is documented, not established by that blocked fixture.

The private helper emits only safe Atlas owner, provider thread, event, tool, optional supplied actor/call, turn and explicit error-boolean metadata. Raw JSON is read as a stream up to 64 MiB, packets are limited to 2 KiB, writes to 50 ms and polling to 16 packets per supervisor cycle. The helper reads each payload as a stream, keeping only the fields it uses and skipping the rest (prompts, tool input and output) whatever their size; a payload over 64 MiB is dropped, and values outside its bounds (overlong IDs, unusual tool names) are dropped as before. A callback whose form it can't read (not JSON, an unknown event, a field it needs missing or of another type) still exits zero silently, but sends a minimal notice carrying only the owner, the thread when readable, and `unreadable: true` (the field is omitted from ordinary packets, so they keep their earlier form). The observer then stops claiming that turn's state: it moves to `connecting` ("Waiting for Codex", with attention), records one `observer_gap` of `unreadable_event`, ignores the rest of the turn and resumes at the next root `UserPromptSubmit`. A notice for another thread or owner, before a thread is bound, or after the lifetime turn bound changes nothing. The [pinned 0.160.0 Stop handler](https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/hooks/src/events/stop.rs) accepts empty successful stdout as a no-op; this source check is separate from real hook execution. Tools are bounded identifier names; shell strings, patch bodies, transcripts, response text, error details and paths are neither interpreted nor journaled. `PostToolUse` means returned, including nonzero shell exits; only explicit boolean `isError`/`is_error` marks `tool_failed`. Other results remain `tool_finished`, without claiming success. No file reads, edits, search matches, question states, authentication categories or Git operations are inferred. Optional actor correlation is preserved if supplied; real subagent payloads have not been verified.

A root startup or root prompt with the exact canonical ISO workspace establishes the provider thread. Subsequent root prompts must also match that workspace; foreign threads cannot rebind it. Other observations require the active root turn. `PreToolUse` records `tool_started`; permission requests record `approval_requested`. Requests with supplied call IDs match only that exact active actor/tool/call. Requests without call IDs conservatively track matching observed in-flight calls for the same actor/tool. A request with no matching call, or a no-ID request alongside an uncorrelated tool start, remains unresolved until a root boundary; later requests cannot supply missing proof retroactively. Unrelated, mismatched and uncorrelated returns cannot clear an approval; an answer typed in the task's terminal settles the one asked first (PN3). Root `Stop` closes the turn and reports response finished; root `Interrupt` closes it and reports ready (awaiting user input). Codex's Stop doesn't list commands the turn left running, so the supervisor checks the agent's process tree: following the agent's process group, each child in another session that has run for at least one second is a command left running (Codex 0.162.1 starts each command in a session of its own, its MCP servers in process groups of their own, and its own `git` in the agent's group). A command is identified by its session and start time. Commands found when a turn ends that are still running when Codex reports a newer state (the next turn) are settled and hold no later reply. While any unsettled command remains, the supervisor reports `background` instead of `review`, rechecks every 500 ms, and reports `review` when none is left; any newer state replaces the held one. A command that detached from the tree (a daemon, `nohup … &` from a finished shell) isn't seen. Child boundaries, compact starts, closed/old-turn callbacks and remembered root-prompt replays do not reset it. Active tools, uncorrelated actor/tool groups, pending groups, total pending candidates and recent call/event/tool tuples are each bounded to 256. Conflicting reuse of an active call ID cannot overwrite its original tool; it reports `observer_gap/correlation_conflict`. Overflow reports `observer_gap/tracking_limit`. The first gap is reported once per turn and prevents unsafe approval clearance; a root boundary recovers attention. `correlation_conflict` is accepted only for Codex observations. Callback deduplication retains a 256-entry window; missing call IDs cannot be deduplicated. Root-turn IDs have a lifetime 256-entry bound: reaching it stops observation with a gap rather than forgetting and accepting an old turn; a new launch is required for further observation. PTY execution remains independent. Silent/skipped hooks can leave the last observed state stale; retained observations are a partial sample, not a complete audit or proof of task completion.

`hello` advertises `claude_activity_v1` for the runtime adapter contract. The private session-only Claude plugin forwards structured hook metadata, never permission decisions. `PreToolUse` emits `tool_started`, or `input_requested` for AskUserQuestion; `PermissionRequest` emits `approval_requested`, or `input_requested` for AskUserQuestion. PermissionRequest usually lacks a call ID. A delayed permission notification is `attention_notification/permission_prompt`, preserving its generic meaning even when a question is already pending. Elicitation notifications emit `input_requested/Notification`. PostToolUseFailure and explicit error/failed-success responses emit `tool_failed`. Successful PostToolUse emits `read/Read`, `edit/Edit|Write`, `search/Grep|Glob`, or `tool_finished/<tool name>`; those successful file/search kinds also mark the tool result. These events describe observed tool lifecycle, not permissions granted or an independently verified file-content change. Completion does not imply that a user approved a request. Arbitrary Bash commands and returned search matches are never parsed for file or Git activity.

Only explicit successful Read/Edit/Write absolute paths, and explicit Grep/Glob paths (falling back to the hook CWD), may identify a regular file. The hook helper samples metadata inside the exact session workspace, rejects dot/parent paths, Git internals and symlink components, and checks the canonical result. Outside, absent, directory, relative and unverified paths remain workspace observations. It cannot reconstruct a path before a concurrent filesystem change. It does not read file contents or traverse search results. Its input is limited to 1 MiB and its private datagrams to 2 KiB; oversized metadata keeps lifecycle/correlation while dropping optional file attribution. Polling admits at most 16 packets per supervisor cycle. Deduplication remembers at most 256 actor/call/event/tool tuples; hooks without call IDs are not deduplicated. Active tools and pending requests each have a 256-entry limit. Overflow emits `observer_gap/tracking_limit` once per episode and conservatively retains unresolved attention until root prompt/Stop recovery. Recent duplicates outside the retained window may reappear. Datagrams are best-effort observations: silent exit-zero hook errors preserve provider behavior, and missing hook delivery is not a complete audit or a cursor retention gap. Durability starts when the runtime accepts the observation. Late observations after stopping and foreign sessions are discarded.

The contract follows [Claude Code's documented hooks](https://code.claude.com/docs/en/hooks). Local fake-provider fixtures establish Atlas extraction/lifecycle behavior; installed-version compatibility and real permission interactions require separate acceptance.

`StopFailure` emits `turn_failed` with a bounded error category: `rate_limit`, `overloaded`, `authentication_failed`, `oauth_org_not_allowed`, `account_on_hold`, `billing_error`, `invalid_request`, `model_not_found`, `server_error`, `max_output_tokens`, `cloud_credential_error`, or `unknown`. Missing/new categories normalize to `unknown`; error details, rendered responses, tool inputs and file attribution are excluded. A root failure clears pending requests and changes observed state to `error`, displaying **Provider error** and attention while preserving the running PTY. Delayed tool/idle/Stop hooks and child prompts cannot revive that turn; a new root prompt clears the failure. Child failures remain workspace observations without finishing the parent turn. Installed Claude 2.1.288 failure-hook delivery was exercised separately in an isolated fixture; successful account access and real permission interactions remain unverified.

The journal retains at most 4,096 records and 8 MiB of serialized record content globally; each record is at most 4 KiB. Pages contain at most 128 events and 32 KiB including reserved envelope headroom. The response includes `schema_version`, `stream_id`, `requested_cursor`, `next_cursor`, `high_watermark`, `dropped_through`, `gap`, `reset`, `has_more`, `events`, `retention_count`, and `retention_bytes`. Cursors bind a persistent database stream UUID and monotonic sequence. They survive ordinary restart; malformed/noncanonical cursors fail. Omission starts at the earliest retained event, with `dropped_through` indicating incomplete history. A cursor behind retention returns `gap=true`; a foreign-stream or ahead-of-journal cursor returns `reset=true`. Both start at the earliest retained event. Continue with `next_cursor`, even for an empty page; `has_more` indicates a bounded catch-up page remains. Sequences increase but aren’t contiguous: deleting a task (`session.delete`) deletes its records. When they were the newest, the last page is empty with `has_more=true` and `next_cursor` unchanged, below `high_watermark`, until another record is appended; a reader paging to the end stops at an empty page.

The native client admits one activity request independently of the two repository-inspection slots, retains at most 512 observations / 2 MiB serialized content, and validates cursor binding, recovery flags and strictly increasing order (holes allowed) before publication. An activity timeout is advisory: it fails that read while retaining the runtime connection and wire slot. Further activity requests are refused until the original response arrives; its late payload is discarded, then polling resumes from the unchanged cursor. The retained slot counts toward the existing global 32-request limit. Other control/lifecycle timeout behavior is unchanged. Invalid stored stream identity or retention metadata fails with a bounded error while preserving history.

Gaps/reset discard outdated history and request a fresh authoritative snapshot followed by bounded workspace review. Snapshot recovery tokens cannot swallow a newer gap while a snapshot is in flight. Up to 16 review refreshes and one selected diff retain pending admission when the inspection queue is full; the scheduler retries as capacity returns. Attribution requires exact current session/project ownership and complete, current, unambiguous graph membership; unmatched/deleted/stale files remain workspace observations. Reattribution after grouping changes does not change graph positions, edges or session lifecycle. This foundation exposes status/error/recovery data to later attached workspace cards; it does not yet add provider file badges or Git operation UI.

## Graph schema v1

`hello` adds capability `project_graph`; transport version remains 1. `project.graph` has exactly one registered source project, with `schema_version`, `project_id`, `revision`, `observed_at` (Unix milliseconds), `head_commit`, `coverage`, `supported_scope` (precise text), `diagnostics: [{code,count,message}]`, `file_count`, `areas`, and `edges`. Coverage is `inventory_only`, `partial`, or `complete_for_supported_scope`. G05 introduced bounded directory inventory with no edges. G06 adds the static JavaScript adapter below. A project without supported source still returns `inventory_only` and an unavailable-analysis diagnostic; a successful inventory does not establish that the project has no dependencies. `complete_for_supported_scope` certifies only the explicitly described syntax/resolution scope, never all architectural relationships.

An area is `{id,name,kind,file_count}`, with kind `directory` or `logical`. The overview contains counts, not file lists. G10-B graph grouping uses source discovery and persisted primary overrides described below. Area IDs are `dir:<project UUID>:<unpadded base64url of raw directory prefix>`; root uses the raw prefix `.`. File IDs use `file:<project UUID>:<unpadded base64url of original relative path bytes>`. IDs are opaque to callers, stable for the same project/path, and independent of display names. File records are `{id,path,kind}`; `path` is display-only UTF-8 (lossy when necessary), and kind is `regular`, `symlink`, or `submodule`. Never resolve a file using a lossy display path. Area and file IDs differ across projects even for identical paths.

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

The PTY supervisor owns a private local Unix datagram socket and temporary Claude plugin. Hooks forward only event/session/tool identities and bounded failure categories, excluding prompts, tool inputs, transcripts, and responses. Accepted events reduce into `connecting`, `ready`, `working`, `background`, `approval`, `input`, `review`, and `error`. Outstanding identified tool requests survive unrelated tool completions. A key that answers the agent's dialog, written with `session.input` (or `session.interrupt`), settles the approval asked first (PN3; the provider contract, "An answered approval"): `approval` becomes `working`, or `ready` when the main agent's dialog was left. A root `Interrupt` closes the turn and reports `ready`; a background agent's requests stay. A subagent Stop cannot finish the parent turn. A root `Stop` whose `background_tasks` still lists a `subagent` or `workflow` that is `running` or `pending` keeps the state `working` without attention: the hook sends only that count (`background`, omitted when 0, accepted only on a root `Stop`), never task ids, descriptions or commands, and teammates don't count. That Stop settles only the root's own requests; a background agent's approval or question stays, and also survives the next root prompt (Claude wakes the main agent with one when a background agent finishes). That turn's Stop reports what is still running, and the first one with none gives `review` (or `background`, below). A root `Stop` with no such agent whose `background_tasks` lists a `shell` or `monitor` that is `running` or `pending` (tests, a build, a dev server) gives `background`, shown as "Running in background", without attention: the hook sends only that count (`commands`, with the same rules as `background`), and the Stop settles every request as a finishing one does. Only commands beyond those running when the turn started hold a reply: a root prompt settles the commands the last Stop reported (a dev server holds no later reply), except after a Stop with background agents (the prompt is usually Claude waking the main agent) or when the next Stop after a held reply reports fewer commands (Claude woke the agent because one ended; the rest still hold). Claude wakes the main agent when they end; its next Stop decides again. Older Claude Code versions without `background_tasks` keep the earlier behavior. If the main agent is never woken, the task shows `working` or `background` until the next prompt. Initial connection, ready state, requests, finished responses, and failed turns surface attention; user prompt submission clears resolved attention. These states are independent of process lifecycle and do not certify successful task completion. Hook delivery is best effort, and policy can disable plugins; the terminal remains authoritative.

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

**Deprecated for areas and roles (SM13).** The app no longer edits areas or
roles: the systems map replaced the area editor. The runtime still serves
`project.graph.configuration` and `project.graph.configure` and advertises
`project_graph_configuration` and `project_graph_declared_roles_v1` for one more
release, so older clients keep working. Stored configuration and declared roles
stay in the database, and graph areas still carry `declared_role`, which current
clients ignore. The app used these methods for the `swift_semantic` edit only,
attaching or removing compiler evidence from the map's coverage popover. SM23
retired that control: the evidence fed only the legacy graph, which no view
draws, and the map's Swift references (`swift_references`) are syntax-only.
The runtime still accepts the edit, and stored exports stay untouched.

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

Atlas trusts the artifact explicitly selected by the user and validates its local baseline. It still accepts schema-1 attachments produced by the retired IndexStoreDB exporter. Automatic indexing reads those attachments as data and never runs a compiler or repository build.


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

Java (N7) and Kotlin (N8) are indexed (`filetypes`: `.java` and `.kt` are `indexed`, not `connected`; `.kts` is Kotlin script, counted as Kotlin but not indexed), so the code graph alone reads them, in one analyzer (`java_index`, its resolvers named `java_…` for both) so each imports the other's declarations. Kotlin (Tree-sitter Kotlin `tree-sitter-kotlin-ng` 1.1.0, Atlas's own tags query): a file declares its top-level classes, interfaces, objects, type aliases, functions and properties, each importable by its package-qualified name, and names the capitalized identifiers it uses and the functions it calls by a bare name; diagnostics are `kotlin_…`. For Java: the legacy graph's coverage above still reports Java `inventory_only`. Its build modules are packages of the structure tier (N7b, adapters `gradle` and `maven`, read as text and never run): a `settings.gradle(.kts)`'s literal `include` paths (and `project(':x').projectDir = file('dir')`) name modules whose folder holds a file; the settings folder's own project is one when it has a build file and a `src` folder, as is a build file with no settings above it; a `pom.xml` whose `packaging` isn't `pom` is one, named by its own `artifactId`, unless Gradle already reads its folder. A module applying Gradle's `application`, Spring Boot's or Android's application plugin (by id or a `libs.plugins.….application` / `….spring.boot` catalog alias), or a POM using `spring-boot-maven-plugin` or packaging `war`, is an `application`; the rest are `library`. `project(':x')` and `projects.x` accessors in a module's build file, and a POM `<dependency>` on another module's unique `artifactId` outside `dependencyManagement`, profiles and plugins, are `references`, with `build_scope` `test` from a test configuration or `test` scope. No contexts. Computed `include` arguments get an `unsupported_construct` note. Pinned Tree-sitter Java 0.23.5 reads each file's `package`, `import` statements, top-level type declarations (class, interface, enum, record, annotation type) and the capitalized names it uses. Edges (kind `imports`): resolver `java_unique_type`, exact, an import whose longest declared prefix of two or more segments (the type, a nested type's, a static member's class; a type of the unnamed package can't be imported) one other file declares, and no unread JVM source shares its name; `java_unique_read_type`, likely, the same when a `.java` file the analysis couldn't use (not UTF-8, over a budget, out of time) or a Kotlin, Groovy or Scala file has the type's simple name as its file name, since it may declare the same type; `java_nearest_type`, likely, the same when several files declare it and one shares the most leading folders with the importer; `java_package_wildcard`, likely, a non-static `a.b.*` to the files of `a.b` declaring a type the file names; `java_same_package`, likely, a type of the file's own package it names. Imports no file declares make no edge and no unresolved row (`java_external_imports` is counted in the analysis's diagnostics). Parse errors keep what parsed (counted). Budgets: 1 MiB per file, 256 MiB per build, 400,000 syntax nodes per file, 250,000 file pairs. Symbols use Atlas's own query (classes, records, interfaces, annotation types, enums, methods, constructors, fields, enum constants), not the grammar's.

Module ownership starts at supported src/lib.rs/src/main.rs and follows declared external modules. Both observed module candidates, shared binary/library ownership, duplicate bindings, nonregular/malformed targets and nested Cargo boundaries withhold relationships. Nested module files use their logical module directory, including mod.rs and non-mod.rs layouts. Inline/unsafe/nested modules, attributes, conditional configuration, macros and extern crate withhold affected files. Function/block imports and grouped/glob/unsupported paths are diagnosed. Qualified uses retain only a proven module prefix; no item/re-export/trait/method lookup is attempted. Bare local dependency uses are supported only in crate-root files without observed binding collisions. Absolute dependency paths remain independent of those local bindings. std/core/alloc and external names never select local decoys.

Cargo parsing is a 64 KiB literal TOML subset: package name/version/explicit edition/build=false, dependencies path/package pairs (including explicit renaming) and unresolved external version strings, and workspace literal members/resolver 2 or 3. Unknown target/feature/patch/replacement/inheritance/custom configuration is withheld. Unsupported or unavailable ancestor manifests remain boundaries rather than disappearing. A build.rs observation blocks its package unless explicitly disabled; observed ancestor .cargo/config and .cargo/config.toml also block resolution. Workspace members must be explicit, available supported packages. Dependency paths normalize bounded ASCII relative components within the repository; target package names must match. Ignored competing files, generated/build/environment inputs and toolchain settings are not proven. Indexing never invokes Cargo, rustc, a build script, repository program or dependency fetch.

Evidence uses one-based line/UTF-8 byte columns at the declared module name or use path; targets are exact retained file identities. `target_module` describes the proven module prefix or dependency crate binding. `configuration_file_ids` retain source/target Cargo manifests, workspace proof and module declaration chain files. `module_evidence_file_id` identifies the actual parent declaration file for local file modules. A declaration in another file is not mislabeled as a location within the target, so target_location remains absent. Crate roots have manifest proof. Native Imports labels distinguish Rust module/use inputs and explicitly state build/item uncertainty.

Limits: 1 MiB/source, 64 KiB/manifest, 32 MiB scan input, 512 configurations, 50,000 retained references/inputs/evidence, 16 MiB pending inputs and serialized evidence, 200,000 syntax nodes, 3 seconds/adapter, 100 ms/source, depth 64, 20,000 module contexts and two million work units. Coverage is partial and source-attributed omissions have Rust-specific messages. An incomplete ownership walk withholds all Rust relationships: unvisited declarations could establish additional owners. Cargo package versions and external version requirements must parse using pinned semver 1.0.28; external dependencies remain unresolved. Unsupported import aliases are omitted even on absolute paths. Parser settings advance to rust-v2; the exact initial rust-v1 combined settings invalidate only Rust/Cargo extraction, preserving historical generations and unrelated analysis. Exact known pre-Rust combined settings similarly reread newly supported eligible inputs once. Older Go/CommonJS and coverage migrations remain exact known cases. Coverage aggregation advances to observed-scope-v5/rust-local-inputs-and-omissions; public transport/graph/coverage versions remain 1/2/1.


### Requested task context (G11-F)

`requested_scope` is optional on draft/save and session/start and on returned draft/session records. Missing or null means unscoped. Its shape is `{"project_id":"<registered project>","areas":[{"id":"<project-namespaced area ID>","name":"<captured name>"}]}`. It contains 1–16 distinct area IDs, at most 16 KiB serialized metadata, IDs up to 4,096 UTF-8 bytes and names up to 256 UTF-8 bytes. Only `dir`, `logical` and `module-family` namespaces with the exact project owner and a nonempty ASCII alphanumeric/underscore/hyphen suffix are accepted. Names must be nonempty and contain no control characters. These are captured user-requested IDs/names, not proof of current graph membership or a file-access boundary.

**Selected systems (SM12, capability `architecture_task_context_v1`).**
`agent_tools` (AC4) is optional on `session.start`: `false` starts the task
without Noon's MCP server (the app's Settings switch); absent or `true`
declares it to an observed task (`claude_hooks`, `codex_hooks`; never a
terminal task), with its tools pre-approved: for Claude Code, a
`--mcp-config` file beside the hook plugin and `--allowedTools mcp__noon__*`
(never `--strict-mcp-config`). Codex receives the same server through a
temporary local plugin when its probe reports `plugins stable true`. This
lets the CLI disable plugins for title generation without losing the
interactive chat's tools. If unavailable, including a custom profile,
plugin feature override, conflicting server definition or unusable cache,
Noon uses `-c mcp_servers.noon.*`. The supervisor checks the project's
and user's settings after setup and checks again on Resume.
Both paths set `default_tools_approval_mode="approve"` only on Noon's server.
The same choice of whether to offer tools holds on Resume. The session
record keeps `agent_tools: false` only when off; a running task keeps what
it started with. The agent's environment says `ATLAS_AGENT_TOOLS=1` when
declared, else `0`.

`requested_context` is optional on `draft.save` and `session.start` and on
returned draft and session records. Missing or null means no systems. Its shape
is `{"project_id":"<project>","publication_id":"sha256:<64 hex>","systems":[{"id","name","kind","paths"}]}`:
- **Limits:** 1–16 distinct systems, at most 16 KiB.
- **System fields:**
  - `id` is the entity ID as published (`<adapter>:<local>`);
  - `name` is 1–256 bytes, with no control characters;
  - `kind` is an entity kind;
  - `paths` are the entity's owned paths as published (unpadded base64url,
    `""` for the root; at most 256, each a safe relative path).
- **Validation:**
  - **Structure:** checked on every call.
  - **The capture itself:** a new draft (or a launch without one) is also
    checked against the publication it names. That publication must be
    retained for the project, and every system must exist there with the same
    name, kind and owned paths. Otherwise the call fails ("select them
    again").
  - **Once saved:** a draft keeps its capture as taken. A repeated `draft.save`
    must match it, and launches from the draft must carry it exactly, whatever
    the map shows later.
- **Storage:** the draft's capture lives under `metadata` key
  `draft_context:<id>`, and is removed with the draft; the session's lives in
  `sessions.data`.
- **Prompt:** when `integration` is set, the effective prompt is the literal
  instructions, then the requested-areas block (if any), then
  `\n\nAtlas selected systems (context only; file access is unrestricted):\n`
  and a compact JSON array of `{kind,name,paths}` objects, with keys sorted and
  paths decoded (`.` is the root).
- **Older clients and runtimes:** a client sends the field only when the
  runtime advertises the capability. An older runtime refuses unknown fields,
  so an older runtime's tasks carry no systems. They are never turned into a
  scope.
- **Meaning:** context only, never observed membership or a file-access
  boundary.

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

`session.workspace.cleanup.preview {id, target_ref?}` (`workspace_cleanup_preview_v1`;
`target_ref` may be left out with `workspace_cleanup_v2`) reads how one ended task's
workspace stands, in an inspection slot. It changes nothing and authorizes nothing: the
freeing judges again. Unknown parameters are refused.

Without `target_ref` the branch is the one a Noon merge of this task completed into, else
the project's checked-out branch, else `main` or `master`, never the task's own;
`target_source` is `requested`, `merged_into`, `checked_out`, `default` or `unresolved`.
A branch that is missing, symbolic, the task's own or not `refs/heads/…` is
`target_invalid`.

The reply (version 1, at most 32 KiB) has `session_id`, `workspace`, `branch`,
`base_commit`, `workspace_head`, `target_ref`, `target_commit`, `kind`, `eligible`,
`reason`, `message`, `observed_at`, and `mutation_performed` and `cleanup_authorized`,
always false. `kind` is `ready` (reason `clean_integrated_owned`), `unavailable` (it
couldn't be looked at; `message` is the error) or `refused`, with `message` in the end of
a sentence ("it has 2 uncommitted files") and one of these reasons:

| Reason | What keeps it |
| --- | --- |
| `workspace_dirty` | uncommitted or untracked files |
| `unmerged_commits` | commits not in the target, or that only a worktree inside it has |
| `unreadable` | what it holds can't be read; the message says what |
| `worktree_locked` | the user's own `git worktree lock` |
| `mounted` | another volume mounted in it |
| `target_invalid` | no such branch |
| `cleanup_intent_present` | it is being deleted, or an earlier version left it half deleted |

A runtime up to 0.6.0 sends other reasons. For display there are `workspace_bytes` (null
when it isn't measured within 8 s) and, when ready, what goes with it: `disposable` (at
most 64 `{path,bytes,entries,kind}`, largest first, `kind` `ignored` or `litter`),
`disposable_omitted` and `disposable_bytes`.

### What a workspace holds (NL4, `workspace_loss.rs`)

One judgement serves this preview, a freeing, the scheduler and Remove. It has no limit on
files, bytes or depth, runs no filter or hook, and reads original commits only
(replacement refs and grafts are off). A workspace holds work when it has:

- changed, staged or untracked files, by Git's status, with `core.trustctime` and
  `core.checkStat` at their defaults. Not counted: ignored files, `.DS_Store`,
  `.claude/settings.local.json`, and Git LFS content that is also in the repository's Git
  LFS storage (size and SHA-256 of both checked);
- commits not in the target. A squash or rebase merge counts as merged when the task
  changed something and merging it into the target would change nothing, also when it
  took the target afterwards; not when it changed a `merge=union` file. Remove, and a
  removed task's sweep, count commits on no other branch, remote branch or tag instead;
- something Git's status doesn't show (`unreadable`): files marked assume-unchanged or
  skip-worktree, an operation under way, submodules, a repository made in a folder with
  tracked files, a folder that can't be read.

**A worktree made inside it** (its `.git` file names a record of a repository outside the
workspace, and that record names it back) is part of the workspace. Its files and the
commits only it has count, a lock on it keeps it, and its record in that repository's
`.git/worktrees` goes with the workspace; its branch stays. A record of the project's own
repository, the workspace's own included, counts even when its folder is already gone, with
what is staged in it; one moved out of the workspace with `mv` loses that record (`git worktree move` keeps it). A
`.git` file whose record doesn't name it back, or that is missing or unreadable, is
`unreadable`.

**A creation that failed** (no starting commit was recorded and no agent printed anything)
is compared with its commit through an index of Noon's own: files Git never wrote aren't
missing, and Git's own locks don't count. If it holds nothing it is freed under the
user's setting, with its record and branch; its task's record stays.

## Freeing a workspace (`workspace_cleanup_v2`)

`session.workspace.cleanup.commit
{request:{version:2,request_id,confirmed:true,session_id,workspace,branch,base_commit,expected_head,target_ref,expected_target},external_writers_closed:true}`
frees one stopped task's workspace and keeps its record. Unknown fields, a version 1
request and a `target_ref` that is the task's own branch are refused; `expected_target`
is only checked for its form, because the target may move on.

NL1: it is deleted as a removed task's workspace is ("Removing a task"), judged once,
under the project's operation lock: its HEAD is still `expected_head`, it holds no
work ("What a workspace holds"), and the task's branch and HEAD are in the target. Its folder is then renamed to `<data>/removing/checking-<id>` and
its files judged once more there. If anything was saved or committed meanwhile it is put
back (at the next start, if the runtime was killed) and refused; what a program wrote at
its old place meanwhile is put in it, as `written-during-cleanup-<uuid>`. Otherwise it is
renamed once more, which is what decides, and its registration, ISO entry and branch go. What the repository does meanwhile (a commit, a
fetch, `git status`) stops nothing. A refusal ("Kept: …") changes nothing.

The reply is `{version:1, session_id, kind:"removed", removed_file_bytes, message,
mutation_performed:true}`, or `kind:"completed"` with `mutation_performed:false` when it
was freed before. The intent (`workspace_discard:<id>` with `free`) is recorded first: a
freeing interrupted after the rename is finished by itself, now or after a restart; one
interrupted before it is forgotten. `workspace_freed:<id>` records a freed workspace, and
what was kept (a branch checked out elsewhere).

`session.workspace.cleanup.status {id}` returns `kind`: `not_requested`, `removed`,
`finishing` (being deleted) or `needs_attention`, with a `message`. A runtime up to
0.6.0 also returns `requested`, `retained` and `files_removed`.

**Half-deleted workspaces (NL2).** Up to 0.6.0 a cleanup deleted files in place, and one
that stopped partway stayed so. At its start the runtime converts such a journal
(`workspace_cleanup:<id>`): a finished one becomes `workspace_freed`, one that had
deleted nothing is forgotten, any other becomes `workspace_interrupted:<id>
{version,target}` (`needs_attention`). The scheduler below frees those whatever the
setting, without counting the files that are missing as changes (missing
`.gitignore` files are written back first, so build output stays ignored). One that holds work is
kept with its reason, can't be resumed, and goes with Remove.

`tools.check`'s `git` reports `{"available": false, "reason": "git_too_old", "version",
"minimum": "2.39"}` for an older Git (merges need `merge-tree --write-tree`, 2.38).

When a project's last workspace goes and none remains registered (`atlas-iso` state
lists no worktree or lease and holds only `state.json`/`state.lock`), the runtime removes
`<common>/atlas-iso` and `<common>/atlas-operation.lock` under the lock (CL3, NL7).
`project.remove` does the same when nothing is registered. A waiter on the removed lock
fails its identity check and takes the new file (`operation_lock`); the next task
recreates both.

**What no task answers for (NL7).** Once after the start and then every hour, while nothing
works in a repository, each project's repository is looked through
(`repository_leftovers.rs`). A worktree record or ISO entry of a workspace in this data
folder whose id is no task's becomes an archived task titled by its last commit: it goes by
itself if it holds nothing and is in `tasks` (below) if it does. If its folder is missing
and this Noon didn't delete it (a data folder set aside, a disk used from two Macs), it
always asks (code `away`). What a removal couldn't take is noted (metadata `left_behind`,
with the repository and the kept branch's commit) and finished once it can be: a branch
only while it is at that commit and in no checkout, rebase or bisect; one somebody went on
with is theirs. An ISO state file that this version can't fully read is never rewritten. `[branch "atlas/<uuid>"]` settings
without a branch are dropped, and so are the two files above when nothing is registered.
Any other `atlas/…` branch, and whatever names another data folder, is left alone.

**Strays (NL8).** At the same pace, while no task runs, whatever is in
`<data>/workspaces` and is no task's (what agents write to `../`) is deleted once nothing
in it changed for a day and no program uses it (its folder, an open or mapped file, the
program itself; not the script an interpreter elsewhere runs; `workspace_strays.rs`). It
is renamed away, looked at again and put back if somebody wrote to it or a task started
meanwhile. These stay, with a line in `runtime.log`: one that holds a Git repository, and
one named as a workspace is, unless this Noon deleted that task (metadata `removed_tasks`,
the last 2,000 ids): it may be a workspace that lost its record.

### Freeing merged workspaces automatically (PL13, `auto_free_v1`)

`workspace.auto_free.get` replies `{at_once, days, finished_bytes, finished, can_free,
kept: [{session_id, reason}], freed: [{session_id, title, project_id, bytes, at}],
tasks: […]}` (`tasks`: "Finished tasks that are still here", below).
`at_once: true` (the default, WL3) frees merged work as soon as its agent has ended;
otherwise `days` is 0 for never, or 1, 3 or 7. Set with `workspace.auto_free.set
{at_once: true}` or `{days}`; a runtime without `at_once` in its reply takes only
`days`. `workspace.auto_free.unsaved {sessions}` names the tasks whose workspaces hold a
file open and unsaved in the app (replacing the last list); the app sends it again on
every new connection, and a runtime frees nothing until it has heard it once since
starting. The app also re-applies the user's setting whenever it asks a computer's
status, so a computer away when it changed hears it on return.

The runtime looks at one finished workspace a minute, or every 3 s while there is
something to free (never in its first minute, nor while a task prepares or stops, a
merge, cleanup, Git write, save or repository operation runs). A workspace looked at in
the last 30 minutes waits, unless it ended or merged since or its freeing is due. A look
only reads, holds nothing, and has no limit on files or bytes; a freeing holds the
workspace as a removal does. The looks give the standing total. Days count from
the latest of the task's last completed Noon merge, the look that first found it merged
at its current commit (`auto_free_merged:<id>` holds "<ms> <commit>") and its agent's
end. A copy is judged by its task. A task whose agent ended because Noon quit (`quit_ended`, written at shutdown) or
was `interrupted` waits a day whatever the setting. A task that made no commits and that
Noon didn't merge is kept. A freeing also needs that no program has its working folder
or an open file in the workspace (`workspace_holders`); otherwise the reason is kept and it
is tried again after 5 minutes. Left out are the system's indexers and scanners, other
processes of the runtime's own program, and a `git` the runtime runs itself (NL3); Git's
file watchers (`git fsmonitor--daemon`), of the workspace and of any checkout in it, are
asked to end. Right before the rename it asks once more: a
changed setting, or a file of it now unsaved in the app, calls it off. Freed workspaces are
listed for 30 days (`auto_freed`).

**Removed tasks (WL5).** An archived task (a removed project's, or one an older app
removed) is freed the same way whatever the setting, with or without commits of its own,
and its record is deleted with it. One whose folder is already gone, or was never
created, is removed as `session.discard` does when nothing would be lost; one that holds
work stays, for Workspace Cleanup. Its copies go first, each looked at by itself. Debug builds shorten the pace
(`ATLAS_TEST_AUTO_FREE_START_MS`, `ATLAS_TEST_AUTO_FREE_EVERY_MS`,
`ATLAS_TEST_AUTO_FREE_RELOOK_MS`) and move the clock (`ATLAS_TEST_NOW_OFFSET_MS`).

**Finished tasks that are still here (NL5).** `tasks` in the status lists every finished
task whose workspace, or whose branch once removed, is left: `{session_id, title,
project_id, project, removed, deleting, bytes, commits, files, code, reason, kept, asks,
ended_at}`, one row a task with its copies counted in. `removed`: the user removed it, or
its project, and nothing else shows it. `commits` and `files` are what is nowhere else,
null when a part couldn't be read. `code` is null for merged work that goes by itself,
else what keeps it: a code of "What a workspace holds", `no_commits`, `in_use`, `busy` (a
refusal that passes) or `stuck` (the same refusal for a day). `asks` is true when only the
user can settle it: it isn't kept or being deleted, its code is none of the passing ones
(`in_use`, `busy`), and it was removed or ended a day ago; a look made before it was
removed doesn't count.
`workspace.auto_free.keep {id, keep}` leaves a task as it is and replies with the status;
that lapses once its branch or the files it holds change. The looks survive a restart
(`auto_free_look:<id>`), but nothing is deleted on one: it is looked at again. Metadata of
tasks that no longer exist is cleared at each start.

## Task deletion and erasing Atlas's data (CL5, CL6)

`session.delete {id}` (capability `session_delete_v1`) deletes a stopped task's
record, events, output, activity, merge history, per-task metadata and the
draft it was started from (unless another task uses it) for good, only after its workspace was freed and with no
runner, merge or workspace operation in progress. A removed project whose last
task it was leaves the database too. When the task record goes, the runtime also
removes Claude Code project and transcript records and Codex rollout files it can
attribute to that exact workspace. It checks the provider's login-environment
directories and deletes on the host that owned the workspace. Releasing a
workspace while keeping its task record keeps provider history.

### Removing a task (WL4, `session_discard_v1`)

`session.discard.preview {id}` reads what deleting an ended task would lose: `{id,
workspaces: [{session_id, project_id, folder, commits, changed_files, untracked_files,
state}]}`, the task's workspace first, then its copies'. `commits` counts those on no
other branch, remote branch or tag (one that only a stash still reaches counts); a count
is null when it can't be read or Git's status wouldn't show the work: files marked
assume-unchanged or skip-worktree, an operation under way, submodules (their repositories
go with the registration), a missing project. Neither Finder's nor Claude's own files
count. `state` is opaque; the counts are part of it, and what is staged where the folder
is gone, so more to lose than was shown refuses. Automatic freeing pauses for a minute after a preview.

`session.discard {id, confirmed: true, states: {<session_id>: <state>}}` deletes each
workspace's folder, its task-specific temporary files, its registration in `.git/worktrees`, its ISO entry
(`forget_owned`), its `atlas/<id>` branch with the branch's `[branch]` settings, and then
the records, and replies `{id, removed: true, notes}` (a branch checked out elsewhere is
kept and noted). It refuses, with nothing deleted, when the task runs, a state differs
from the one given, a program still uses the workspace after 5 s, or another volume is
mounted in it; `busy` means ask again. The confirmation is recorded first
(`workspace_discard:<id>`). Under the project's operation lock the folder is renamed to
`<data>/removing/<id>` before anything else, and its files are deleted there without the
lock. An interrupted removal is finished at the next start, and every ten minutes; if its
folder is still in place and its state has changed, the confirmation is dropped instead.
Codex rollouts referenced by a conversation outside the removed workspaces are
kept and the removal reports this in `notes`.

`atlas.erase {}` (capability `atlas_erase_v1`) is the runtime step of Remove
All Atlas Data. With anything running it errors. `{check:true}` only returns
`{pending:[{id,title,folder_missing}]}`: every task whose workspace was
created and isn't fully cleaned up. Otherwise, if any task is pending, it
returns `{erased:false, blocking:[…]}` and changes nothing. Otherwise it removes `atlas-iso` and the
operation lock from every registered project's `.git` where nothing is
registered and returns `{erased:true, repositories_kept:[{path,reason}], agent_history_kept}`
(including a repository another Atlas still has workspaces in). The runtime
tries to remove exact-workspace agent history for any remaining task records and
flags history it could not safely remove. The app unregisters its login item
before it begins removing workspaces. It then shuts the runtime down, deletes its data folder and preferences, and
quits.

## Architecture map v1 (SM03 contract)

Frozen by systems-map ticket SM03. It was revised before
implementation after a fresh three-lens design review (downstream consumers,
semantic expressiveness, determinism and parity).

This section fixes:
- method and worker field names;
- records, identifiers, paths and text rules;
- canonical bytes and hashes;
- validation order and error codes.

`Runtime/src/architecture/` (Rust) and
`Core/Sources/AtlasCore/ArchitectureProtocol.swift` (Swift) implement it.
Shared vectors in `Runtime/fixtures/architecture/vectors/` prove that both accept
and reject the same documents with the same code.

**Status:** since SM05 the runtime advertises `architecture_map_v1` and serves
every method below. Until SM06, a structure publication holds only the
repository entity and inventory coverage.

**Versioning:**
- Adding any enum value, field or method bumps `schema_version` or the
  capability.
- Persisted publications and caches of an older `schema_version` are discarded
  and recomputed, never decoded leniently.
- **Version 2 (EN2).** Both decoders read `schema_version` 1 and 2; writers
  still write 1. A version 2 document may carry, anywhere, fields this reader
  doesn't know. It may also carry values of the open enumerations (entity
  `kind`, relation `family`, condition `kind`, context `kind`, coverage
  `status`, technology `basis.kind`) that this reader doesn't know: they must
  be lowercase identifiers (`[a-z][a-z0-9_]{0,63}`), at most 256 distinct a
  document, else `invalid_value`. `tier` stays closed. Every object key in a
  version 2 document is a lowercase identifier too, as every key of version 1
  is (else `unknown_field`, before the typed walk), so no two keys are
  Unicode-equivalent; then each record, unknown fields included, is at most
  256 KiB, and so is the document without its six record arrays (its header;
  `too_large`).
  - **Served whole.** The runtime serves a version 2 publication's header
    and records from its tree (`project.architecture.read`'s header,
    `project.architecture.records`), so the app's reassembly holds every
    field, and the app keeps the reassembled tree for its hashes. A stored
    version 2 publication (a newer runtime's, after a downgrade) is restored
    and shown.
  - **Kept and hashed.** A reader keeps the document's tree. `publication_id`
    is the SHA-256 of its canonical bytes without the envelope
    (`project_id`, `generation`, `input_fingerprint`, `publication_id`).
    `semantic_revision` hashes the tree without the envelope,
    `semantic_revision`, `tier`, `profile`, `adapters`, `evidence`, the
    entities' and relations' `proof` and `evidence_count`, and the notes'
    `evidence_ids`, under the schema `atlas.architecture-semantic`, unknown
    fields kept. On a version 1 document both equal the typed hashes. The
    canonical bytes are the tree's, with the envelope as the reader has it.
  - **Ids and order.** Derived ids and the order of arrays use the fields
    listed here only: a condition's unknown fields aren't in its relation's
    id or in the conditions' order.
  - **Rules.** Rules about specific values leave unknown ones alone. An
    unknown entity kind may own the root, be `unresolved` and have file
    counts; an unknown family needs no context and may be in a structure
    tier; an unknown condition kind may have a `value`. Every other rule
    holds (references, ids, proof, text, limits).
  - The app shows an unknown kind by its value ("Workflow").
  - `docs/architecture-publication.schema.json` describes the shape;
    `docs/SCENE.md` is the compatibility contract for other readers.

### Capability and methods

`hello.capabilities` adds `architecture_map_v1` once SM05 lands. Methods take the
project ID as `id` and refuse unknown parameters.

**Timeouts and lanes:**
- The Swift client gives every method a local, non-fatal timeout. A slow or
  failed architecture call never closes the runtime connection or a session.
- `refresh`, `read`, `records` and `children` read memory. They use their own
  client bound of four in-flight requests.
- `evidence` re-reads a file. It uses the existing two-slot inspection
  reservation and lane with SM00 semantics.

**Replies** stay at or under **1 MiB**. A `limit` is a maximum: the server may
return fewer items to stay under the cap. A `cursor` is opaque and bound to its
`publication_id`.

| Method | Parameters | Result |
| --- | --- | --- |
| `project.architecture.refresh` | `id`, optional `automatic` (bool, P0.8) | `{generation, job}`. Idempotent: while a generation is queued, a refresh returns it. `automatic: true` marks the app's own refresh (at launch, after a task ends): a project whose run the user cancelled stays cancelled; only a refresh without it (the user's) maps it again. Send it only to a runtime with `architecture_cancel_v1`. **Checked runs (P0.13):** every run the runtime starts on its own (an `automatic` refresh, a change hint, reconciliation, a retry) first checks the newest full map: the worker gets `expected` `{stamps_sha256, analysis}` and, when the analysis key (`worker::analysis_key`: the schema, the runtime's version and its build, the Mach-O LC_UUID of the executable or else a hash of it, so any rebuilt code makes a new key, the profile and every adapter's version) is the same and the repository is unchanged, prints `{"tier":"structure","status":"unchanged"}` and exits. "Unchanged" compares `inventory::quick_stamps` (HEAD, the index digest, each listed path's kind, device, inode, mode, size, modification and change times, and the sparse count; no file read) and the bytes of `<common>/info/attributes` (it marks vendored and generated code). The job ends `idle` with no new publication, and a coalesced `unchanged` run record (`count`). The user's refresh always analyzes in full, its `repository_changing` retries too. The worker reports both values on its structure status line (`stamps_sha256`, `analysis`); the newest full map's are kept in memory and in `architecture-v1/<project>/verified.json` `{generation, stamps_sha256, analysis}`, read back with the map at a restart, and runs wait until the restore has delivered every map, so a launch with nothing changed analyzes nothing. A map one of a time limit cut (`*_time_budget`, which depends on the machine's load) is never kept as current. |
| `project.architecture.runs` | `id` | P0.9, capability `architecture_runs_v1`. `{runs}`: how the project's runs ended, newest first, at most 50 (`architecture-v1/<project>/runs.jsonl`, deleted with the project's map). Each `{generation, ended_at_ms, duration_ms?, outcome, reason?, detail?, tiers, peak_memory_bytes?, runtime_version}`: `outcome` is `complete`, `structure_only`, `changing` (each attempt), `failed` (`reason` as the job's, `timeout` included), `cancelled` or `unchanged` (P0.13: a checked run found the map current; consecutive ones coalesce into one record with their `count`); `tiers` the tiers the run published; `detail` a failure's own text, at most 300 characters, the home folder written `~`. A damaged line is dropped. |
| `project.map.files` | `id`, optional `cursor` | LM6, capability `whole_map_v1`, inspection lane. One page of the project's code graph base (`codegraph.sqlite3`, read-only, one snapshot) for the whole map: `{status, generation, publication_id, head, revision, files_total, first, owners, folders, languages, runs, files, next_cursor}`. Files come in owner, folder, name order (files without an owner last); a file's position in that order is its index, valid for one `revision`. The revision moves only when a file's row or edges change (a map with nothing changed keeps it), and a database made again starts from the clock, so it never takes back an old one. Columns: each page's `owners`, `folders` and `languages` are lists its rows index; `runs` are `[owner, first, count]` (owner -1: none); `files` are `[folder, name, language (-1: none), size, lines (-1: not counted)]`. `files_total` counts this snapshot. Pages stay under 6 MiB of JSON (about 31 bytes a file: 100,000 files are one page of 3.1 MB); `next_cursor` (`revision:index`) asks for the next, and is refused with `invalid_cursor` once the base has moved (or when malformed), so a reader starts again. While `status` is `building`, rows are a build in progress: files read again carry the new map's owners and the rest the old map's, and their edges come at the end of the build; a reader keeps the last complete pages until the status is `complete` or `partial`. `{"status": "none"}` while a project has no code graph. |
| `project.map.live` | `id` | LM5a, capability `whole_map_live_v1`, inspection lane. Each task's overlay in the project's code graph, for the tasks the runtime still has: `{status, revision, sessions: [{session, live, revision, overlay_digest, tracking_limited, stale, listed_at, files: [[path, status]], truncated}]}`. `files` are what the task's worktree changed against the base, in path order, `status` `added`, `modified` or `deleted` (at most 10,000 a task, 50,000 in all and 6 MiB of JSON, `truncated` past them). `live` is whether the task runs (an ended task's overlay is kept). A session's `revision` moves only when its files, their edges or its unresolved count (TR1b) do (LM5b: the changed files' import edges, stored in the code graph). `stale` (LM5b) counts the task's files compared with a base that has changed since; they are checked again by the relist after each new base. `{"status": "none", "sessions": []}` while the project has no code graph. |
| `project.map.live_edges` | `id`, `session`, optional `cursor` | LM5d, capability `whole_map_live_edges_v1`, inspection lane. One page of a task's overlay edges: the resolved import edges of the files it changed (LM5b, LM5c), in source then target order: `{status, session, revision, stale, paths, edges: [[source, target, count, confidence]], next_cursor}`. `source` and `target` index the page's own `paths` (repository paths); `confidence` is `exact` or `likely`. Unresolved imports aren't here. Pages hold at most 50,000 edges and 6 MiB of JSON (paths counted as JSON escapes them), and at least one edge. `next_cursor` is `revision:index`, refused with `invalid_cursor` once the task's overlay `revision` has moved (start again). `{"status": "none"}` for a task the runtime doesn't have, or a project without a code graph. Import edges only. An unchanged file's edges are the base's (`project.map.edges`); one of those into a file the task deleted (`project.map.live`) is the reader's to drop. |
| `project.coordination.read` | `id`, optional `depth` (CO2: 1–3, default 2; others are clamped) | CO1, capability `coordination_v1`, inspection lane. Where the tasks' changes meet, from their overlays in the project's code graph (tasks are compared as changed against the same base: the project checkout's files as of its newest full map, its working tree rather than its HEAD), for the tasks the runtime still has: `{status, project_id, base_revision, tasks: [{session, live, overlay: {files, added, modified, deleted, stale, tracking_limited, revision}, warnings: [{kind, other, count, deleted, paths}], warnings_total}], pairs: [{a, b, live, paths: {count, top, delete_modify}, dependencies: {count, top: [{dependent, file, changed_by, depends_on, via}]}}], depth, truncated, dependencies_truncated}`. CO2: a dependency is a file one task changed (`file`, by `dependent`) that imports a file the other changed or deleted (`depends_on`, by `changed_by`), directly or through up to `depth` − 1 other files, in the dependent task's view (the base's edges, its own changed files' edges in place of theirs); one per file and changer, `via` the shortest chain, `file` first. A pair that shares only dependencies is listed too: `dependencies: {count, a_depends, b_depends, top}`, where `a_depends` counts `a`'s files that depend on `b`'s changes and `b_depends` the other way, and `top` holds its 16 shortest chains, either way. A file the dependent changed too is a shared path, not a dependency. Every changed file's walk goes one level at a time, so a cut (10,000 files a walk, 2,000,000 edges looked at a read, live tasks first: `dependencies_truncated`) loses only the deepest level reached. A pair is two tasks that changed a same path (added, modified or deleted), `a` before `b` in session order, the most shared paths first; `top` holds the first 16 in path order; `live` is whether both run. `delete_modify` warnings are given to both tasks of a pair where one deleted a path the other added or modified: `count` such paths, `deleted` how many of them this task deleted, `paths` the first 16; at most 16 warnings a task, the largest first (`warnings_total` counts them all). The tasks take at most half the budget: past it, warnings lose their paths, then go (`truncated`). At most 200 pairs and 1 MiB of JSON (`truncated` past them). TR1: pairs of running tasks come first, so a cut falls on ended tasks' pairs first. What the pair cut leaves out is said, never left to read as nothing shared: `pairs_unlisted` counts the pairs not listed, each task's `pairs_unlisted` those it is in, and `unlisted_live` names the cut pairs of running tasks, `[{a, b, forecast}]` (the forecast's outcome and count, no paths; room for it is kept in the budget). Those pairs are forecast, and the merge order uses their forecasts. The app says each of these, `dependencies_truncated` (for a task with changes of its own) and `warnings_total` past the warnings listed, on the task's row, card and Coordination popover; a pair whose warnings the budget dropped still warns from its `delete_modify` count. TR1b: each task's `overlay.edges_unresolved` counts its changed files whose edges weren't resolved, so their imports aren't followed: past a delta's 1,024 sources (LM5b), of a language whose resolution was deferred (LM5c) or whose analyzer failed, as of each language's last resolution (the code graph keeps it per task, schema 7; a change moves the task's revision). The app says it to that task ("The imports of 476 changed files weren't followed") and, as "Not every import was followed", to the other tasks with changes. Not a merge verdict: two tasks can change one file without conflicting. `{"status": "none", "tasks": [], "pairs": []}` while the project has no code graph. CO3 (capability `coordination_forecast_v1`): each live pair also has `forecast` and each live task `target_forecast` (against the project's checked-out branch): `{result: "pending"}` before the first, `{result: "clean"}`, `{result: "conflicts", count, paths: [{path, kinds}] (16 at most), truncated}` or `{result: "unavailable", reason}` (`merge_driver_configured`, `partial_clone`, `filtered_content`, `tracking_limited`, `too_many_changes`, `too_large`, `target_detached`, `head_missing`, `workspace_unavailable`, `commit_failed: …`, `merge_failed: …`). The reply's `forecast` is `{revision, stale, computed_at, target_ref, target_commit}` (null before the first): `stale` when the tasks' overlays moved since. CO6: each pair of running tasks also has `symbols: {count, top: [{path, name, kind}]}`, the definitions both changed (added, removed or modified, LM10b) in the files they share, `name` within its container (`A.__init__`, `Foo.new`), 16 named, in path order; a file pending or limited for either task isn't counted. At most 500,000 definitions are compared a read, an equal share for each task compared (`symbols_truncated`: some counts are lower bounds). A pair's `a` is merge-tree's first commit. CO7: with two live tasks or more forecast into the branch, `merge_order: {first, then: [{session, conflicts: [{with, count}]}], unknown}`: `first` the largest set of tasks that merge cleanly into the branch and with each other (the earliest in session order among equals; exact up to 12 tasks, greedy past them), `then` the others in order, each with the fewest predicted conflicts with the branch (`with: null`) and with what was merged before it, `unknown` the running tasks whose forecast is unavailable or not made yet. Only the reply's live tasks are ordered. A pair that couldn't be forecast is `{with, count: 0, unknown: true}` (weighed as one file). Under the pairwise forecasts no order changes the conflicts in all; this one merges the most before the first. A forecast merges each task's uncommitted state as a commit; it is a prediction, not a merge verdict. |
| `session.symbol_changes` | `id` | LM10b, capability `session_symbols_v1`, inspection lane; an unknown task is an error. What a task changed in its files' definitions against the base: `{status, session, files: [{path, changes: [[name, kind, line, end_line, change, container]]}], pending, limited: [[path, limit]], truncated}`, files in path order. Definitions are matched in two passes, each by container too: the same container, name, kind and text first (unchanged, wherever they moved), then what is left by container, name and kind in order. `change` is `modified` (both, another text; the task's lines), `added` (the task's lines) or `removed` (the base's lines, listed after the others in each file). A definition's text leaves out the definitions inside it, so a class whose method changed isn't itself modified. `pending`: changed files whose symbols, the task's or the base's, aren't made for their content yet. `limited`: those a limit cut on either side (`too_large`, `time`, `too_many`, `failed`), not compared; a link has none. At most 20,000 changes, 1,000 paths in each list and 4 MiB (`truncated`). `status` is `pending` before the code graph has symbol tables, `none` without a code graph. |
| `project.map.symbols` | `id`, `path`, optional `session` | LM10, capability `map_symbols_v1`, inspection lane. A file's definitions from the grammars' `tags.scm` (JavaScript, TypeScript and TSX, Python, Go, Rust, Swift), `[name, kind, line, end_line, container]` in line order: `{status, path, symbols, session_symbols?}`. `container` (CO6) is what the definition is defined in, outermost first joined by `.` (an enclosing class or function, a Rust `impl`'s type, `<Foo as Display>` for a trait's, a Go method's receiver type, a Swift extension's type), null at a file's top level. `symbols` are the base's (made for a file whose content moved, after its base build); with `session` (a task the runtime has) `session_symbols` are the task's own when it changed the file (absent when it didn't, empty when it deleted it), with `session_status`. `status` (`session_status`) is `pending`, with none, while the symbols aren't made for the file's content yet (the base's pass still running, the task's next delta), else `complete`; `limited` (`session_limited`) says what limited them: `too_large` (over 1 MiB), `time` (past 2 s), `too_many` (the first 5,000), `failed`, `not_a_file` (a link). `kind` is the query's (`function`, `method`, `class`, `interface`, `module`…; one definition two patterns match keeps the more precise). Since KB4 a file's top-level constants and variables, type aliases and enums count too (`constant`, `variable`, `type`, `enum`). `{"status": "none"}` without a code graph. |
| `project.symbols.find` | `id`, `query` (1–256 bytes), optional `exact` (default false), `session`, `near`, `limit` (1–200, default 50) | KB4, capability `symbols_find_v1`, inspection lane, read-only. Definitions by name from the project's code graph: with `exact` those named `query`, case included; else names that hold its letters in order, scored as `files.find` scores a path. `{status, matches: [{id, path, name, kind, line, end_line, container}], truncated}`; `id` opens the file with `files.read`. With `session` (a task the runtime has) the task's own definitions take the place of the base's in the files it changed or deleted (a file whose definitions aren't made yet keeps the base's). `near` is a path: equal matches come nearest first (that file, its folder, then by folders between), and with `exact` only definitions of its language are given when there are any (JavaScript with TypeScript, Java with Kotlin). `truncated`: more matched than `limit`, or the 3 s or 20,000 rows ran out. `status` is `none` without a code graph, `pending` when nothing matched and some file's definitions aren't made yet, else `complete`. The base follows the commit the project's folder is on, so what is uncommitted there isn't found. |
| `files.symbols` | `path`, `content` (UTF-8 text) | KB4, capability `symbols_find_v1` (and `frames_v2` to send more than 64 KiB), inspection lane. The definitions in text the app holds, saved or not: `{status, symbols: [[name, kind, line, end_line, container]], limited?}`, in line order and with `project.map.symbols`' kinds and limits. `path` only says the language; nothing is read. `{"status": "unsupported"}` for a language without definitions |
| `session.footprint` | `id`, optional `cursor` | ND4, capability `session_footprint_v1`, inspection lane. A task's changed files against the project's base (its overlay, LM5a) grouped by the system owning them, the most changed first: `{status, session, revision, systems: [{owner, added, modified, deleted, files_total, files: [[path, status]]}], truncated, next_cursor}`. A file the base holds takes its owner; an added one, the system owning most of the base's files in its nearest folder that has any (`owner: null`: no system's). 50 systems a page and 100 files a system (`truncated`); past 10,000 changed files only the first by path are grouped, `files_limit: 10000` (FU3; null otherwise); `cursor` names the task's revision and is refused with `invalid_cursor` once it moved. `{"status": "none"}` for a task without an overlay or a project without a code graph. |
| `project.map.file_edges` | `id`, `revision`, `path` | MS9, capability `map_file_edges_v1`, inspection lane. A base file's resolved connections: `imports` and `imported_by`, each `[path, owner or null, "exact" or "likely"]` by path (exact when any of the pair's edges is), at most 500 each way, with `imports_count`, `imported_by_count` in full and `truncated`. `invalid_cursor` on a moved base. |
| `project.map.communities` | `id`, `revision` | MS10, capability `map_communities_v1`, inspection lane. The whole map's communities: systems whose files import each other more than the rest, by Louvain modularity over the owner pairs (undirected, weight the file edges both ways; nodes in owner order, ties to the lowest community, at most 20 passes a level and 10 levels, so the result is a function of the graph). `{revision, status: "complete", communities: [{rank, owners, files, hubs: [[path, imports]]}]}`: communities of two systems or more, the largest by files first, each with its 10 most imported files. Past 10,000 systems, `status: "limited"` and none. `invalid_cursor` on a moved base. On demand (cal.com 29 ms, kubernetes 442 ms). |
| `project.map.edge_summary` | `id`, `revision` | MS6, capability `whole_map_edge_summary_v1`, inspection lane. The whole map's bundles: pairs of owners (systems) the base's resolved file edges connect, most connected first, each with its file edges by confidence, `{revision, owners, pairs: [[source, target, exact, likely]], totals: {exact, likely}, unresolved: {<language>: n}, truncated}` (`source` and `target` index `owners`; pairs within one owner aren't listed but count in `totals`; `unresolved` counts the imports without a target by their file's language). At most 50,000 pairs (`truncated`). Refused with `invalid_cursor` when the base has moved past `revision`. Computed on demand in one read transaction (cal.com: 25 ms, 1,685 pairs). The base only: a task's overlay doesn't change it. MS9: `hubs`, the 10 most imported files `[path, importers]` (by the files importing them; absent from older runtimes).
| `project.map.edges` | `id`, `revision`, `from`, `to` (each an owner entity id, or from LM8d a list of 1–64), optional `limit` (≤ 2,000) | LM6, capability `whole_map_v1`, inspection lane. The file-to-file edges from `from`'s files to `to`'s (the same id for edges within one owner; with lists, from any of `from`'s to any of `to`'s, repeats counted once, `invalid_value` past 64 or for an empty list) at `revision`, highest count first: `{revision, edges: [[source, target, count, confidence]], truncated}`, by file index as `project.map.files` orders files across its pages. Each owner's files are ranked once from their `files(owner)` index and the edges read in one join, so a request is linear in its owners' files and edges (one owner of 8,000 files with 24,000 imports: well under a second). Refused with `invalid_cursor` when the base has moved past `revision`. Unresolved imports aren't edges here. Both methods count against the two inspection workers (the client keeps their reservations past a local timeout). |
| `project.architecture.cancel` | `id` | P0.8, capability `architecture_cancel_v1`. `{generation, job}`. Stops the project's run (its process group is killed, its staging files removed, a structure tier it already published stays, SF1), or takes it out of the queue or its retry; the job ends `idle` with reason `cancelled`. No hint, reconciliation or `automatic` refresh starts another run until the user refreshes the project (which clears the reason). Nothing to cancel changes nothing. |
| `project.architecture.read` | `id` | `{structure?, full?, job, settings, last_run?}`. Each present tier is a Publication header (every field except the record arrays). SM27: `settings` as below, and `last_run` `{generation, profile, milliseconds, peak_memory_bytes}`, the cost of the run behind the newest full tier. |
| `project.architecture.settings` | `id`, optional `read_everything` (bool) | SM27, capability `architecture_settings_v1`. `{read_everything, limits: {default, everything}}`, each limit `{max_files, max_listed, max_kept_file_bytes, max_kept_bytes}` (`max_listed`, P0.12: past `max_files` a map holds the files that rank first; past `max_listed` there is none). Compatibility method: always reports `read_everything: true`, with both limits set to the automatic larger budget. An optional boolean is accepted as a no-op; it neither changes limits nor starts a run. |
| `project.architecture.records` | `id`, `publication_id`, `collection`, optional `cursor` | `{records, next_cursor?}`. `collection` is one of `entities`, `relations`, `evidence`, `contexts`, `coverage`, `occurrences`. Pages are canonical records in canonical order, cut at ≤ 768 KiB of canonical bytes and never empty. The client reassembles the publication, recomputes both hashes and checks them against the header. |
| `project.architecture.children` | `id`, `publication_id`, `entity_id`, optional `context_id`, optional `cursor`, `limit` (1–500) | `{entities, relations, boundary, next_cursor?}`. The children are the entities in the scene whose scene parent (see "Context scope" below) is `entity_id`. That parent is their `contains` container, or, for entities without one, their occurrence parent in the scene context. Returns those children, every relation into, out of or among them, and the far-end entity records of those relations (`boundary`), all within one reply budget (896 KiB of records). A page ends before a child whose relations do not fit. Only a single child too large on its own is returned with as many relations as fit and `relations_truncated: true`. This is for focus scenes. |
| `project.architecture.evidence` | `id`, `publication_id`, exactly one of `relation_id`/`entity_id`, optional `cursor`, `limit` (1–30) | `{items: [{evidence, claim?, stale, excerpt?, truncated}], next_cursor?}`, in the record's proof order. |
| `project.architecture.files` | `id`, `entity_id`, optional `publication_id`, optional `cursor`, optional `limit` (1–200, default 200) | WB0, capability `architecture_files_v1`, on the inspection lane like `evidence`. `{publication_id, entity_id, files, next_cursor?, truncated, observed_at}`: the files the entity stands for, from a fresh listing; a source group lists its `file_count`. Its reply can reach 6 MiB. See "Entity files and Go to File (WB0)". |

**Default tier:** the default is the newest `full` tier if there is one, and
`structure` otherwise (SF1). A structure tier published before its run's full
tier is therefore shown only while a project has no full map: a refresh keeps
the previous full map until the new one arrives, and a run that stops after
its structure tier leaves the previous full map shown. `records`, `children`
and `evidence` accept the `publication_id` of either retained tier.

**Method errors:** `no_publication`, `stale_publication`, `invalid_cursor`,
`unknown_entity`, `unknown_relation`, `unknown_context`. Each is the reply's
`error.code`; other failures use `operation_failed`. A bad `limit` or
`collection` is `invalid_value`.

**Store and restart (SM05):**
- The runtime keeps the last verified publication per tier in memory and on
  disk. A failed or superseded run never replaces it.
- At startup it restores each project's newest valid file per tier on a
  background thread; until that finishes, `read` reports no publication.
- **One worker at a time across all projects.** A refresh while a run is active,
  or while another project holds the worker, queues one more run. Repeated
  refreshes coalesce into it, and waiting projects start in request order.
- **Refresh on change (SM13.1):**
  - **What the runtime watches.** From a project's first refresh in a runtime,
    the runtime watches the project's worktree and Git directory. When the
    project is removed, the watch stops. Clients refresh each project they show
    once per runtime connection, and again after a re-add.
  - **Worktree paths.** A path counts unless the repository's own ignore rules
    ignore it, or it is OS or editor clutter (P0.7, the inventory's fixed
    list). These are the inventory's rules: `.gitignore` files and
    `info/exclude`, never global excludes.
    - A thread outside the control loop asks `git check-ignore` about new paths
      and their parent directories, and caches each answer by path.
    - A directory found ignored, with no tracked file under it, silences
      everything below it.
    - A change to a `.gitignore`, `info/exclude`, the index or HEAD clears what
      was learned.
  - **Git directory.** Only this checkout's HEAD and index count, plus `config`,
    `packed-refs` and the checked-out branch's ref. Other branches, including
    each Atlas session's, do not count.
  - **Timing.** All timing is measured from the end of the project's last run.
    - A refresh starts 150 ms after the last change, or 1 s into a burst.
    - Change-driven runs start at least 5 s after the last run ends, and at
      least 60 s after a failed run.
    - Reconciliation runs 300 s after the last run, or 60 s after it when the
      watcher could not start or lost events since that run started.
    - After consecutive runs that failed or timed out, both waits double for
      each failure after the first, up to two hours; an explicit refresh
      starts at once and resets them.
    - Waiting projects take the worker before change-driven runs.
  - **Removal.** Removal keeps the project's generation counter and last
    publications. A re-add continues numbering and shows the last map at once.
  - **Statuses.** Changes decide only when to look; an unchanged repository
    publishes the same `publication_id`.
    - `activity.read` replies carry `{generation, state, tier_running?}` for
      every project refreshed in this runtime and not removed; `tier_running`
      is present while a run is active (SF1). From P0.8 they also carry the
      job's `elapsed_ms`, `progress` and `ahead` (below).
    - The app reads a map only when the first three change (never for
      progress alone), so a structure tier published mid-run is read when
      `tier_running` turns `full`.
    - Without that field, from an older runtime or after a failed activity
      read, the app polls as before.
- **Extraction cache:** adapters (SM06+) use a per-project cache under
  `architecture-v1/<project>/cache`, at most 64 MiB. Its keys bind the content
  digest, path, adapter version and profile. Damaged entries are discarded.
- **Client (Swift):**
  - `refresh`, `read`, `records` and `children` get a local, non-fatal timeout,
    duplicate refusal and their own bound of four in-flight requests.
  - `evidence` uses the two-slot inspection reservation.
  - The client reassembles a publication from `records` pages and validates it in
    full, hashes included.

**Job:** `{generation, state, tier_running?, reason?, elapsed_ms?, progress?, ahead?}`.
- `state` is one of `idle`, `queued`, `running`, `retrying`, `failed`.
- `tier_running`, present while a run is active, is `structure` until the run's
  structure tier is published, then `full` while its full tier is mapped (SF1).
- `reason` is one of `repository_changing`, `timeout`, `worker_failed`,
  `invalid_output`, `superseded`, `budget_exceeded`, `too_many_files` (SM17:
  the repository lists more files than the profile admits, since P0.12
  four times its file limit; not retried),
  `cancelled` (P0.8, with `idle`).
- **Progress (P0.8):** while a run is active, `elapsed_ms` since it started
  and, once the worker reported, `progress` `{phase, done?, total?}`: `phase`
  is `listing`, `reading` (`done` of `total` listed files read), `structure`
  (folders, packages, the structure tier) or `connections` (the full tier).
  A waiting project's `ahead` counts the runs that start before it (the one
  running, then those queued first). The worker prints each report as a
  stdout line `{"progress":{…}}` (at most 512 bytes) at each phase change and
  at most once a second while reading, beside its two status lines; the
  reader keeps the latest and doesn't count these lines against the 16 KiB
  status budget, and a malformed or longer one fails the run as
  `invalid_output`. Nothing here is part of a publication.
- `generation` increases per project across restarts and is persisted with the
  publications.

**Evidence re-reads** walk from the repository root descriptor with `openat` and
`O_NOFOLLOW` on every component. They accept only regular files of bounded size,
still admitted by the current inventory. A path component equal to `.git` (ASCII
case-insensitive) is refused.
- `stale: true` means the file no longer matches `digest`, or is no longer
  readable as described above; `excerpt` is then absent.
- `excerpt` is the lossy UTF-8 text of the byte range, cut on a scalar boundary
  at 4 KiB (with `truncated`) and redacted by the **excerpt transform**:
  - the value of `KEY=V`, `KEY: V` or `"KEY": "V"` becomes `<redacted>` when the
    key is sensitive (see Redaction);
  - URL userinfo is removed;
  - sensitive query values are dropped;
  - PEM blocks are removed.
- Files named `.env` or `.env.*` show only `KEY=<redacted>` for each assignment.
  Comments and every other line are dropped.
- `*.pem`/`*.key` files show no excerpt text (`<redacted>`). In other files, PEM
  blocks are redacted, including a block whose BEGIN lies before the excerpt.
- Excerpts are never persisted.

### Worker files (SM04)

The one-shot worker (`atlas-runtime analyze`) reads one JSON line of at most 64
KiB:
`{project_id, generation, run_id, name, repository_identity, profile, output_dir, cache_dir, deadline_ms}`.
- **`run_id`:** a UUID per run. It names the staging file.
- **`name`:** the project's display name, which the repository entity uses.
- **`repository_identity`:** the stored binding, which carries the root and the
  common directory. The worker validates it before running Git.
- **`profile`:** `{id, version, limits?}` (SM27). These exist:
  - **`default` v2:** 50,000 files, 1 MiB per file, 256 MiB in all. v1 (25
    MiB) is retired.
  - **`everything` v1** (automatic runtime profile): 250,000 files, 8 MiB per file,
    512 MiB in all.
  - **`measure` v1:** explicit `limits`
    `{max_files, max_kept_file_bytes, max_kept_bytes}`, for the measurement
    script only. The runtime never sends it.

  The figures are measured (MAP_SUPPORT_MATRIX). A file over 16 MiB is never
  read, in every profile.
- **Automatic reading:** the runtime always selects `everything` v1. The
  smaller `default` v2 profile remains available to standalone workers for
  fixtures and historical reproducibility. Old per-project and per-repository
  `settings.json` files are left intact but no longer used, so a saved false
  value cannot reduce coverage. The last run's cost remains in `last_run.json`.

The runtime keeps the files under `<data>/architecture-v1/<project_id>/`, in
`publications/` and `cache/`, both private (0700). From LM1 the same folder
can hold the code graph, `codegraph.sqlite3` (with its `-wal` and `-shm`),
removed with the folder; [ARCHITECTURE](ARCHITECTURE.md) describes it.

**Inventory** (`architecture::inventory`):
- **Listing:** `git -c core.excludesFile=/dev/null ls-files` (staged, plus
  untracked non-ignored, minus deleted), so only repository-local ignore rules
  apply.
- **OS and editor clutter (P0.7, `structure` version 7):** a fixed list of
  files the system and editors write while a user works is never listed,
  tracked or not (`inventory::is_clutter`): `.DS_Store`, a folder's `Icon\r`,
  AppleDouble `._*`, a path through `.Spotlight-V100`, `.Trashes`,
  `.fseventsd`, `.TemporaryItems`, `.DocumentRevisions-V100` or
  `.AppleDouble`, Xcode's `UserInterfaceState.xcuserstate`, Vim swap files
  (`.name.swa` to `.name.swp`), Emacs `#name#`, `.#name` and `name~`,
  JetBrains' `*___jb_tmp___` and `*___jb_old___`, and Kate's `*.kate-swp`,
  and the temporary file of an atomic save of any of these (Foundation's
  `<name>.sb-<8 hex>-<6 alphanumerics>`, which Xcode renames over its window
  state).
  So Finder or an editor writing them during a capture can't make it fail
  as changing, and the map doesn't depend on them. A fixed list rather than
  the user's global excludes, so maps stay a function of the repository.
  The map's watcher and the task workspace watcher skip the same paths; the
  input fingerprint names the rule (`skipped:clutter.v1`).
- **Sparse checkouts (P0.14, `structure` version 8):** the tracked listing is
  `ls-files --stage -t -z`. With sparse checkout on (`core.sparseCheckout`,
  and `sparse.expectFilesOutsideOfPatterns` off), Git clears the
  skip-worktree bit of files present on disk, so an entry tagged `S` is
  outside the checkout: counted ("Not analyzed: N files outside the sparse
  checkout." in the structure coverage's `excluded_input` note), never
  stored and not counted against the file limit, where it used to fail every
  capture as "a listed path vanished". Otherwise an `S` entry is a file kept
  locally (`update-index --skip-worktree`): mapped like any tracked file
  when on disk, counted as outside when not. `index_sha256` hashes
  each record without its tag, exactly the `ls-files --stage -z` output the
  runtime's own check hashes.
- **Hashing (P0.15, `structure` version 8):** a regular file is read and
  hashed when its content can reach the map (sources, manifests, declaration
  and mapped files, which adapters read and evidence cites, and code in any
  language the census counts, whose lines decide whether it is generated),
  when it is handed to adapters (within the per-file limit and the total
  budget), or when it is at most 64 KiB. Any other file (an image, a font,
  data over the per-file limit or past the total) isn't opened: its digest
  covers its size only, like a file over 16 MiB. With gigabytes of assets
  this is what keeps a run under its deadline. The input fingerprint names
  the rule (`hashed:used-or-64KiB.v1`).
- **Unsafe paths:** a listed path with an empty, `.`, `..` or `.git` component,
  or a leading `/`, fails the run before any filesystem access. A hand-written
  index can name such paths.
- **Streaming (SM27):** each listing (`--deleted`, `--stage`, `--others`) is
  parsed as Git prints it, so no listing is held whole and its length is no
  limit. It stops at four times the profile's file limit (1,000,000 in the app;
  `max_listed` in `project.architecture.settings`), and the run reports
  `too_many_files`. The ceiling keeps a run's two or three listings
  (`quick_stamps` for a run the runtime starts on its own, the capture, its
  re-check) and a card's file list, which lists once per page within its
  10 s, inside their deadlines.
  Deleted files don't count toward the limit while their paths total at most
  64 MiB (about 900,000 deletions); past that the run reports
  `too_many_files`. A record over 8 KiB fails the run. The index digest is the
  SHA-256 of the full `--stage` output, computed as it streams.
- **Admission:** at most the profile's file limit (250,000 in the app).
  **Past it (P0.12, `structure` version 9),** the listing keeps the files that
  rank first and counts the rest: build and deployment files, submodules and
  nested repositories, then the project's source code and mapped files, then
  everything else, bundled, vendored and generated code included; within a
  rank, by path. The structure coverage's `analysis_budget` note says "N of
  the repository's M files aren't on the map: it holds 250,000 files, build
  files and source code first." A card's file list (`project.architecture.files`)
  lists the same files. The count is part of `stamps_sha256` (only when
  files are left off) and of the capture's re-check. Links are classified,
  never followed:
  symlinks keep their target bytes, and gitlinks and untracked nested
  repositories are not entered.
- **Reading:** files are read once, through `openat(O_NOFOLLOW)` from the root
  descriptor.
- **Replaced parents:** an entry whose parent directory was replaced by a
  symlink or a file is a stable exclusion (kind `other`, never read). The
  re-check confirms the same state.
- **Hashing:** a file larger than 16 MiB is not read; its digest covers its size
  only.
- **Handed to adapters:** files up to the profile's per-file limit, and up to
  its total (in the app 8 MiB and 512 MiB),
  chosen by size before any read: declarations first, then source code (SM14.4),
  then everything else.
- **Re-check after reading:** HEAD, the `ls-files --stage` digest, the path list
  and every file's `lstat` facts. A change means the repository changed during
  capture.

`input_fingerprint` frames the profile, the limits, the ignore rule and every
entry's path, kind and content identity. Mtimes and the root path are not
included.

**Output:**
- **File:** the worker writes each tier only under the staging name
  `<output_dir>/.<generation>.<run_id>.pending`: a 64-hex SHA-256 of the body, a
  newline, then the canonical bytes. The runtime renames it to
  `<generation>.<tier>.json` after verifying it, and only while that run is
  still current. An orphaned worker therefore cannot create or replace a
  publication.
  - The write is a temp file `.<uuid>.tmp`, fsync, `renameat`, then a directory
    fsync.
  - The worker removes leftover `.tmp` files at start.
  - It validates its own publication before writing.
- **Status line:** at most one per tier, structure first, under 16 KiB:
  `{tier, status, output?, sha256?, head?, index_sha256?, stats?, run?}`.
  The full tier's line carries `run` (SM27): `{milliseconds,
  peak_memory_bytes}`, the worker's time since it started and the larger of
  the worker's peak resident memory and its largest Git child's.
  - `status` is `ok` (with every field), or `repository_changing` or
    `too_many_files` (with no other field).
  - The structure tier holds the repository entity, inventory coverage notes
    (`ignore_rule_repository_local`, `excluded_input`, `oversized_input`,
    `analysis_budget` for unread files the map uses, SM17's `unread_other`
    for other unread files, and P0.4's `connections_unmapped`), source groups
    and package declarations (SM06).
  - **Folder groups past their limits (P0.12, `structure` version 9):** the
    map's discovery never fails for path bytes or depth (the legacy graph's
    `project.graph.*` keeps those limits); instead folder groups stop at the
    deepest level that fits, and files in deeper folders belong to the
    enclosing folder's group. The limits: 16,384 source folders (or 8 MiB of
    their names); 128 folders deep; past the legacy limits (16 MiB of paths,
    128 components), 1 GiB of folder prefixes built and looked up, which keeps
    discovery to a few seconds whatever the depth; and 25,000 groups (half the
    entity limit), searched by halving the depth. The structure coverage's
    `analysis_budget` note says "Folder groups stop N folders deep: …" with
    the reason. Only when even one level deep makes too many groups are folder
    groups left out ("Folder groups are not shown: …"). Within every limit
    nothing changes.
  - **`connections_unmapped` (P0.4, `structure` version 6):** names, in a
    status-line sentence, the languages that make up a real share of the code
    but whose connections the map doesn't draw: at least 3 regular files and a
    tenth of the code files by extension (JavaScript, TypeScript, Python and
    Swift connect; Go, Rust, Java, Kotlin, C#, C, C++, Objective-C, Ruby, PHP,
    Dart, Elixir, Scala, Haskell, Lua and Zig don't yet; plain `.h` headers,
    which may be C, C++ or Objective-C, aren't counted), not counting
    peripheral code, most files first, at most four named ("Connections
    between files in Go and Rust aren't mapped yet; the map shows their
    folders and packages."). A function of the inventory.
  - **Unread files (SM21, `structure` version 3):**
    - **Peripheral code:** minified, bundled, vendored and generated files never
      make a map partial. That is files named `*.min.js`, `*.min.css`,
      `*.bundled.js` or `*.bundle.js`; anything under a `vendor`,
      `third_party` or `node_modules` folder; files the repository's own
      attributes mark `linguist-vendored` or `linguist-generated`; and files
      whose lines average over 1,000 bytes.
      - The attributes are read with `git check-attr`. That uses the
        repository's `.gitattributes` files and `info/attributes`, with
        `core.attributesFile`, `attr.tree` and the system file disabled.
      - The reply is streamed (SM27). One that can't be read (a miscount, an
        unexpected attribute, or a value over 1 MiB) leaves the classification
        to names, folders and line length, with an `attributes_unread` note.
      - These files are counted under `unread_other` and are part of the input
        fingerprint.
      - Those known before reading (by name, folder or attribute) are also
        read last. Long lines are only found while hashing.
    - **`analysis_budget`:** its message is the status-line sentence the app
      shows after "Partial map:". It names one file over the per-file limit
      ("1 file over 1 MiB wasn't read (path).") and counts the files past the
      total ("N files weren't read because the analysis reads at most 256 MiB
      in all.", with the profile's figures). Both sentences appear when both
      causes apply.
    - **`unread_mapped_file`:** up to 16 notes, each with its `path` and the
      cause.
    - **`analysis_limits`:** states the reading rule once.
  - **Full tier (SM10.1):** after the structure line, the worker writes the full
    tier as `<output_dir>/.<generation>.<run_id>.full.pending` and prints its
    line. The full tier holds every structure record plus deployment declarations
    (`compose`, with `catalog` technology). If they would make it invalid, exceed
    a decode limit or the byte budget, it is published without them: imports and
    type references first, then code-level declarations, then deployment
    declarations. Every adapter that had declarations or notes in a layer that
    goes gets an `analysis_budget` note, a status-line sentence ("Imports aren't
    shown because the map would be too large (reason).", P0.4).
  - **Import limits (P0.4, `web_imports`, `python_imports` and
    `swift_references` version 2):** when one of the analyzer's deterministic
    budgets (file and scan bytes, syntax nodes, records, evidence bytes,
    configuration size) left out imports the user cares about, the adapter
    adds an `analysis_budget` sentence ("Some web imports aren't shown because
    the analysis reached its limits; Map coverage lists them."): it cut a file
    that is the project's own source in the adapter's languages (JavaScript
    and TypeScript, not JSON, CSS or HTML; Python; Swift) and not peripheral
    code; or it cut without naming a file, or with its per-file record lost
    to an overflowing recorder (both show as the code's count exceeding its
    per-file records). Cuts of data, styles and minified, vendored or
    generated code
    never make a map partial. Time limits, which vary with the machine, leave
    only their own note.
  - **An adapter that stops (P0.5):** each adapter runs under
    `catch_unwind`; a panic leaves that adapter's declarations out and adds an
    `adapter_failed` note to each of its coverage records ("The web import
    analysis stopped unexpectedly, so its part of the map isn't shown."); the
    run and every other adapter carry on. In the structure tier the package
    declarations (npm, Python, Cargo, SwiftPM, Xcode) run as one, and the
    structure adapter's own steps are guarded one by one, each with its own
    `adapter_failed` sentence on the structure coverage: folder grouping (no
    folders), the language census (no `connections_unmapped`), placing folders
    inside packages (no packages) and file counts (none). Adapters that use an
    adapter's results get its empty result and claim nothing from it. Not
    covered: the inventory capture and each tier's assembly and validation; a
    panic there fails the run as before (a full-tier one keeps the structure
    map, SF1). The worker's
    panic hook writes only where it happened (`analysis panicked at
    <file>:<line>`, never the message, which can quote the repository's text)
    to stderr, and the runtime logs a finished worker's stderr. Debug runtimes
    panic on purpose for `ATLAS_ARCHITECTURE_WORKER_HOOK=panic:<id>` (an
    adapter id, or `structure:groups`, `structure:languages`,
    `structure:packages`, `structure:counts`). The map measurements, the
    oracle runs and the determinism suite fail on any `adapter_failed` note
    unless that variable is set.
  - **What the app calls partial (P0.4, P0.5):** any `analysis_budget` or
    `adapter_failed` note of any adapter. The structure adapter's sentences
    lead; other adapters' distinct sentences follow (the first, then "Also N
    other limits.").
- **Budget:** the worker applies a deterministic canonical-byte budget of
  48 MiB per tier. It omits records in canonical omission order and adds a
  `budget_omitted` coverage note, so an over-limit publication is never
  produced. (This starts to matter once SM06 adds records.)

**Runtime ownership** (`architecture::jobs`):
- **Spawning:** the worker is spawned like `workspace-create`: `current_exe`,
  its own process group, cleaned Git variables, and stderr kept up to 8 KiB.
  Dropping the job SIGKILLs the group.
  - The worker's Git children stay in that group, so they die with it.
  - The runtime holds the worker's stdin open as a lifeline. When stdin ends,
    because the runtime died, the worker exits at once.
- **Deadline:** the control loop enforces it; it is 120 s for both profiles
  (SM27: the slowest measured run, 250,000 files read in full, takes about
  50 s).
  Shutdown kills every worker.
- **Verification:** a reader thread verifies the output off the control loop,
  reading the status lines as the worker prints them (SF1; stderr is drained on
  a thread of its own):
  - one well-formed structure status line, optionally followed by one full-tier
    line from the same capture (same HEAD and index digest, the full staging name,
    the same `input_fingerprint`);
  - the expected file names;
  - the checksum;
  - full validation;
  - a matching `generation` and `project_id`;
  - HEAD and the index digest still equal to the status line: checked when the
    structure line arrives and again after the full line.

  When the structure line verifies and the repository is unchanged, the
  structure tier is published at once, while the worker goes on to the full
  tier (`tier_running` turns `full`). Workers never take an inspection-lane
  permit.
- **Retries and generations:**
  - Every run, including a retry, takes a new generation.
  - `repository_changing` is retried up to 3 attempts, 250 ms apart.
  - A crash, a malformed status, an invalid file or a timeout fails the run. Its
    staging files are removed; a structure tier it already published stays
    (SF1), so a first map that times out while mapping connections still shows
    its folders and packages.
  - A worker that succeeds always prints the full line. One that ends after a
    valid structure line but before the full line, or whose full line or file
    doesn't verify, fails the run (`worker_failed`, or the full tier's reason)
    and keeps its structure tier; the retained full tier stays at its older
    generation and stays the default tier.
  - A report for a generation that is no longer running is discarded, along
    with its staging files.
  - After each run the newest two generations are kept, and the newest
    generation with a full tier, so runs that stop after the structure tier
    never push the last full map out.
  - Staging files that are not the current run's are removed: on a project's
    first refresh after start, and after each completion.
- **`project.architecture.refresh`** (`{id}` → `{generation, job}`) starts a
  run, or marks one queued behind the running run. It is served but **not
  advertised** until SM05 adds the publication store, `read` and the capability.

### Publication

One complete, immutable result for one project and one tier. Every record array
is required, may be empty and is in canonical order.

| Field | Type |
| --- | --- |
| `schema` | `"atlas.architecture-publication"` |
| `schema_version` | `1` |
| `project_id` | Lowercase hyphenated UUID (36 bytes). Envelope only. |
| `generation` | Integer. Envelope only. |
| `tier` | `structure` (inventory, declarations, fallback source groups) or `full` |
| `profile` | `{id, version}`. The analysis profile (budgets, admission bounds). `id` uses the adapter-ID grammar. |
| `input_fingerprint` | `sha256:` + 64 lowercase hex. Covers admitted path bytes, kind/content digests, repository-local ignore inputs and the profile. Envelope only, a cache key. Reusing a publication requires equal `(input_fingerprint, profile, adapters, schema_version, tier)`. |
| `semantic_revision` | `sha256:` + hex, recomputed and checked |
| `publication_id` | `sha256:` + hex, recomputed and checked. Stores and caches key by `(project_id, publication_id)`. |
| `adapters` | `[{id, version}]`. Must include `atlas`, the core analyzer (resolution, binding, ownership). An adapter may own no records (for example `catalog`). |
| `entities`, `relations`, `evidence`, `contexts`, `coverage`, `occurrences` | Record arrays |

A `structure` publication may contain only these relation families: `contains`,
`builds`, `packages`, `imports`, `references` and `starts_after`. Any other
family is `tier_violation`.

### Records

**Entity** `{id, kind, name, adapter, owned_paths, proof, evidence_count, context_id?, detail?, reference?, technology?, unresolved?, legacy_area_key?, file_count?, source_file_count?}`

`kind` is one of:

| Kind | Meaning |
| --- | --- |
| `repository` | The repository itself. Exactly one per publication. |
| `source_group` | A fallback source group (SM06.0) |
| `application` | A deployable or runnable unit: an app target, a service, a binary |
| `library` | A package or library |
| `component` | A part of an application: a router, a module, an engine |
| `interface` | An API surface, such as a gRPC service or HTTP routes |
| `setting` | A named configuration input: a settings field, an env entry, a config field |
| `datastore` | A database or other store |
| `channel` | A message channel, for publish/receive |
| `external_endpoint` | An endpoint outside the repository |
| `ingress` | A published host port or proxy entrypoint. The name is its symbolic binding, for example `80:80`, `${PORT:-80}:80` or `entrypoint http :80`. There is no invented "User" actor. |
| `build_step` | An opaque script, phase or Dockerfile `RUN`, never analyzed |

Deployment and workspace groupings (a Compose project, a Kustomization, a
Skaffold config, a virtual Cargo workspace) are **Contexts, not entities**. Their
members are placed by occurrences, so FastAPI's six services stay six systems.

Entity fields:
- **`owned_paths`:** repository-relative paths the entity owns, with prefix
  semantics: a path owns itself and everything below `path/`. At most 256, sorted
  by raw bytes and unique.
  - They may be empty for kinds without source: `datastore`, `channel`,
    `external_endpoint`, `ingress`, `setting`, `interface`, `build_step`.
  - The repository entity owns the root `""`. A package declared at the root may
    own it too; the owner rule prefers the package.
- **Ownership:** the owner of a file is the entity whose matching owned path is
  longest in raw bytes. On equal length, any other kind beats `source_group`,
  which beats `repository`. Then the byte-smallest `id` wins. Ownership is total
  because the repository owns the root.
  - Scene attribution (SM07, SM09) uses the owner's nearest ancestor that is
    visible in the scene. Otherwise, when the scene draws the repository (its
    card on an overview, AM2, or its focus group) and the top of the owner's
    in-scope parent chain is the repository or one of that card's members, the
    file is attributed to the repository. On the whole-repository overview of a
    publication with its folder groups (the structure map always has them unless
    its budget drops them) every file is attributed to a card.
- **`proof`:** the ordered declaration sites, `[{evidence_id, claim?}]`. At most
  64, unique by `evidence_id`, in proof order.
  - Required, non-empty, except for `repository` and `source_group`.
  - `evidence_count` ≥ `len(proof)` is the total number of sites, for when `proof`
    is truncated.
- **`context_id`:** the home context, for context-declared entities such as
  Compose services, Kubernetes objects and ingress. Entities declared by code or
  packages have none.
  - A homed entity's occurrences use only its home context.
  - A relation with `context_id` C may join only entities homed in C, or unhomed
    entities.
  - `contains` between two homed entities stays within one home context.
  - A violation is `context_mismatch`. Separate projects and contexts therefore
    never match by name or port.
- **Display fields:**
  - `detail`: basis line, 1–256 bytes.
  - `reference`: the declared image or package reference when the catalog does
    not list it, 1–256 bytes.
  - `technology`: `{id, label, basis: {kind, key}}`. `id` matches
    `[a-z0-9][a-z0-9_.-]{0,63}`, and `label` is 1–64 bytes.
    `basis.kind` is `image_repository` or `package`, and `key` is the exact
    repository or package name, for example `postgres` for `postgres:18`.
- **`unresolved`:** a code in the note-code grammar, for example
  `unresolved_destination`, `ambiguous_host` or `scripted_build_unresolved`.
  Allowed on `interface`, `external_endpoint`, `ingress`, `setting` and
  `build_step`.
- **`legacy_area_key`:** only on `source_group`. It is `dir:` or
  `module-family:` followed by `[A-Za-z0-9_-]{1,4000}`, without the project
  segment.
  - The legacy area ID is rebuilt as `<prefix>:<project_id>:<suffix>`.
  - `logical:` keys come only from user configuration with random UUIDs. They are
    never produced: SM06.0 calls `discover` with an empty configuration.
- **`file_count`, `source_file_count`** (SM19): only on `source_group`, both or
  neither, with `source_file_count` ≤ `file_count`; anything else is
  `invalid_value`. `file_count` is the number of the inventory's regular files a
  group stands for: each file goes to its owner among the structure tier's
  records (the ownership rule above) and counts for every `source_group` on
  that owner's `contains` chain. A folder therefore counts its nested groups'
  files, but not those of a package that claims a folder inside it, nor the
  files directly in a package's own folder. `source_file_count` counts those
  that are source files of an analyzed language or declaration files an adapter
  reads. The full tier carries the structure tier's counts. They order
  previews and give the basis line ("Folder · 46 source files"); the
  `structure` adapter is version 2 from SM19. Version 4 (SM25) also counts a
  Supabase project's `config.toml` and migrations, and `Containerfile`s, as
  declaration files. Version 5 (AM3): a package or target owning several
  folders adopts each folder's group, as one owning a single folder always
  did (the smallest ID wins a folder two of them own).

**Relation** `{id, family, source, target, adapter, proof, evidence_count, context_id?, label?, protocol?, conditions}`

Direction and roles are frozen:

| Family | Source → target | Claim (plan §3.1) |
| --- | --- | --- |
| `contains` | container → member | Declared containment (target membership, workspace member, registration tree). No `context_id`, no conditions; per-context parentage uses occurrences. |
| `builds` | builder (target, stage, `build_step`) → built item | Declared construction; never a successful build |
| `packages` | packager (image, bundle) → packaged item | Declared packaging |
| `imports` | importing source → imported | A source-level import statement |
| `references` | declaring manifest owner → referenced | A manifest or build declaration (Cargo path dependency, npm `workspace:`, SwiftPM path, Xcode local package, a remote Swift package's product, SM23), or inside one Swift module a resolved explicit type reference (`swift_references`, SM23) |
| `registers` | registrar → registered | Resolved framework registration |
| `serves` | server → served content or interface | Resolved serving, with path |
| `routes` | router or `ingress` → destination | Proxy, ingress or Service-selector rule |
| `configured_endpoint` | configured consumer → destination | An explicit address in a named context; not traffic |
| `calls` | caller → callee interface | A resolved call site; existence, not reachability |
| `reads` / `writes` | actor → store | An operation plus a proven receiver-to-store binding (first produced by `supabase`, SM25) |
| `publishes` | producer → channel | |
| `receives` | channel → consumer | |
| `starts_after` | dependent → prerequisite | Deployment ordering only. A `depends_on` condition such as `service_healthy` goes in `label`, not `conditions`. |
| `launches` | launching code → launched executable | A process launch (for example `Bundle.url(forAuxiliaryExecutable:)` plus `Process`) |
| `binds` | consuming code identity → configuration provider | Settings field ↔ environment entry; label is the key name |

- `source` and `target` are entity IDs; a `contains` relation never has the same
  entity as both. `contains` relations form a forest:
  - each entity has at most one container;
  - there are no cycles;
  - the repository may contain only `source_group` entities;
  - a `source_group`'s container is the repository or an entity whose owned paths
    cover all of the group's paths. A violation is `ownership_containment`.
- **Text fields:**
  - `label`: arrow text, 1–256 bytes, redacted. It carries the key, rule or path,
    for example `DATABASE_URL`, ``Host(`${DOMAIN:-localhost}`)``, `/api/v1`,
    `workspace:`.
  - `protocol`: the wire protocol, matching `[a-z][a-z0-9+.-]{0,31}`.
  - Producers never put line or byte positions in semantic text.
- **`conditions`:** a **conjunction** of at most 16 entries, sorted by canonical
  bytes and unique. A condition is `{kind, subject, value?, negated}`.

  | `kind` | `subject` |
  | --- | --- |
  | `environment_equals` | An environment variable name `[A-Za-z_][A-Za-z0-9_]{0,127}`; requires `value` (0–256 bytes) |
  | `profile_active` | A profile name |
  | `feature_enabled` | `<package>/<feature>`, for example `ripgrep/unstable-index` |
  | `target_matches` | cfg text, for example `cfg(windows)` |
  | `build_scope` | `dev`, `build` or `test` |
  | `expression` | Unanalyzed condition text |

  - `value` is forbidden except on `environment_equals`. Text is 1–256 bytes
    except `value`, and stays symbolic, never a substituted value.
  - **Incompatible conditions** (`incompatible_conditions`):
    - a condition together with its exact negation;
    - two non-negated `environment_equals` on the same subject with different
      values.
  - An `environment_equals` whose subject is sensitive (see Redaction) is
    `unredacted_credential`.
  - Aggregation (SM07) merges only relations with byte-identical canonical
    conditions, family, direction and protocol. `expression` conditions are
    never treated as exclusive.
- **Context:** `routes`, `configured_endpoint` and `starts_after` require
  `context_id`.
- **`proof`:** as for entities, in proof order: SM16's chain runs from the env
  value, through the Service selector and Skaffold context, to the server
  registration. Required and non-empty for every family except `contains`.
  `evidence_count` ≥ `len(proof)`.

**Evidence** `{id, path, digest, start, end, line_start, line_end}` is a pure
location; claims live in proof steps.
- `path` is a repository-relative path, never the root. `digest` is `sha256:` +
  hex of the full file content.
- `[start, end)` is a byte range with `start < end`. As the one exception,
  path-only evidence for an existence claim such as an empty marker file is
  `start = end = 0` with `line_start = line_end = 1`.
- `line_start` = 1 + the number of LF bytes in `[0, start)`. `line_end` = 1 + the
  number of LF bytes in `[0, max(start, end − 1))`. Lines are informational and
  checked only for `line_start ≤ line_end`.

**Context** `{id, kind, name, adapter, inputs, is_default, profiles, parent_id?, instantiated_by?}`
- `kind` is one of `compose`, `kubernetes`, `kustomize`, `skaffold`, `cargo`,
  `swiftpm`, `xcode`, `npm`, `python`, `go`, `dockerfile`, `traefik`,
  `cloudflare` (SM24), `supabase` (SM25).
- `inputs` are paths in declared merge order: not sorted, unique, at most 64.
  For example, Compose's default context is the first of `compose.yaml`,
  `compose.yml`, `docker-compose.yml` and `docker-compose.yaml` (Compose's own
  lookup order), then the first of `compose.override.yml`,
  `compose.override.yaml`, `docker-compose.override.yml` and
  `docker-compose.override.yaml`. Other Compose files are separate, unpaired
  contexts.
- `profiles` are active profile names, matching `[A-Za-z0-9][A-Za-z0-9_.-]{0,63}`.
  At most 16, sorted and unique. The default context has none.
- `parent_id` nests contexts, for example Skaffold → Kustomize. It must be
  acyclic and resolve.
- `instantiated_by` is the entity whose declaration evaluates this context, for
  example the Compose service whose `build:` uses a Dockerfile, with its build
  args.
- At most one `is_default` per `(kind, parent_id)`. A second default is
  `invalid_value`.

**Compose adapter (SM10.1).**
- **Contexts:** per directory, a default context of the first default file
  plus the first override file, in the order above; every other
  `compose.*.y(a)ml` or `docker-compose.*.y(a)ml` file is its own context. Only
  the first directory in path order with a default file has `is_default: true`,
  and it keeps that claim even when its file cannot be read. Each profile declared there is a further
  context with `profiles: [p]`: the profile-less services plus that profile's.
- **Merge subset (override onto base):**
  - `image`, `container_name`, `network_mode`, `profiles` and `command`
    replace;
  - `ports` append, without repeating an entry;
  - `environment` and `labels` merge by name, and the later value wins;
  - `depends_on` and `networks` merge by name;
  - `build` merges by key (`context`, `dockerfile`, `target`);
  - `volumes` merge by target;
  - `!reset` and `!override` apply;
  - `extends` and `include` are not followed, and are noted.
- **Entities:**
  - Services are homed in their context.
  - Published `ports` are `ingress` under their service (a `contains` relation
    and an occurrence parent), named as written; the long syntax is
    `[ip:]published:target[/protocol]`.
- **Relations:**
  - `depends_on` is `starts_after`, with the condition as `label`.
  - An environment value is a `configured_endpoint` (label: the variable name,
    protocol: the URL scheme) only when its literal host names exactly one other
    service of the context on a shared network (service name, `container_name`
    or a network alias). More than one gives an `ambiguous_host` note; an
    interpolated host gives an `unresolved_destination` note.
  - A bare value counts only under an address-like variable name (`*_HOST`,
    `*_URL`, `*_ADDR`, …). A list of hosts (with a comma or whitespace) names no
    single destination.
  - `network_mode` services are not resolved.
- **Never read or substituted:** interpolation (`${VAR:-default}` stays
  symbolic), `env_file` and `.env` files. Values never enter the publication.
- **Bounds:**
  - Files over 1 MiB, nesting deeper than 64, more than 200,000 nodes, or more
    than 50,000 nodes or 4 MiB of text copied for anchors and aliases withhold
    that file, and with it its context, with a note. Parsing is linear in the
    input.
  - A malformed service, field or entry withholds only that claim.
- **Images (SM10.2):** a service's `build` (context and `dockerfile`, relative to
  the project directory, and `target`) names a repository Dockerfile.
  - **Reading:** a bounded reader (`dockerfile.rs`) takes stages, `COPY`/`ADD`
    with `--from`, `WORKDIR`, and `ARG`/`ENV` names. `RUN` is opaque, and
    heredoc bodies (`RUN`/`COPY`/`ADD` words starting with `<<`) are skipped.
  - **Working directories:** a stage based on an earlier stage starts in that
    stage's working directory. A stage based on an image starts in an unknown
    one, so relative destinations are withheld until an absolute `WORKDIR`.
  - **Stages:** the stages the built stage reaches through `FROM` and
    `COPY --from` are `component`s homed in the context. Each sits under the
    service, by a `contains` relation and an occurrence parent, and is named by
    the stage (`stage N` when unnamed). The built stage is the service itself.
  - **Packaging:** `COPY --from=<stage>` is `packages` from the copying stage, or
    the service, to that stage. Its label is the image destination after
    `WORKDIR`. The claim also gives the source path that destination holds
    through the built stage's own `COPY`s from the context: path arithmetic,
    honoring `.dockerignore`. Context sources stay inside the context, `ADD` is
    never mapped, and mapping is bounded: 256 copies, 64-segment paths with
    segments of at most 255 bytes, a byte-charged matching budget, and 64
    distinct builds.
  - **Opaque steps:** a stage with `RUN` gets a `scripted_build_unresolved`
    note.
  - **Not analyzed, with a note:** a build outside the repository, an
    interpolated path, a missing Dockerfile or target, and `dockerfile_inline`.
- **Traefik routes (SM10.2):** a service routes only when its own merged
  `command` holds `--providers.docker` and it mounts the Docker socket.
  - **Without a socket mount:** a note, and no routes.
  - **Exposure:** with `--providers.docker.exposedbydefault=false`, a target
    needs `traefik.enable=true`.
  - **Routes:** each `traefik.http.routers.<r>.rule` label gives `routes` from
    the proxy to the labelled service. The label is the rule, the protocol is
    `http`, and the proof is the rule, `traefik.enable`, the service port, the
    provider flag and the socket mount.
  - **Router service:** a router binds to the one Traefik service its container
    defines (the documented default). A router naming a service the container
    does not define, or a container with several services and a router that
    names none, stays unresolved with a note.
  - **Constraints:** a proxy with `--providers.docker.constraints` claims no
    routes, with a note, because constraints are not evaluated.
  - **Scope:** entrypoints are proxy configuration, not entities, and Traefik
    files are not read.
- **Catalog (`catalog.rs`, version 1):** exact image repositories after Docker
  Hub normalization: `postgres`, `mysql`, `mongo` and `redis` give a
  `datastore`; `traefik`, `adminer`, `mailpit`/`axllent/mailpit`, `rabbitmq`,
  `nats` and `kafka`/`apache/kafka` give an `application` with that technology.
  Any other image is a `reference` only.

**FastAPI and settings adapters (SM11, `fastapi` and `binding`).**
- **Binding layer:** a deterministic, bounded binding layer reads module
  top-level statements of the repository's Python packages:
  - imports (aliases, submodules, relative), assignments, classes and calls;
  - statements inside top-level `if` (as conditions) and `try` bodies.
  - **Name resolution:** a name resolves to its binding before the use site, so
    reassignment and shadowing break only the claims that depend on them.
    - Unknown: a conditional binding, a star import, and any name bound inside
      a block that is not read (`with`, `for`, `while`, `match`, `try`
      handlers, `else`/`finally`, walrus, `del`) or declared `global` in a
      function.
    - In a chained assignment, every target holds the first target's object.
    - More than 16 guarding conditions are opaque: nothing under them is
      claimed.
  - **Bounds:** 2,000 modules, 200,000 syntax nodes per module, nesting 48, and
    64 evaluation hops. Modules are read only when they mention a rule's names
    or are reached through imports.
- **Entities:** FastAPI applications, routers and database engines are
  `component`s named `module:name`, under the Python package that owns their
  file.
  - An earlier rebinding of a name keeps `module:name@L<line>`.
  - The fields each `BaseSettings` class declares are `setting` entities named
    by the field, under the package. Inherited fields stay on their declaring
    class; inheritance is read 16 deep.
  - A field's variable is unknown under:
    - class keywords;
    - a non-call or splatted `model_config`;
    - an inner `Config`;
    - `alias_generator`;
    - an alias in the annotation or default;
    - a non-literal `env_prefix`.

    A settings instance comes only from an argument-less constructor.
- **Registration:** `X.include_router(R, prefix=…)` is `registers` X → R.
  - **Label:** the literal include prefix plus R's own `APIRouter(prefix=…)`. A
    settings default counts as literal only when all of these hold (names only;
    values are never read):
    - the field has no validator, and neither it nor its variable is sensitive;
    - nothing may set the variable: no service carrying the code (its
      `environment`, tracked `env_file`s or image `ENV`), no `env_file` of the
      class, and no tracked `.env` in the module's directory or above;
    - no carrying service has an untracked `env_file`, and the class has no
      non-literal `env_file` (either makes the variable unknown). A non-literal prefix keeps
    the relation without a label, with a note.
  - **Conditions:** an enclosing `if settings.F == "v"` (or `!=`) is
    `environment_equals` on F's variable (`env_prefix` applied), but only when
    F has no default (or `None`) and no validator, so an unset variable cannot
    satisfy it.
    - Any other condition is an `expression`. Its string literals are blanked
      when it mentions a sensitive name.
    - Conditions that contradict each other, or more than 16 of them, withhold
      the claim with a note.
- **Serving:** `app.frontend(path, directory=D)`, or a `StaticFiles` mount, is
  `serves` from the app to the stage that fills D's image path. Literal
  `Path(__file__)` arithmetic gives D. The service's image must hold the app's
  module, through its context copies (SM10.2), and the service's command or
  entrypoint must run Python (`python`, `fastapi`, `uvicorn`, `gunicorn`,
  `hypercorn`, `granian`, `daphne`). The relation is placed in that service's
  context and carries the statement's conditions.
- **Binds:**
  - A settings field `binds` to each Compose service that runs Python, whose
    image holds the settings module, and whose environment declares the field's
    variable
    (case-insensitive unless `case_sensitive=True`). It is placed in that
    context and labelled with the variable as declared.
  - An engine created from `create_engine(str(settings.F))` `binds` to F's
    setting.
  - A field validator is an `unanalyzed_transformation` note on its setting.

**Next.js routes (SM14.1, adapter `nextjs`, full tier).**
- **Apps:** an npm package (SM06.1) whose `package.json` has `next` in
  `dependencies` or `devDependencies`. The routers are chosen separately, like
  Next.js does: `app/` if present at the package root, else `src/app/`, and the
  same for `pages/`. Files inside a nested package belong to that package, never
  to the outer app.
- **Routes:** each route is a `component` named by its URL pattern and owning its
  file. The package `contains` it and `registers` it, with the pattern as the
  label. Its detail says what it is:
  - **App-router route files:** `page` and `route` files with extension `tsx`,
    `ts`, `jsx` or `js`. Route groups `(x)` are left out of the path. Dynamic
    segments keep their spelling (`[id]`, `[...slug]`, `[[...slug]]`).
  - **Pages-router files:** `index` names its folder, and `api/**` files are API
    routes.
  - **Route handler methods:** taken from top-level `export` lines at column 0.
    A small lexer skips comments, strings and template literals. These forms
    count: `export (async) function GET`, `export const GET =`, and
    `export { handler as GET }`, including lists over several lines.
    - **Possibly incomplete:** an `export *`, an unclosed list or a file over
      512 KiB leaves the set open. The detail then adds "other methods may be
      re-exported".
    - **No method found:** the detail says "methods not declared".
  - **One file per pattern:** when two files give the same pattern, the first in
    path order wins.
- **Not routes:**
  - private folders `_x`;
  - parallel-slot content `@x`;
  - `layout`, `loading`, `not-found` and other special files;
  - metadata files;
  - `_app`, `_document`, `_error`, `404`, `500` and `*.d.ts`.
- **Withheld, with notes on the package:**
  - **Intercepting routes** `(.)`, `(..)`, `(...)`: `intercepting_route_unresolved`.
  - **`basePath` or `i18n`** named in `next.config.*`: `route_prefix_unresolved`. Registrations then carry no label, because
    the label is the claimed URL path.
  - **`pageExtensions`, or a config file that exists but was not read** (a link,
    oversized, or not kept): `route_files_unresolved`, and no routes are
    claimed. `next.config.*` files are kept early with the declaration files.
  - **A path that cannot be a label** (over 256 bytes, edge spaces or control
    characters): `route_path_unrepresentable`, and that route is not claimed.
  - **A `middleware.*` file** at the root or in `src/`: `middleware_unanalyzed`.
    Its rewrites and redirects are not claimed; the routes stay.
- **Bounds:** 4,096 routes per app, 512 KiB scanned per file, and 16 citations
  per route. Each file is scanned by at most one app. Inventory scanning across
  apps is capped, with an `analysis_budget` note. The adapter
  shares the full tier's budget after the Python adapters.

**Express and Fastify registration (SM14.2, adapters `express` and `fastify`, full tier).**
- **Packages:** npm packages (SM06.1) with `express` or `fastify` in
  `dependencies` or `devDependencies`. Their JavaScript and TypeScript modules
  are read with the pinned tree-sitter grammars, never executed.
  - **One program for the whole repository:** a module reached from several
    packages is read once.
  - **One container per component:** the deepest package holding its module.
  - **Not read:** `node_modules`.
- **Reading:**
  - Top-level imports (ESM default, named and namespace; CommonJS `require`,
    destructured and inline);
  - bindings, function declarations and expression statements;
  - exports (`export default`, `export { … }`, `module.exports`, `exports.x`);
  - the bodies of functions registered as Fastify plugins, one level, with the
    first parameter as the plugin instance.
  - Relative specifiers resolve like Node and TypeScript: extensions,
    `.js` → `.ts`, and `index` files. Bare and aliased specifiers are not
    followed.
- **Components:** named `<file>:<binding>`, each owning its module file and
  contained by its package:
  - `express()` creates an app; `Router()` and `express.Router()` create routers;
  - `Fastify()` creates an instance;
  - a function registered with `register` is a plugin, named by its name, or
    by `line N` when it is anonymous.
  - `fastify-plugin`'s `fp(f)` is `f`, and a `prefix` given to it is ignored,
    as Fastify ignores it.
  - `var app = module.exports = express()` both binds and exports `app`.
  - An anonymous export is named `default`. A factory inside a chain takes the
    binding's name.
- **`registers`** from registrar to mounted component: `.use([prefix,] router…)`
  and `.register(plugin[, { prefix }])`.
  - The label is the literal prefix.
  - A computed prefix registers without a label and gets
    `route_prefix_unresolved`.
- **Endpoints:** `get`, `post`, `put`, `delete`, `patch`, `options`, `head`,
  `all` with a handler argument (Express's one-argument `app.get(name)` reads a
  setting), and `.route(path).get(…)`. They go into the component's detail (a
  count and the methods), not into separate entities, as with FastAPI in SM11.
- **Not followed** (`registration_unresolved` on the registrar):
  - routers returned by calls of repository code;
  - dynamic `import()`;
  - plugins nested more than 16 deep.

  Static mounts (`express.static`) get `static_root_unresolved`: the folder
  depends on the running process.
- **Bounds:**
  - 1 MiB and 200,000 syntax nodes per module;
  - expression nesting of 64, counted across nested function bodies;
  - for the whole run: 4,000 modules, 2,000,000 evaluation steps, and an
    evaluator recursion of 512;
  - import chains 256 deep;
  - 4,096 endpoints per component.

  Spent bounds add an `analysis_budget` note. The adapters run after `nextjs`,
  on the remaining full-tier budget.

**Same-origin client calls (SM14.3, adapter `openapi_client`, full tier).**
- **Server routes:** FastAPI route decorators (`@router.get("/x")` and the
  other HTTP verbs; adapter `fastapi`, now version 2) add each app's and router's
  endpoints to its detail, for example "FastAPI router · 5 routes (GET, POST)".
  - A route table joins them with the registration tree: mount prefixes and
    conditions, depth 16, at most 65,536 routes and 200,000 walk steps.
    Spending those bounds adds an `analysis_budget` note.
  - A registration with an unknown prefix leaves its subtree out, and a router
    that would mount itself again is not walked.
- **Generated clients:** a package module whose first 512 bytes carry a
  generator header: "auto-generated by @hey-api/openapi-ts",
  `openapi-typescript-codegen`, or "Generated by orval".
  - Each object literal with a literal root-relative `url`, plus a `method`
    or the HTTP verb of the call taking it, is an operation.
  - At most 4,096 per package.
- **Base URL:** the package needs exactly one configuration,
  `X.setConfig({ baseURL | baseUrl })` or `OpenAPI.BASE = …`. It must be in a
  module the build bundles: for Vite, reachable by static imports from
  `index.html`'s module scripts; without that entry, anywhere in the package.
  It is evaluated over literals, `import.meta.env.NAME`, `??` and `||`.
  - **`NAME`:** a value is established only when nothing can replace it:
    - `NAME` starts with `VITE_`;
    - a stage `ARG NAME=` default (empty or root-relative) is declared before
      the first `RUN` after the package is copied. An existing environment
      variable wins over `.env` files in Vite, and their values are never read;
    - no `ENV NAME` is in the stage chain, no `RUN` mentions `NAME`, and no
      compose `build.args` sets it (or is unreadable);
    - the package's `vite.config.*` names neither `define` nor `envPrefix`.

    Anything else is unknown.
  - **The stage:** the one stage copying the package directory that a server
    `serves`.
- **Calls:** an empty or root-relative result is same-origin.
  - Each operation is matched against that server's route table, indexed by
    method and segment count: segments equal, and `{param}` on either side
    matches one non-empty segment.
  - Parsing and matching share a budget across packages: 64 MiB parsed and 20
    million comparisons, with an `analysis_budget` note.
  - The `calls` relation runs from the package to each component reached,
    labelled with the operations' common path (cut on a character boundary)
    and protocol `http`.
  - Conditions: an unconditional matching route makes the call unconditional.
    Otherwise the call is listed once per distinct condition set.
  - Its proof: up to 12 operations, the route's decorator, the configuration
    and the `ARG`.
- **Withheld, with notes on the package:**
  - **`base_url_unresolved`:** no configuration or several; no serving
    server or several; another origin; unknown values.
  - **`call_unmatched`:** operations that match no single component.

**Swift references inside a module (SM23, adapter `swift_references`, full
tier).** Inside one Swift module there are no imports between files. What ties
a folder to the code it uses are type references.
- **What resolves:** the legacy graph's syntax resolution (`swift_index`).
  That means explicit nominal type annotations, inheritance and extensions,
  each resolved to a unique visible top-level declaration of a statically
  observed SwiftPM or Xcode target, synchronized folders included.
- **Architecture mode:**
  - safety time limits (60 s, 5 s) instead of 3 s and 100 ms;
  - resolution within the referencing file's own module only, so a
    reference to another module's type is left to the manifests'
    `references`, as for v1's package-level dependencies.
- **Relations:** one `references` relation per owner pair. Its proof cites,
  for up to 16 references, the reference ("uses type T") and the declaration
  it resolves to ("declares T"). `evidence_count` counts every distinct site.
- **Withheld, counted in plain-word notes:** shadowed and ambiguous names, SDK
  and package types, references in modules with unread files, conditional
  compilation, macros, member lookup, and unknown target membership. Unread
  Swift files are reported as unavailable, which withholds their module's
  resolution.
- **Remote Swift packages** (adapters `swiftpm` and `xcode`): `.package(url:)`
  and `XCRemoteSwiftPackageReference` become `external_endpoint` entities.
  - The entity's name is the URL's last segment, its detail the version
    requirement in words ("Swift package · up to next major from 2.6.0"), and
    its `reference` the URL.
  - A target that links a product (`packageProductDependencies`, or
    `.product(name:, package:)` matching the package identity) has a
    `references` labelled with the product. A SwiftPM package whose targets
    name no product links it from the package.

**Cloudflare Workers (SM24, adapter `cloudflare`, full tier).**
- **The context:** each `wrangler.json`, `wrangler.jsonc` (comments and
  trailing commas allowed, in either order) or `wrangler.toml` that was read,
  and whose Worker is shown, is a `cloudflare` context, named by its `name`.
- **The Worker:** an `application` homed in the context. It owns the folder
  of `main`, or `main` itself when it sits beside the configuration. A `main`
  that isn't a listed file means no Worker and no context, with a note.
- **Durable Objects:** each `durable_objects.bindings[].class_name` is a
  `component` under the Worker, owning the script in the Worker's folder that
  exports the class (a line opening with `export class Name` or `export
  default class Name`, so a commented-out declaration doesn't count). The
  binding's own `class_name` line is a second proof step. A class found
  nowhere, or one bound from another Worker (`script_name`), is a note.
  - **The bound:** the first 256 bindings per Worker are read, and the rest
    are counted in an `analysis_budget` note. Exported classes are read once
    per run, so lookups are linear.
  - **A class in `main`:** its component owns the entry file, as Express
    components own their module file (SM14.2).
- **The detail:** "Cloudflare Worker", then the `vars` names (never their
  values), `workers.dev`, and `routes`.
- **Calls:** calls from client code to Workers are deferred: none is drawn,
  even with a literal address. A `calls_unresolved` note on the Worker says
  so.
- **The npm package beside it:** a wrangler configuration beside a
  `package.json` makes that npm package an `application` that owns its
  directory, even when it is private with no `bin`, `main` or framework. So
  does an `index.html` that loads a module script, unless the package
  declares `main`, `module` or `exports` (a library with a demo page stays a
  library).

**Standalone Dockerfiles (SM25, adapter `docker_image`, full tier).** A
Dockerfile that no Compose service builds is still an image.
- **Which:** `Dockerfile`, `Dockerfile.<x>`, `<x>.Dockerfile` or
  `Containerfile`.
  - **Skipped:**
    - one a Compose service builds (read or not);
    - one a Skaffold artifact builds (its `docker.dockerfile`, relative to its
      context), or one directly in an artifact's build context (a profile may
      select it);
    - one under `node_modules`, `vendor`, `third_party`, a test folder
      (`test`, `tests`, `testdata`, `e2e`) or a hidden folder. Hidden folders
      hold dev environments (`.devcontainer`, `.codesandbox`, `.github`).
  - **The bound:** at most 256 images, with a note.
- **The context:** each is a `dockerfile` context, named and keyed by its path.
- **The image:** an `application` homed there.
  - **Its name:** the built stage's (or its bases') literal `LABEL
    org.opencontainers.image.title`, or else its folder (the repository's name
    at the root).
  - **Its detail:** "Docker image · runs <program>": the first word of
    `ENTRYPOINT`, or else `CMD`, and a script or path right after it
    (`node server.js`). Options and other arguments are never published,
    since they may be secrets. Docker's rule applies: an `ENTRYPOINT` resets a
    `CMD` inherited from a base stage.
  - **Its reference:** the external base image.
  - **What it owns:** the Dockerfile, plus each copied path that no package
    owns (at most 64).
- **Stages:** the stages the build reaches through `FROM` and `COPY --from` are
  `component`s under the image, as for Compose builds. `COPY --from` between
  them is `packages`, labelled with the image path. `RUN` gets a
  `scripted_build_unresolved` note.
- **Packaging:** the build context is the Dockerfile's folder (Docker's
  default).
  - **The link:** a stage's `COPY` from the context (not `ADD`, not a glob,
    not excluded by `.dockerignore`) of a path inside the Dockerfile's folder
    that a package owns, or that holds packages, is `packages` from that stage
    (the built stage is the image) to each such package. A package counts
    only when one of its own files under the copied path survives
    `.dockerignore` (the first 64 are checked).
  - **The ignore file:** `<Dockerfile>.dockerignore`, or else the folder's
    `.dockerignore`. One that wasn't read links nothing.
  - **Its label:** the image destination, preferring a copied folder over a
    single file. With an unresolved `WORKDIR`, there is no label.
  - **Its proof:** the `COPY` line.
  - **The bounds:**
    - at most 64 packages per image;
    - 4,096 distinct sources per image, each looked up once through a sorted
      index of owned paths;
    - each with a note.
  - **Wording:** the ticket said `serves`, but PROTOCOL's `packages` ("packager
    (image) → packaged item") is the family that means this.
- **Not linked, with a note:** a `COPY` source outside the Dockerfile's folder
  (`../shared`), or one that isn't in the repository under it. It may be built
  output (`dist/`) or come from another context, so nothing is guessed.

**Supabase (SM25, adapter `supabase`, full tier).**
- **The project:** a `supabase` folder holding `config.toml`,
  `functions/<name>/…` or `migrations/*.sql` (at most 16 projects).
- **The context:** a `supabase` context, keyed by `config.toml` (or the folder
  when there is none).
- **The application:** "Supabase", or `config.toml`'s `project_id`. It owns the
  folder, with detail "Supabase project · N edge functions · M migrations".
- **Edge functions:** each `functions/<name>/` with an `index` script is a
  `component` under the application, owning its folder. A name starting with
  `_` or `.` is shared code, not a function. At most 256.
- **The database:** with migrations, a `datastore` "Postgres" under the
  application, owning `migrations/`.
  - **Its detail:** the tables the migrations create, in file then statement
    order, after `drop table` and `alter table … rename to`. Never included:
    temporary tables, commented-out statements, and statements inside
    dollar-quoted function bodies.
  - **Views:** they count as part of the database, but aren't listed.
  - **Names:** `public.` is dropped, and other schemas stay (`ingest.venues`).
- **`reads`/`writes`:** from a function to the database, only through a proven
  binding in the same script, and only for literal statements naming a table
  or view the migrations create. The label lists the tables. The proof cites
  up to 16 statements, and `evidence_count` counts all of them.
  - **postgres.js (`npm:postgres`):** a tagged template whose tag is a client
    created by the imported `postgres(…)` from
    `Deno.env.get("SUPABASE_DB_URL")` (or that `?? ""`). Supabase gives each
    function that URL for its own database. Options may not change where the
    client connects: a second argument must be an object literal with none of
    `host`, `hostname`, `port`, `path`, `database`, `db` or `socket`. The URL
    and the client may pass through:
    - `const`s, or `let`s never reassigned;
    - local functions whose every `return` gives them;
    - parameters of a named, unexported function that every call fills with
      them;
    - `sql.begin` callbacks (a transaction) and `sql.reserve()`.

    Names resolve by scope, so shadowing is respected. The scopes are blocks,
    `switch` bodies, functions (generators included), loops and `catch`, each
    indexed once. These are not followed:
    - patterns and `var`;
    - loop variables, and anything assigned (destructuring and `for (x of …)`
      included);
    - a function used other than by being called (exported, passed, `{ run }`).
  - **Statement tables:** `insert into`, `update` (not `do update` or
    `for update`), `delete from`, `merge into` and `truncate` write. `from`,
    `join` and `using` read, except a function call (`from jsonb_each(…)`),
    `extract(… from …)` and `distinct from`. Common table expressions aren't
    tables.
  - **supabase-js:** `.from("table")` then `select` (read) or
    `insert`/`upsert`/`update`/`delete` (write), on a client created by the
    imported `createClient(Deno.env.get("SUPABASE_URL"), …)`. `storage.from`
    is a bucket, not a table.
  - **Not linked, with one note per function:** a statement with a computed
    table, one naming no migration table, a tagged template whose local tag
    isn't a proven client, `unsafe`, `file` and `rpc`, an unrecognized
    operation, an unread script, and work past the bound. Tags that are
    members (`String.raw`) or imports (`html`) are other templates and aren't
    counted. Test scripts (`*_test.ts`, `*.test.ts`) are not read.
  - **Each proof step:** it names that statement's own tables.
- **The bounds:**
  - 1 MiB and 200,000 syntax nodes per script;
  - 2,000,000 resolution steps per script, and 50,000,000 per run;
  - 20,000 SQL tokens per statement, and 2,000,000 per migration (with a
    note);
  - 2,048 tables.
- **Declarations:** a Supabase project's `config.toml` and migrations are
  declaration files (read first).
- **Not mapped:** GitHub Actions and Cloud Run scripts.

**Python imports (SM22, adapter `python_imports`, full tier).** The
dependency lens's `imports` for Python, from the legacy graph's static
resolution (`python_index`).
- **What resolves:** module-level `import` and `from` statements to exact
  repository modules and regular packages. That includes relative imports,
  the nearest package boundary, and literal Hatch and setuptools roots in
  `pyproject.toml`.
- **What is withheld:**
  - imports inside functions, classes, conditions or `try` blocks;
  - dynamic loaders (`importlib`, `__import__`);
  - built-in and installed packages;
  - imports through a package whose `__init__.py` the resolver can't follow:
    one with a star, conditional, dynamic or nested import, a changed import
    path, or one that wasn't read;
  - projects whose packaging isn't read: `setup.py`, `setup.cfg`, Poetry, or a
    build backend other than Hatch or setuptools.

  Each is counted by code in a note, in plain words that name the unit
  (imports, Python files or `pyproject.toml` files).
- **Owners and relations:** as for web imports, below. Each file belongs to its
  owner by the ownership rule, and there is one `imports` relation per owner
  pair, with no conditions. Its proof cites up to 16 statements, each the line
  of the statement, and `evidence_count` counts all of them.
- **Architecture mode:**
  - the 3 s scan and 100 ms per-file parse limits are replaced by safety
    limits (60 s, 5 s), so the deterministic byte, record, node and resolution
    budgets decide what is read;
  - only content that was read is parsed;
  - an unread module still resolves as a target.
- **Budget:** it gets what the web imports leave of the full tier's budget.
  When the publication is too large, both import adapters are left out
  together, each with an `analysis_budget` note.

**JavaScript and TypeScript imports (SM14.4, adapter `web_imports`, full tier).**
The dependency lens's `imports`, from the existing web resolution ("Web syntax
and static local resolution" above) in an architecture mode.
- **Owners:** every file belongs to its owner by the ownership rule, using every
  entity of the full tier so far. Route and router components own their files,
  and the rest belong to packages and source groups.
- **One relation per owner pair:**
  - Joins two different owners, with no conditions.
  - Its proof cites up to 16 import statements, each the line of the
    statement's specifier. `evidence_count` counts all of them.
  - Code imports only: ES imports, including type-only, CommonJS file inputs
    and HTML module scripts. A JavaScript import of a stylesheet counts.
  - **Literal dynamic imports (SM24):** `import("./x.js")` with one string
    argument, or a template with no substitution, resolves like a static
    import (query suffixes included). Comments beside it (`/*
    webpackChunkName: … */`, `/* @vite-ignore */`) aren't arguments. A
    computed target (a `${…}` template,
    a variable, or a second options argument) is counted in a note. The
    legacy dependency graph still leaves every dynamic import out.
  - **Web pages (SM24):** an HTML file that loads a module script is a
    `component` named after the file, with detail "Web page". It owns the
    file and sits under the file's owner, unless that owner is the
    repository, which holds only folder groups. Its script imports start
    from the page.
  - Excluded: CSS `@import` and `url()`, HTML stylesheets and assets, `?raw`
    and `?url` inputs, and module URLs.
- **Architecture mode:** unlike the dependency graph, which keeps its
  documented subset:
  - **Solution-style configurations:** a file outside the nearest
    `tsconfig.json` scope resolves under the one referenced project whose scope
    includes it, as TypeScript 3.9+ does. References are not inherited through
    `extends`. More than one including project is `web_configuration_ambiguous`.
  - **`compilerOptions.plugins` is ignored:** language-service plugins run in
    the editor and do not change resolution.
  - **Scope patterns:** several `*` in one `include`/`exclude` segment, each
    matching any characters except `/`.
  - **Extension search** applies to names with a dot (`./tag.controller`), as
    in TypeScript, after the exact file.
  - **No time budgets:** the scan and file time budgets (3 s, 100 ms) are
    replaced by safety limits (60 s, 5 s), so the byte, record, node and
    resolution-work budgets decide what is read, and the result does not
    depend on the machine's speed.
- **Withheld:** everything the resolution withholds, counted by code in notes
  (for example `unresolved_relative_imports`, `web_configuration_unsupported`),
  with the count and the resolution's message.
- **Inventory:** contents are kept in this order: declarations first (now also
  every `tsconfig*`/`jsconfig*` JSON), then source code (web sources and JSON,
  Python, Swift, Rust, Go), then everything else. Large binaries cannot crowd
  out sources, up to the profile's total (512 MiB in the app).

**Kubernetes, Skaffold and Kustomize (SM16.1, adapter `kubernetes`, full tier,
deployment declarations).**
- **Contexts:**
  - **`skaffold`:** one per `skaffold.yaml`/`skaffold.yml`, with its `kind:
    Config` documents.
  - **`kustomize`:** one per Kustomization its configs deploy (v3
    `manifests.kustomize.paths`, v2 `deploy.kustomize.paths`).
  - **`kubernetes`:** one per raw manifest file (`manifests.rawYaml`,
    `deploy.kubectl.manifests`; patterns are not expanded).

  Both of the latter have the Skaffold context as `parent_id`.
- **Root Kustomizations:** a Kustomization no other Kustomization includes
  (`resources`, `components`, `bases`) and no Skaffold config deploys is its
  own context, with no parent. `kind: Component` files are never contexts.
- **The default:** the first Skaffold file's first config's first manifest
  context is `is_default: true`, so the map opens on what `skaffold run`
  deploys. Profiles are not evaluated.
- **The literal Kustomize subset:** a Kustomization is read only when its keys
  are `apiVersion`, `kind`, `metadata` and `resources`, with `components`
  absent, null or empty.
  - `resources` are relative YAML files, or directories holding one
    Kustomization (a base, read the same way; its file joins `inputs` after its
    parent's).
  - Anything else (patches, images, namespace, name prefixes, labels,
    generators, remote or missing resources, cycles, nesting deeper than 16)
    withholds the whole context with an `unsupported_construct` note. A file
    beside a Kustomization is not part of it.
- **Objects** (multi-document YAML; at most 512 files and 4,096 objects per
  context):
  - **Workloads:** Deployment, StatefulSet, DaemonSet, ReplicaSet, Job,
    CronJob and Pod. Each is an entity homed in its context and named by
    `metadata.name`.
    - **Kind and technology:** from the catalog, when the pod's containers
      have exactly one catalogued image (for example `redis` → `datastore`).
      Otherwise `application`, with the image as `reference`.
    - **Detail:** the object kind and image. When the image equals a Skaffold
      artifact of the same file, it adds that the image is "built by Skaffold
      from" the artifact's context directory.
  - **Services:** a LoadBalancer or NodePort Service is an `ingress` per port,
    named `<service>:<port>`, under the one workload its selector matches. A
    ClusterIP Service is not an entity.
  - **Repeats:** an object declared twice in a context keeps the first, with a
    note.
- **`configured_endpoint` (context-scoped):**
  - **The address:** a container env literal `value` (init containers
    included) that is an address: `host:port`, or a URL, where `http` means
    port 80 and `https` 443.
  - **The Service:** the host names a Service (`name`, `name.ns`,
    `name.ns.svc` or `name.ns.svc.cluster.local`) in the same context and
    namespace.
  - **The workload:** the Service's non-empty selector matches exactly one
    workload's pod labels in its namespace.
  - **The port:** any port given is one of the Service's ports.
  - **The relation:** labelled with the env name. Its proof: the env name and
    value, the Service's name, selector and port, and the workload's labels.
  - **Withheld, with `unresolved_destination` notes on the source workload:**
    no such Service; no single selected workload; a port the Service lacks.
    A relation never crosses contexts.

**Go gRPC (SM16.2, adapter `go_grpc`, full tier, code level).** For each
Kubernetes workload whose image is a Skaffold artifact (SM16.1), the Go package
at the artifact's context directory (its non-test `.go` files) is read with
tree-sitter-go.
- **Generated code:** an aliased import of a module-local package (found
  through the nearest `go.mod`) is read for:
  - `NewXClient` constructors;
  - `RegisterXServer` functions that register `X_ServiceDesc`;
  - each `X_ServiceDesc`'s literal `ServiceName`.
- **Servers:** `alias.RegisterXServer(…)` gives an `interface` named by the
  full `ServiceName`, homed in the workload's context under the workload, with
  `contains` and `serves` (protocol `grpc`). The proof: the registration, the
  generated service and the Skaffold artifact lines.
- **Field flow** (package-scoped; fields are counted by name, across every
  struct and every top-level declaration of every file):
  - **Single write:** a field is resolved only when it has exactly one write
    in the package. A write is any of:
    - an assignment, increment or range target;
    - a keyed field of a package struct literal, or every field for a
      positional literal;
    - `&x.F` anywhere except as a recognized helper's argument.
    - **Nested structs:** writing a field that holds a package struct (by
      value or pointer, embedded fields included) also writes every field
      inside it, transitively. So does replacing a variable of a package
      struct type.
    - **Reassigned names:** any reassignment of a name (`=`, a range target,
      a redeclaring `:=`) writes every field selected through that name
      anywhere in the package.
  - **The whole package is withheld** when:
    - it writes through a pointer outside a summarized helper;
    - it imports `reflect` or `unsafe`;
    - any of its non-test `.go` files is not read;
    - a file does not parse;
    - its node budget is spent.
  - **The address field:** `helper(&x.F, "LITERAL")`, where the helper's
    syntax tree assigns `*target` once, from `os.Getenv(key)` directly or
    through a local bound once. Neither `target` nor `key` is reassigned or
    addressed. Or `x.F = os.Getenv("LITERAL")`.
  - **The connection field:** `helper(ctx, &x.C, x.F)`, where the helper
    assigns `*conn, err` once, from `grpc.NewClient(addr…)`, `grpc.Dial(addr…)`
    or `grpc.DialContext(ctx, addr…)`. Or the same call written directly.
  - **Containers:** only the env of the container whose image is the
    artifact counts. Init and sidecar containers do not.
- **Clients:** `alias.NewXClient(r.C).Method(…)`, or a local `cl :=
  alias.NewXClient(r.C)` bound once in its function, then `cl.Method(…)`.
- **`calls`:** the connection's address field must come from env `LITERAL`.
  The workload's SM16.1 endpoint for that env name names a target workload,
  whose code registers the same full service name. The relation runs from the
  client workload to that interface, in its context, protocol `grpc`,
  labelled with the methods in byte order.
  - **The proof:** the client calls, the connection and address writes, the
    endpoint's env value and Service lines.
  - **Withheld, with `call_unresolved` notes on the client:** anything else,
    including servers in other languages and colliding short names (matching is
    by full name).
- **Bounds:**
  - 256 files and 8 MiB per package, 32 MiB in all;
  - 400,000 nodes per package;
  - 4,096 client calls;
  - safety limits of 30 s and 5 s per file.

**Process launches (SM15, adapter `process_launch`, full tier).** A `launches`
relation needs every link of one chain in Swift source:
1. **The lookup:** a constant binding of a literal auxiliary-executable lookup,
   `guard let x = Bundle.main.url(forAuxiliaryExecutable: "name")` or
   `let x = …`. In a guard with several bindings, it is the `let x =` right
   before that lookup. Interpolated or escaped literals do not count.
2. **The launch:** later in the same statement list, with `x` never rebound
   there, one of:
   - `p.executableURL = x` and `p.run()` on a local `let p = Process()`. `p`
     must be bound once there and assigned once.
   - `T(label: x, …)`, where `T` is declared exactly once and has exactly one
     initializer with the call's labels. That initializer must set the
     `executableURL` of one `Process()` exactly once, from a parameter it
     never rebinds, and run it. The `Process()` is either:
     - `self.p`, a stored property;
     - `p`, a local bound once in the initializer, or else the property.

   **Rebindings:** these all count: `let`/`var`, optional bindings, any name in
   a pattern (tuples, `case let`, `for`), closure and function parameters, and
   capture-list names.

   **Through a deferred `let` (SM26):** `x` may instead reach `T(label: e, …)`
   through a local `e`. All of these must hold:
   - **Assigned once:** later in the lookup's statement list, `x` is assigned
     once, as `e = x`, or at one position of a tuple assignment
     `(…, e, …) = (…, x, …)`.
   - **Declared earlier:** `e`'s nearest declaration before the lookup, in the
     statement lists enclosing it within the same function or closure, is a
     `let` with no initializer (`let e: URL` or `let e: URL, d: URL`). A `let`
     is assigned at most once on any path.
   - **Never rebound:** `e` isn't rebound anywhere after its declaration.
   - **The call:** it runs after the assignment on its path, meaning in the
     statements after the assignment or after each enclosing statement up to
     the declaration's list. Loops and closures there count. These are not
     followed:
     - a call in another branch;
     - an assignment inside a closure;
     - a call past the point where the assigning path leaves: after a level
       whose later statements hold a `return`, `throw`, `break` or
       `continue`, and anything past a `guard`'s `else`.
   - **Bounds:** both climbs, to the declaration and through the call region,
     stop at 64 enclosing levels and are charged to the lookup's work budget.

   The other branches may assign `e` something else. `launches` claims that
   the launch exists, not that every path takes it. The proof adds the
   assignment and the declaration.

   **Uniqueness of `T`:** one linear pass over the text of every Swift file
   counts each name after `class`, `struct`, `actor`, `enum`, `protocol`,
   `typealias`, `func`, `let` or `var`, and after `extension`. The counts must
   equal what was parsed: one declaration, and every extension read. Names
   over 256 bytes, or a Swift file not kept, withhold the claim.
3. **The target:** exactly one declared Cargo binary named `name`. A binary's
   name is the executable it produces.
4. **The source:** exactly one target compiling the file: an Xcode target
   through its Sources phase or a synchronized folder, or a SwiftPM target by
   its folder. Any of these makes the file uncertain, which withholds the
   claim:
   - a synchronized folder with exceptions or explicit file types;
   - a SwiftPM manifest that names `exclude` or `sources`, or has versioned
     siblings.

**What it records:**
- **The proof** cites each link: the lookup, the call, the initializer, the
  process, `executableURL`, `run()`, the target membership and the binary's
  declaration.
- **Syntax errors:** a file with one elsewhere is still read; the lookup's
  statement list and the initializer's type declaration must be error-free.
- **Withheld, with notes:** `launch_unresolved` (no chain followed),
  `launch_target_unresolved` (no or several binaries), `launch_source_unresolved`
  (no or several compiling targets).
- **Bounds:** 32 MiB of Swift parsed; 200,000 nodes per file, which also
  covers the initializer checks; 256 lookups; 4 million nodes walked following
  them; 500,000 membership steps, with duplicate list entries removed. Past
  the membership cap, no launch is claimed.

**Script phases (the `xcode` adapter, since SM15):** every shell-script build
phase carries a `scripted_build_unresolved` note with itself as the subject.
The phase runs a script Atlas does not analyze, so what it builds or embeds at
its declared outputs stays unresolved.

**Target folders (the `xcode` adapter, version 2 from AM3):** a target owns
its synchronized folders and, when it is an application or library, the
folders its Sources phase alone compiles from. Classic projects list files
through PBXGroups, so without this their targets owned nothing.
- **The folder:** the first path segment below the project's root (the
  directory holding the `.xcodeproj`), reached through Sources phase → build
  file → file reference → its location from the main group. Files directly in
  the root, and `.xcodeproj` or `.xcworkspace` segments, give no folder.
- **Ambiguity:** a folder that another target of the same project also
  compiles from (test bundles included), or that holds, equals or lies in any
  target's synchronized folder, belongs to no target. A localized file (a
  `PBXVariantGroup`, which has no path of its own) counts in the folders of its
  variants' files. Test bundles and other non-system targets never take
  Sources-phase folders (they keep their synchronized ones), so their folders
  keep their own cards. The rule is per project: two projects may each claim
  a folder (the owner rule then picks the smallest ID).
- **Bounds:** 500,000 steps per project. Past them, targets keep only their
  synchronized folders and the project gets an `analysis_budget` note. Nothing
  is derived when the project sets its own directory (`projectDirPath` or
  `projectRoot`). More than 256 folders are truncated with an
  `owned_paths_truncated` note on the target.
- The target's group then sits inside it (`structure` version 5). On Atlas's
  own map since OG7 (`Atlas/Models` and `Atlas/Views` are synchronized
  folders), the `atlas` application card holds those two folders; `Atlas`
  itself holds synchronized folders, so it belongs to no target and its own
  files (`AtlasApp.swift`, `Info.plist`, the assets, `Resources/elk`) are in
  an `Atlas` folder group beside the card.

**Coverage** `{id, entity_id, adapter, status, declarations, relations, notes, omitted_notes}`
- `status` is one of `supported`, `partial`, `unsupported`, `excluded`.
- `notes` hold at most 64 entries and are unique. Each is
  `{code, message, path?, subject_id?, evidence_ids}`:
  - `code` matches `[a-z][a-z0-9_]{0,63}`. Examples: `unresolved_destination`,
    `excluded_input`, `ignore_rule_repository_local`,
    `scripted_build_unresolved`, `unanalyzed_transformation`,
    `unsupported_construct`, `budget_omitted`, `evidence_truncated`,
    `owned_paths_truncated`.
  - `message` is 1–512 bytes.
  - `subject_id` is an entity or relation ID, which must resolve.
  - `evidence_ids` hold at most 16, sorted and unique.
  - Notes sort by `(code, message, path, subject_id)` in raw bytes, an absent
    field sorting first.
- `omitted_notes` counts notes past the 64.

**Occurrence** `{id, entity_id, context_id, parent_entity_id?}` places an entity in
a context, optionally under a parent.
- There is at most one occurrence per `(entity_id, context_id)`.
- The parent must have an occurrence in the same context. Parent links form a
  forest within each context.
- An entity with no occurrence is context-independent. SM07 chooses which
  occurrence a scene shows.

**Context scope (SM05 `children`, SM07 scenes).** A scene has at most one
context:
- the given `context_id`;
- otherwise, for `children` and focus scenes, the entity's home context;
- otherwise, none.

With a context, the scene contains:
- unhomed entities that have no occurrence;
- entities homed in the scene context that have no occurrence;
- entities with an occurrence in the scene context.

An entity whose occurrences are all in other contexts is outside the scene.

With no context, the scene is the whole repository: it contains every entity.
- This amends the SM03 text, decided at SM07 on October 13.
- The SM03 text resolved a missing context to "the default context of the
  scene's deployment kind", which was never defined. Under the rule above, a
  repository-wide overview would have dropped every workspace member and every
  Xcode target.
- The app's first overview uses the publication's single default context when
  there is exactly one.

Within the scene, an entity's parent is:
1. its `contains` container;
2. otherwise, its occurrence parent in the scene context.

A relation with one end outside the scene is not drawn. SM07 lists it in the
scene's `external_relations` and in the outline.

**Selection rules for SM07 (frozen here, no role field):**
- **Systems:** the entities in scope of kinds `application`, `library`,
  `datastore`, `channel`, `external_endpoint` and `ingress` that have no
  ancestor of those kinds under the scene's parentage. If there are none, the
  system is the repository.
  - An `ingress` under a system is not itself a system, so it is shown as a
    marker on that system's card (§3.1).
- **Loose folders (AM2):** an overview also draws, as cards, the
  `source_group`s that are the repository's direct children in the scene
  (`contains` from the repository) when no system holds them, they aren't
  peripheral (preview rank 5) and they aren't thin. A folder is thin when an
  `xcode` context's `.xcodeproj` lies directly in it and every folder left in it
  is peripheral (a wrapper around an Xcode project whose target took its own
  folder, as pixel-pane's `PixelPane/PixelPane.xcodeproj` beside
  `PixelPane/PixelPane`), or when its `file_count` equals the sum of its
  peripheral child folders' (zero: its packages took every file). Systems and
  loose folders are listed in `id` order.
  - **The repository's card** comes last and holds what is left of the
    repository's inside that can own files: peripheral and thin folders, folders whose
    package is outside the scope (their parent isn't a scope member), and any
    other parentless entity owning paths (an Xcode test target). It is drawn
    only when it holds something, it is never omitted past the card limit, and
    when it shares a system's name it is the one qualified ("· repository").
  - With no systems, the same rule applies: loose folders are cards and the
    repository's card holds the rest. With nothing loose either, the
    repository's card alone holds its whole inside, as before.
  - Context overviews use the scene's own parentage, so a folder whose package
    lives in another context is held by the repository's card.
- **Previews** rank a system's children as follows (SM19; the inspector's
  "contains" list uses the same order):
  1. targets of a `registers`, `serves` or `builds` relation from the system;
  2. children with a relation that crosses the system's boundary;
  3. other children but build steps and peripheral folders;
  4. build steps;
  5. peripheral folders: the root's own files (`dir:Lg`) and folders whose last
     path segment starts with `.`, is `assets` or `docs` (any case), or ends in
     `.xcodeproj` or `.xcworkspace` (AM2).

  Within a rank, more `source_file_count` first, then more `file_count` (absent
  counts are 0), then by `id`. Hidden children ("+N more") keep `id` order. A
  name is never a role: it only orders previews.
- **Opening view** (SM19, AM2): an overview whose cards are exactly one
  system plus at most the repository's card opens on that system's focus scene
  (with no systems, the repository's), with the overview one step back:
  - while that inside holds exactly one card, that card's (an Xcode target
    whose one folder holds everything opens on the folder);
  - only when that scene has two or more cards.
  - A system beside loose folders opens on the overview, where the folders are
    cards (before AM2, a tooling-only root `package.json` opened on the
    repository's inside).
  - The choice is made again for each publication until the user navigates,
    and when a context is chosen.
- **The repository's inside** (MR1) is what its overview card holds (AM2):
  the folders and path-owning entities no other card shows. Its focus scene,
  outline and inspector's "Contains" list those members and nothing the
  overview draws beside the card, so opening the card shows its previews. A
  card beside it (a system, or a loose folder the card doesn't hold) is
  outside the group: one a held member relates to is a boundary port, so no
  connection the overview draws from the card vanishes inside it, and a
  relation between two cards beside it isn't drawn there. The overview's
  outline lists the repository last with those members. With no systems and
  nothing loose, the card alone holds everything the repository holds (its
  children and every member with no scene parent), and so does its inside; when
  no repository card is drawn (every root file is some package's), its inside
  is that whole set too, so the repository can still be opened.

### Identifiers, paths and text

**Adapter IDs** match `[a-z][a-z0-9_]{0,31}`. For example: `atlas`, `structure`,
`compose`, `dockerfile`, `traefik`, `cargo`, `swiftpm`, `xcode`, `npm`, `python`,
`fastapi`, `binding`, `catalog`, `cloudflare`, `docker_image`, `supabase`.
- `relation`, `evidence`, `coverage` and `occurrence` are reserved.
- `adapters` are sorted by `id`. Every record's `adapter` must be listed. `version`
  is 1–65,535.

**Entity and context IDs** are adapter-defined stable keys `<adapter>:<local>`:
- `<adapter>` equals the record's `adapter`;
- `<local>` matches `[A-Za-z0-9_.:-]+`;
- at most 4,096 bytes;
- repository-relative, never containing a project UUID or an absolute path.

Byte-safe parts are unpadded base64url of redacted text. Adapters switch to a
hashed local part when the key would pass the budget. IDs compare by bytes.
Nothing may reference another publication's ID without its `publication_id`.

**Derived IDs** are recomputed by both validators; a mismatch is
`derived_id_mismatch`. `H(tag, f…)` is the lowercase hex SHA-256 over, for the tag
and then each field, an 8-byte big-endian byte length followed by the UTF-8
bytes. An absent optional field is encoded as zero length, which is distinct
because present text is never empty.
- Relation `id` = `relation:` + `H("atlas.relation.v1", adapter, family, source, target, context_id, label, protocol, canonical(conditions))`. Independent proofs by different adapters stay separate records.
- Evidence `id` = `evidence:` + `H("atlas.evidence.v1", path, digest, start, end)`, where `path` is the encoded form and integers are minimal decimal ASCII.
- Coverage `id` = `coverage:` + `H("atlas.coverage.v1", adapter, entity_id)`.
- Occurrence `id` = `occurrence:` + `H("atlas.occurrence.v1", entity_id, context_id)`.

**Paths** are unpadded base64url (RFC 4648 §5) of the raw bytes, in canonical
encoding: no padding, no trailing nonzero bits, no `+` or `/`. Raw paths:
- are 1–4,096 bytes;
- contain no NUL;
- do not start with `/`;
- have no empty, `.` or `..` component;
- have no component equal to `.git`, ASCII case-insensitive.

The root `""` is allowed only in the `owned_paths` of the repository and of
`application` or `library` entities (a package declared at the repository root). Paths sort and
compare as raw bytes, and ownership tests `file == p || file starts with p + "/"`
on bytes.

**Text** rules apply to names, labels, details, references, technology labels,
claims, messages, subjects and values:
- **Forbidden scalars:** U+0000–001F, U+007F–009F, U+2028, U+2029, U+202A–202E and
  U+2066–2069. These are explicit ranges, not category lookups.
- The first and last byte is not `0x20`.
- Present text is never empty, except `value`. Names are 1–256 bytes.
- All equality, uniqueness, sorting and prefix tests use UTF-8 or raw bytes, never
  Unicode canonical equivalence.

Producers turn raw names into text with `sanitize_text(bytes, limit)`:
1. lossy UTF-8, replacing each maximal invalid subpart with U+FFFD;
2. forbidden scalars become U+FFFD;
3. strip U+0020 at both ends;
4. an empty result becomes U+FFFD;
5. truncate at the last scalar boundary within the limit.

**Redaction** is checked in every text field; a match is `unredacted_credential`.
Producers apply `redact(text)` first. All scanning is on bytes, and "whitespace"
means space, tab, LF or CR.

- **URL userinfo.** After each `://`, the authority runs to the first `/`, `?`,
  `#` or whitespace. A `${…}` span (nested braces counted) is skipped as opaque
  while scanning. If the authority contains an `@` outside such spans, everything
  from its start through its last such `@` is userinfo. Username-only userinfo
  counts. `redact` removes it.
- **Sensitive query values.** After each `?`, `&`, `#` or `;`, the name runs to
  the next `=`, one of those delimiters, or whitespace.
  - If the name is followed by `=`, is non-empty and is sensitive, then the value
    (up to the next `&`, `#`, `;` or whitespace) must be empty.
  - A name is sensitive when, percent-decoded and ASCII-lowercased, it is one of
    `password`, `passwd`, `pwd`, `secret`, `token`, `key`, `apikey`, `api_key`,
    `access_token`, `client_secret`, `sig`, `signature`, `x-amz-signature`,
    `x-amz-credential` or `x-amz-security-token`, or it ends in `_token`,
    `_secret`, `_key` or `password`.
  - `redact` keeps `name=` and drops the value.
- **Credential fields.** A key is a maximal run of `[A-Za-z0-9_.-]`.
  - It is sensitive when it contains, ASCII case-insensitively, `password`,
    `passwd`, `secret`, `token`, `api_key`, `apikey`, `private_key` or
    `credential`.
  - A sensitive key is followed by an optional closing `"` or `'`, optional
    spaces, `=` or `:`, then optional spaces, then a value.
  - The value runs as follows:
    - starting with `"` or `'`: to the matching quote, or to the end of the text;
    - otherwise: to whitespace, `,`, `;` or `&`, stepping over `${…}` spans.
  - A non-empty value is a credential unless it is:
    - exactly `<redacted>`; or
    - one closed `${NAME}`, `${NAME:?message}` or `${NAME?message}`, where `NAME`
      is `[A-Za-z0-9_]+`.
  - A default or alternate, `${NAME` followed by `:-`, `-`, `:=`, `=`, `:+` or
    `+`, then `literal}`, is a committed literal, so the literal is checked in
    turn as a value.
  - Any other `${…}` form is a credential as a whole.
  - `redact` replaces the credential part with `<redacted>`, for example
    `${P:-<redacted>}`.

### Canonical JSON and hashes

**Canonical bytes:**
- UTF-8 with no whitespace; object keys in UTF-8 byte order.
- Strings are written by a dedicated writer: `"` and `\` are backslash-escaped,
  bytes 0x00–0x1F become `\u00xx` (lowercase hex), and everything else is
  emitted as-is.
- Integers are minimal decimal. Booleans are `true`/`false`.
- Floats and `null` never appear. Absent optional fields are omitted, and every
  array field is present.
- Rust uses a hand-written writer, not `serde_json::to_vec`.

**Canonical order:**
- Records by `id` bytes; `adapters` by `id`; `owned_paths` by raw bytes.
- `conditions` by canonical bytes; note `evidence_ids` by bytes; notes as
  above.
- `proof` keeps proof order, and `inputs` keep merge order.

**Hashes:**
- `semantic_revision` = `sha256:` + hex SHA-256 of the canonical bytes of
  `{schema:"atlas.architecture-semantic", schema_version:1, entities, relations, contexts, coverage, occurrences}`.
  - Entities and relations omit `proof` and `evidence_count`.
  - Notes omit `evidence_ids`.
- `publication_id` = `sha256:` + hex SHA-256 of the canonical publication without
  `project_id`, `generation`, `input_fingerprint` and `publication_id`. That is
  the revision content plus proof, evidence, profile, adapters and tier.
- **Determinism:** equivalent inputs (same repository bytes, profile and versions,
  at any root and with any UUID, timing or traversal order) give byte-identical
  canonical publications apart from the envelope.
- The view key (scene, bins, projection policy, layout engine profile,
  JavaScriptCore and macOS versions) is SM01/SM07's cache key and is not part of
  the publication.

### Validation order and error codes

Decoders run these stages in order and report the first failure. Precedence is
normative, so that Rust and Swift report the same code for any document.

**Visiting order.** Unless a stage says otherwise, it visits:
1. the envelope fields;
2. `adapters`;
3. then `entities`, `relations`, `evidence`, `contexts`, `coverage` and
   `occurrences`.

Records are visited in array order, and the fields of each record in the order its
record line above lists them.

**Stages:**

1. **Size:** more than 64 MiB per publication, or more than 1 MiB per reply, is
   `too_large`.
2. **Lexical pre-pass**, on bytes:
   - First, over the whole document: a byte-order mark, then any raw NUL, then
     invalid UTF-8, each `malformed_json`.
   - Then one left-to-right token scan, reporting the first failure in document
     order:
     - JSON syntax errors (including control characters in strings, bad escapes,
       an unpaired `\uD800`–`\uDFFF` escape and trailing bytes) are
       `malformed_json`;
     - nesting deeper than 16 is `malformed_json`;
     - more than 8 million tokens (values plus keys) is `too_large`;
     - a number token other than `0|[1-9][0-9]{0,15}`, or above 2^53−1, is
       `invalid_value`;
     - `null` is `invalid_value`; optional fields are absent, never null;
     - a key repeated in one object, compared by decoded bytes, is
       `duplicate_field`.
3. **Envelope:**
   - a non-object document is `invalid_value`;
   - then `schema`: missing is `missing_field`, and anything but the exact string
     is `unsupported_schema`;
   - then `schema_version`: missing is `missing_field`, and anything but the
     integer `1` is `unsupported_schema`.

   This holds even if other fields are unknown.
4. **Typed decode.** Each object checks for unknown keys first:
   - it reports the byte-smallest unknown key as `unknown_field`;
   - it then visits its fields in order, reporting `missing_field` for an absent
     required field (arrays included), or `invalid_value` for a wrong JSON type or
     an unknown enum value;
   - an object spelled as an array is `invalid_value`;
   - arrays decode element by element and fail with `too_many` at the first
     element past the limit, without preallocating;
   - after the walk, more than 100,000 owned paths in total is `too_many`.
5. **Field grammar**, in visiting order:

   | Check | Code |
   | --- | --- |
   | `project_id` UUID; `profile.id`, adapter IDs (reserved IDs included), record and derived IDs; technology `id` | `invalid_identifier` |
   | Canonical base64url paths and raw-path rules | `invalid_path` |
   | Text rules | `invalid_text` |
   | Redaction, including an `environment_equals` on a sensitive subject (checked after its value) | `unredacted_credential` |
   | A `legacy_area_key` that is ill-formed or not on a `source_group` | `legacy_area` |
   | Digest syntax; version ranges; `adapters` lacking `atlas`; `evidence_count` below the proof length; evidence ranges and lines; note-code, profile, protocol, environment-name, build-scope and `package/feature` grammars; `value` presence (checked first in a condition); `unresolved` on a disallowed kind; file counts on another kind, one without the other, or more source files than files (checked after `legacy_area_key`); `contains` with context or conditions; a default context with profiles; `omitted_notes` with fewer than 64 notes | `invalid_value` |
   | A record over 256 KiB of canonical bytes, checked last for each record | `too_large` |

   - Envelope checks run in this order: `project_id`, `profile`, the three
     digests.
   - Each adapter is checked in turn, then whether `atlas` is present.
   - Every record line is visited field by field. Entities check `adapter`
     before `id`, and contexts likewise.
   - A note's `subject_id` is accepted as an entity key or a relation ID.
6. **Arrays:**
   - **Adapters:** an equal adjacent `id` is `mixed_versions`, and an unsorted
     list is `not_canonical`.
   - **Records:** each collection checks its record order first (an equal
     adjacent `id` is `duplicate_identifier`, out of order is `not_canonical`),
     then each record's inner arrays in field order.
   - **Inner arrays:** a repeat or mis-order in `owned_paths` (compared as raw
     bytes), `proof`, `conditions`, `inputs`, `profiles`, notes and note
     `evidence_ids` is `not_canonical`.
7. **References and structure**, as passes in this order:
   1. `dangling_reference`: adapters, contexts, entities, evidence and note
      subjects, in visiting order.
   2. `repository_entity`: exactly one repository, whose `owned_paths` is
      `[""]`.
   3. `missing_evidence`: entities, then relations.
   4. `missing_context`.
   5. `context_mismatch`:
      - relations, where all homed endpoints and the `context_id` must name at
        most one context;
      - then occurrences, which must be in the entity's home context, and whose
        parent must occur in the same context.
   6. Containment:
      - `contains` relations in order: a self-loop is `containment_cycle`, and a
        second container is `multiple_containers`;
      - then members by byte order of their ID, where the repository as a member,
        the repository containing a non-`source_group`, or a `source_group` not
        covered by its container is `ownership_containment`;
      - then cycles (`containment_cycle`) in `contains`, then in each context's
        occurrence parents, then in context parents.
   7. `incompatible_conditions`.
   8. `tier_violation`.
   9. A second default context per `(kind, parent_id)` is `invalid_value`.
8. **Derived IDs:** relations, evidence, coverage, then occurrences;
   `derived_id_mismatch`.
9. **Hashes:** `semantic_revision`, then `publication_id`; `hash_mismatch`.
   Swift checks these only on a whole reassembled publication.

| Code | Meaning |
| --- | --- |
| `malformed_json` | Lexical failure (see stage 2) |
| `too_large` | Byte or token cap |
| `unknown_field` / `duplicate_field` / `missing_field` | As named |
| `invalid_value` | Wrong type, unknown enum value, number grammar, `null`, range |
| `unsupported_schema` | Unknown `schema` or `schema_version` |
| `too_many` | Array count limit |
| `invalid_identifier` / `invalid_path` / `invalid_text` | Grammar |
| `unredacted_credential` | Redaction rule matched |
| `legacy_area` | Ill-formed or misplaced `legacy_area_key` |
| `duplicate_identifier` / `not_canonical` / `mixed_versions` | Array rules |
| `dangling_reference` | Unresolved entity, context, evidence, subject or adapter |
| `missing_evidence` / `missing_context` | Required proof or context absent |
| `context_mismatch` | Home-context rule violated |
| `containment_cycle` / `multiple_containers` / `ownership_containment` | `contains` forest rules |
| `repository_entity` | Not exactly one repository owning the root |
| `incompatible_conditions` | Contradictory conjunction |
| `tier_violation` | Family not allowed in a structure publication |
| `derived_id_mismatch` / `hash_mismatch` | Recomputation differs |

A shared vector contains exactly one defect.

**Limits:**
- 50,000 entities, 100,000 relations, 100,000 evidence records, 1,000 contexts,
  10,000 coverage records and 100,000 occurrences;
- 256 owned paths per entity, 100,000 in total;
- 64 proof steps per record;
- 16 conditions per relation;
- 64 notes per coverage record, 16 evidence IDs per note;
- 64 adapters, 64 context inputs and 16 profiles.

The per-record canonical size is ≤ 256 KiB.

### Oracle fixtures

`Runtime/fixtures/architecture/<case>/expected.json` (schema
`atlas.architecture-oracle` v1), each with a `README.md`, records hand-reviewed
expectations for a pinned corpus checkout. They are written from source review,
never from extractor output.
- Every expected or forbidden fact cites `path` and `lines` with the exact text
  of the first cited line.
- Entities have oracle-local `key`s and match a publication by
  `(kind, name, home context, parent key)`. Context comes from the entity's home
  context or its occurrences.
- Relations match by family, endpoint keys, context, label and canonical
  conditions.
- `ticket` names the systems-map ticket that must first produce the fact.
- Forbidden facts and forbidden text, such as tracked `.env` values, are listed
  explicitly.
- Synthetic cases (`Runtime/fixtures/architecture/synthetic/<case>/`) describe
  their repository as `files.json` (`atlas.architecture-synthetic-repo` v1:
  base64url path bytes; file, executable, symlink and gitlink entries). Tests
  materialize them in temporary repositories.

### Notes for later tickets

- **SM12 task context:** delivered as "Selected systems (SM12)" above. Each
  selection stores its ID, name, kind and all owned paths, within the 16 KiB
  budget. A capture is validated against the publication it names when a draft
  is saved; a saved draft is not re-validated at launch.
- **SM05** keeps an in-memory budget for all retained publications in the serve
  process.

## Per-computer metadata (SH4)

A snapshot's project records include `folder_present`, computed by the owning
runtime with one directory stat per project per snapshot. The app uses that
value for remote folders instead of checking the same path on the Mac. Older
records omit the field; only local projects may use the local-filesystem
fallback. A slow home filesystem can therefore add stat latency to snapshots.

`agent_identities_v1` adds `agents.identities.set {agents:[{sessionID,slot,name?}]}`.
The runtime validates nonempty session identifiers (at most 128 bytes), unique
identifiers and slots, slots from 1 to 1,000,000, and optional names up to 160
UTF-8 bytes without control characters. It stores at most 256 KiB as
`{schemaVersion:1,agents:[...]}` in its own `agent-identities-v1.json`, using
a private staging file, fsync, rename and directory fsync. Invalid requests
leave the previous file untouched; a destination symlink is replaced, never
followed. The reply is `{saved:true}`. These names remain cosmetic and never
change sessions, prompts or permissions. New clients use the protocol when
offered; direct-file compatibility is only for older local runtimes. The
method can use the negotiated `frames_v2` request bound for a large roster.


### Host folder browser and explicit installation removal (SH5)

`host_folders_v1` advertises `host.folders {path?, hidden?}` on the two shared
inspection slots. Path defaults to the helper's home and must be absolute and
NUL-free. The reply contains `path`, the root's `git_repository`, `folders`
(`name`, `path`, `git_repository`, `symlink`, `readable`) and `truncated`.
Only direct folders are returned, ordered by name bytes, bounded to 2,000 and
1 MiB with a five-second traversal budget. Hidden entries require `hidden:true`;
`.git` is omitted and canonical paths inside `.git` are refused, including
symlinks. Invalid UTF-8 names produce an explicit error. Repository badges
check the `.git` marker; `project.add` still validates the actual repository.

`host_remove_data_v1` advertises the helper's `remove-host-data` CLI. The app
uses it only after explicit confirmation, an empty project/active-task check
and `shutdown {if_idle:true}`. It resolves the SSH user's `HOME/.noon`, rejects
links/unexpected ownership, takes the data's `runtime.lock`, and refuses stored
projects, active/unknown session states or retained workspaces. Exit 75 means
a live owner holds the lock; nothing was deleted. The installation is renamed
exclusively to `.noon-removing-<uuid>` under the same home before deletion, so a
new connection can create a new installation safely. An interrupted deletion
can leave that old folder for manual inspection; the app does not claim a
successful deletion on a failed channel. No arbitrary path parameter exists.
