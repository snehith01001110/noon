# The public launch (PL0–PL28)

Written by Fable 5.2 (xhigh) on November 14, 2026, at the user's request:
"what things are missing for this application? what should we add or change
before we start marketing this for public users? think in terms of how and
who the people are using this application. think about the vision for this
product. ask me questions one by one until you can make the necessary
tickets to fix what we find. dont execute the tickets, just make them."
Nothing here is implemented; another session executes the tickets. Each
ticket names its files and its bar, so a session with no memory of this
research can take it cold.

**Executor and reviewer:** the user's choice of model. Tickets marked
**[Opus 5.5, Fable 5.1 or Fable 5.2, high+]** change Git, persistence,
process ownership, deletion or what Noon writes into an agent's settings,
and need one of those models (AGENTS.md's model check); the rest are
untagged. One fresh reviewer per ticket, blockers and majors only.

## Status

Executed from November 16 by Opus 5.5 (the user's explicit high+ override for
this sprint, November 16); P1.14b accepted (PL5 removes the area picker).

- **PL19:** one row for every list (`Atlas/Views/AtlasRow.swift`): projects and
  their systems, computers, tasks, the Explorer's and Changes' files take their
  heights from the scale (22 pt files and section headers, 28 pt the rest), the
  neutral selection (projects lost `raised` and the amber outline; one row shows
  it at a time), one hover, one chevron, one icon size per height, counts in the
  monospaced face, `StatusBadge` as the one pill (`SessionStatusPill` retired)
  and `EmptyState` with a compact form for lists. Before and after in
  `build/PL19/`; one fresh Opus review, a blocker (harness file lists) and
  three majors repaired and confirmed.
- **PL20:** one sheet layout (`AtlasSheetLayout`: title, padding, buttons at the
  bottom right) for the form sheets (Add Host Project keeps its Cancel at the top:
  its setup step embeds Project Setup's buttons); one amber primary per group beside
  `AtlasSecondaryButtonStyle` (`RepositoryActionButtonStyle` folded in; Merge… and
  Stage All secondary); one `ReconnectButton`; one `InspectorHeader` for the
  Session, Project, Graph, Architecture and File inspectors. Before and after in
  `build/PL20/`; one fresh review, no blockers or majors. To check by hand: Tab
  focus on the sheets' buttons with Full Keyboard Access (custom button styles).
- **PL18 (part):** one tab look (`AtlasTabBar`: flat text, the current one on a
  thin amber line) for the sidebar's Projects/Tasks/Explorer, Changes' project
  switch, a task's Terminal/Changes and the document tabs (their line moved to the
  bottom); the filled segmented control stays for choices (Diff/File, Unified/Side by
  side). Dividers: a hairline in the six-point grab area, amber while dragged or
  focused, no grip. The terminal on the pane's own background (one colour). Pictures
  before and after in `build/PL18/`. PL18b (November 19, `ceb37c3c`,
  `044f5082`): the header's agent colour as a top edge, no cards inside panes
  (the details pane's blocks, the merge order), Increase Contrast and Reduce
  Transparency (`render_screens.sh --accessibility`; `build/PL18b/`); one
  fresh review, two majors repaired and confirmed. PL18c (November 19,
  `6b21e2b6`, `0e714093`): the title bar and toolbar as one compact row; a
  760 × 600 minimum window whose sidebar steps aside below 852 pt with the
  details open (renders at 760 × 600 too; `build/PL18c/`); one fresh review,
  two majors and a borderline repaired and confirmed. PL18 is complete.
- **PL25:** Workspace Cleanup's proof on a Git without the `git var` names it used
  (before 2.42; Debian 12 ships 2.39): Noon pins its own superset of the files Git
  reads by default (the system's at `/etc` and at Git's own prefix, the user's, and
  `core.attributesFile`), keeping the configuration-race, content and deletion
  safeguards. The oldest Git Noon supports on a computer is 2.39 (merges need
  `merge-tree --write-tree`, 2.38): an older one is named when the computer connects
  (`git_too_old`). Ubuntu 22.04's 2.34 is below it. Tested by forcing the fallback on
  this Mac's Git (debug `ATLAS_TEST_GIT_VAR_UNSUPPORTED`) through the cleanup suites
  and PL13's, and natively (November 16, the user's permission): a debug runtime
  on Git 2.39.5 built from source (`ATLAS_TEST_GIT`) passes the cleanup suites and
  PL13's (`build/PL25/native-git.md`; the workspaces were created by this Mac's Git, only the runtime's own Git work ran on 2.39.5), and on 2.34.8 says `git_too_old`. On a Debian 12
  host (Git 2.39.5): the workspace-cleanup suite passes in RC16's Linux tier (`build/RC16/linux-result.txt`).
- **PL23:** Help → Send Feedback… (what happened, an optional reply address,
  Attach diagnostics with Show What's in It: Save Diagnostics' own zip, home as
  `~`, at most 10 MB) writes an email to the support address (the user's own
  Gmail for now, the user's decision November 16; thenoonlight.com has no mail) through the
  system's share service; nothing is sent without a click. After Noon or its
  background service quit (`~/Library/Logs/DiagnosticReports`, `Noon-…`,
  `atlas-runtime-…` newer than the last opening), the next opening offers Send… /
  Don't Send / Show Report. Help → Report an Issue opens noon-releases' new-issue
  page with the versions. One destination type (`FeedbackDestination`): the
  endpoint's post is written and tested against a local server, waiting for the
  user's endpoint; `check_network.py` (verify.sh fast) fails on any other network
  use. Each release keeps its dSYMs (`scripts/release/build.sh`). The Gmail
  address is gone from Help and the install guide. The user's part: the mailbox,
  the endpoint, issue templates in noon-releases.
- **PL26:** after an update that reads files differently (a new extractor), the
  last complete index stays served while the new one is built beside it
  (`codegraph-next.sqlite3`); the tasks' deltas go on into the served one; when
  complete, the overlays are carried over and the new index is copied into the
  served database in one SQLite transaction (the online backup: a read under way
  keeps its snapshot, no file is renamed). Every project an update waits for says
  `updating` and shows its last tiles at once; the header says "Updating for
  this version: N of M files". Interrupted, the old one is still served and the
  update goes on; a newer map during it reads only what it hadn't read. Disk:
  about one more index's size while both exist. Redesigned after its first
  review (a rename over the served database under WAL readers could mix the two
  indexes' logs). Not done: building the projects on the map first; numbers on
  cal.com (an update needs a build whose extractor differs; measured on fixtures).
- **PL24:** merge commits read `Merge Noon task "<title>" into main` (the user's
  name for the task, else the agent's title, else the instructions' first line)
  with `Noon-Task:` and `Noon-Source:` trailers (nothing reads the old
  `Atlas-Session:`/`Atlas-Source:`, so no reader had to accept both; old commits
  keep theirs); the Git panel names a task's branch by its title; the task's menu
  says "This task's branch"; Claude Code's plugin is `noon` ("Noon's view of this
  task"), and a real Claude Code run asked nothing new (only its usual folder
  trust; `build/PL24/real-claude/`); `check_user_text.py` also refuses "Atlas" in
  what the window says. What tools read stays (the bundle id and data folder,
  `atlas-runtime`, `ATLAS_*`, `.git/atlas-iso`, `atlas/<id>`, Codex's hook command).
- **PL22:** Stop ends what the agent started: the supervisor records every process
  of the agent's (each fork as it happens on macOS, the tree every 500 ms, what
  holds the task's marker descriptor, the task's environment on Linux) by its ID
  and start time, and after the agent's own 750 ms ends each still alive (SIGTERM,
  SIGKILL 750 ms later), never by working folder; one it can't end is named on the
  task. Stop Task… says how many commands it also ends. Measured with real agents
  (`build/PL22/`): before, Claude Code's background `sleep` already ended with
  Stop (it stays in the agent's process group) and Codex ended its own; a command
  in a session of its own (`perl -e 'POSIX::setsid()…' &`) outlived Stop; after,
  it ends. The SSH fixture wasn't run (the container service is stopped; Linux uses
  `/proc` for the tree and the environment).
- **PL21:** Settings → Terminal: a fixed-width font installed on the Mac (System
  by default, and whenever the chosen one is gone), its size and a line height
  (1.0–1.6), for terminals (SwiftTerm's `lineSpacing`, the grid's cells worked
  out again on a change), Changes' scroll, a raw diff, files and the editor
  (`CodeFont` in Core, `CodeFont.current` set by the store; kept in
  `noon.codeFont.*`). Colours stay Noon's. Terminal tests size cells with three
  fonts at two line heights against SwiftTerm's own grid.
- **PL14:** a new install (no project, no task when the task service first
  answers) is guided once, one callout at a time on the real controls (anchors:
  the task box, the task list, the map): install an agent, add a project, the
  map's boxes and tiles, two tasks (two suggestions for any repository; why
  two), the first agent on the map or the row that needs you, Changes then
  Commit and Merge…, a last card with Help. `FirstSessionGuide` in Core moves
  only forward on the store's facts after each snapshot (no timers), so facts in
  any order skip what's done; Skip Guide on every callout; Help → Show the Guide
  Again reopens it where the user is; kept in `noon.guide`. Only the card takes
  clicks; no animation. Pictures in `build/PL14/screens/` (guide-tools, -map,
  -two, -token).
- **PL15:** Help opens in its own window, drawn natively from the bundled
  Markdown (`HelpDocument` in Core: headings, paragraphs, nested lists, tables,
  code, quotes, rules; inline text is Foundation's Markdown): the sections on the
  left, ⌘F searching every page with its hits marked, links followed between
  pages; the map's guide and the notices are pages of it. "Learn More" on an
  error (`AtlasIssue.helpAnchor`) opens the section that explains it. Help now
  opens on **Start here** (32 lines); the notes about unreleased builds are gone.
  A Core test fails when a bundled document uses anything the window can't draw
  or a link leads nowhere. Pictures in `build/PL15/screens/`.
- **PL16:** the window's words without Noon's internals: about forty strings
  rewritten (evidence, membership, retained, observations, provider, session
  identity) and `scripts/check_user_text.py` in `verify.sh fast` keeping it so;
  Changes says "On this task's branch" (the real name on hover and Copy Branch
  Name); a command's arguments are typed as after the command, not as JSON.
- **PL13:** the runtime frees a merged workspace by itself (off until the user
  chooses; then 1, 3 or 7 days after the merge) through Workspace Cleanup's own
  version 2 commit, with rule 3 (only recognised ignored files) applied to the
  commit's fresh admission (`commit_with`), the agent ended, nothing unsaved in
  Noon; one a minute, never in the first five minutes nor beside other work; the
  sidebar's total, the one-time Turn On / Not Now, Settings → Workspaces, Cleanup's
  "Freed automatically". After review: the days count from the latest merge,
  new commits or the agent's end; a task with no commits is kept; nothing is freed
  while a process works in the workspace or holds a file of it open (system
  indexers aside) or before the app has reported its unsaved files since the
  runtime started; a look holds nothing that stops a merge. Not done: work contained only on the remote (a squash or
  rebase merge not yet in the local branch) isn't freed by itself, since the
  cleanup's proof is local ancestry; the SSH fixture wasn't run.
- **PL12:** Push Branch… pushes a task's branch at the commit shown to
  `noon/<slug>-<id>` (never forced, no tags, pre-push hooks run) as a project
  repository operation (`session.branch.push`); Open Pull Request opens the host's
  compare page (GitHub, GitLab, Bitbucket; Copy Branch Name otherwise; no API or
  token); Push N New Commits; "Its changes are in origin/main" by ancestry or an
  unchanged `merge-tree` (squash, rebase), not after a partial cherry-pick
  (`session.branch.status`). The local branch stays `atlas/<id>`.
- **PL11:** Update from 'main' (`session.git.update`: Noon's own merge of the
  project's branch into a task's, only when `merge-tree` says clean, at the
  commits shown, nothing uncommitted, the agent at rest) and Ask Agent to
  Resolve… (a message in `UserText`, editable, pasted inside bracketed-paste
  marks with no line ending into the agent's input; an ended agent resumed
  first; off while an approval waits). Real runs: the text lands in Claude
  Code's and Codex's input and isn't sent (`build/PL11/real-paste.md`).
- **PL10:** Commit and Merge… in Changes and on a row whenever the agent isn't
  working: commit (message from the task's title), a fresh check, merge, then
  stop and free the workspace or keep it, and push (off); one button, each step
  shown, a failure stops the rest and says what was and wasn't done
  (`MergeFlow` in Core over the existing requests and their guards); a run Noon
  stops in is reported in Changes on reopening. Two clicks from a finished row
  to merged (was about 14); freeing is off until ticked (then remembered) and
  adds the "editors and terminals are closed" tick, a third click (a decision
  taken for the user); it keeps a workspace holding files Git ignores, naming
  them, so most are kept until PL13's known build folders.
- **PL9:** Unified | Side by side in Changes when its pane is 900 pt or more,
  remembered: PL8's model drawn twice (`PatchHunk.pairs`: context on both sides,
  removed lines facing the added lines that follow them). Pictures at 900 and
  1,400 pt in `build/PL9/screens/` (two new render screens).
- **PL8:** Changes shows the whole change in one scroll: a bar per file (closes
  it), old and new numbers, syntax colours from the runtime's spans on the patch
  (`diff_highlights_v1`), changed words marked, unchanged stretches folded and
  opened on a click, the file list as outline, ⌥↓ ⌥↑ ⌥⇧↓ ⌥⇧↑ in the scroll.
  Measured off screen (`scripts/measure_changes.sh`, in `verify.sh app`; a frame
  is the main thread's update, layout, display and commit), three runs at load
  1.7–2.7: the nine-file fixture paints in 16–39 ms, its scroll frames' p95 is
  1.7–6.0 ms (max 10 ms, none over 16.7); 300 files and 20,850 changed lines open
  in 18–31 ms after about 75 ms of parsing, and scroll at 240 pt a frame with a
  p95 of 13–16 ms (`build/PL8/changes-measure.json`). The gate is the p95. A file
  is read when its bar shows and again when its Changes entry changes, else every
  30 s. The keys aren't menu keys, and the scroll takes focus only on a click, so
  an editor beside Changes keeps its keys; text in the scroll isn't selectable
  (per-row selection made frames several times slower), File mode's is.
- **PL7:** rows read as the task: title (the user's name, the agent's title,
  the instruction's first line) with the agent's number; the state in words
  ("Waiting for you", "Finished 4 min ago · 6 files"); Needs you, Working,
  Finished and Merged (folded); Rename Task… (`session.rename`); the same
  title on the map's card, the Attention list and notifications (a Settings
  switch). "· merges cleanly" on a finished row comes with PL10's forecast.
- **PL6:** on `main`. Claude Code's and Codex's tasks carry the title the agent
  sets on Noon's terminal (OSC 0/2, cleaned; Codex started with
  `tui.terminal_title`), kept on the task and sent to the app; the newest title
  survives the agent's exit; other programs' tab titles aren't read. The promise
  never to read prompts or transcripts is gone from the docs (the site in PL27);
  "As measured" has the real runs.
- **PL5:** on `main`. Model, Mode (Plan first, Ask before edits, Edit without
  asking, Work without asking) and Other options in New Task and the composer,
  remembered per project and agent, kept for Resume; options Noon sets itself
  refused (both agents' short forms); `agent_options_v1`. The target areas picker
  is gone (P1.14b, the user's yes).
- **PL4:** on `main`. Measured with both agents' installed versions: a task's
  workspace inherits the trust given to the project's folder, so the agents ask
  once per project, not per task; no mechanism was needed. Help says so;
  `agent_trust_probe.py` rechecks it from the installed-agent checks.
- **PL3:** on `main`. A project's setup for new tasks: files and folders Git
  ignores copied in whole (cloned), then a command run in the task's workspace
  before the agent, with Run Again and Start Anyway when it fails; never read from
  the repository; `task_setup_v1`.
- **PL2:** on `main`. Probe answers remembered per binary (and Codex's
  `config.toml`), asked again on Rescan; copies prepared together; duplicate
  checks before the launch lock removed. Medians from Return to the agent's
  process: this repository 0.96 s (was 1.58 s; bar 1 s), cal.com 1.95 s (was
  2.35 s; bar 3 s). The ready workspace (candidate 3) wasn't needed.
- **PL17:** on `main`. 616 numbers in 31 view files now name the theme's scale
  (`AtlasTheme.Space`, `.Radius`, `.TextSize`, `.Glyph`); `check_spacing.py` in
  `verify.sh fast`. The scale adds 6 and 1 to the spacing steps and 10 to the text
  sizes, and has a glyph size of 8: without them the change cut row text (PL0's
  pictures). Before and after in `build/PL17/`. Left on literals for now: the
  map's drawing files, whose window parts (the map inspector, its sheet, hover
  cards, the Structure outline in ArchitectureMapViews.swift and
  AgentPresenceViews.swift) PL19–PL20 bring onto the scale.
- **PL1:** on `main`. Every start is timed by phase (`starts.recent`, the log line,
  Save Performance Report); a starting row says what it waits for; "As measured"
  below.
- **PL0:** on `main`. `scripts/render_screens.sh` draws 19 pictures (the window
  at both sizes, sheets and the Attention list at their own); `--check` in
  `verify.sh app`; the first set in `build/PL0/before/`.

## Who Noon is for, and what it promises

The user's answers, November 14:

- **The launch user** is a developer who already runs Claude Code or Codex
  in a terminal, is fluent in Git, and wants several agents at once without
  collisions. Developers new to agents, people who don't know Git and leads
  running a fleet are served later.
- **The promise** is seeing every agent: where each one is working right
  now, which files two tasks both changed, and which merges will conflict.
  This is the brand's idea (noon, nothing in shadow) and the one thing the
  other tools don't have: every comparable app offers worktrees, terminals,
  review and merge.
- **The look** is the Zed editor's and the Ghostty terminal's: little
  chrome, content edge to edge, even spacing, nothing decorative.
- **The business** is free now, paid later, said plainly.
- **The launch** claims Apple silicon and macOS 27 only, and waits until
  every ticket here has landed ("Everything first").

So the launch has to make three things true for a stranger in their first
hour: a task starts quickly and quietly, the window says what every agent is
doing and what it made, and finished work reaches their branch or a pull
request in a couple of clicks.

## The decisions (the user's, November 14)

| # | Question | Answer |
| --- | --- | --- |
| 1 | Who the launch must win | Parallel-agent developers |
| 2 | What makes them stay | Seeing every agent (the map) |
| 3 | Where finished work goes | Local merge, or a pushed branch and a pull request |
| 4 | A new workspace's missing files | Per-project setup: files to bring along and a command to run |
| 5 | macOS claim | Launch on 27 only |
| 6 | Business | Free now, paid later |
| 7 | Learning from users | Opt-in reports, a public tracker, a support address; no analytics |
| 8 | The first minutes | A guided first session on the user's own project; Help readable inside Noon |
| 9 | Conflicts and uncommitted work | "you should do the necessary research on how to best do this. follow best practices and focus on scalability, maintainability, and reliability." Decided in PL11. |
| 10 | Daily friction | All four (starting a task, knowing what's what, review and merge, disk and speed), and "spacing/ui i want it to look super sexy" |
| 11 | The look | Zed / Ghostty |
| 12 | How agents see the UI | Off-screen renders of the screens from made-up data |
| 13 | The agents' trust questions | Ask once per project |
| 14 | Task rows | "i want to read the agents own title. but remove this promise." (the promise that Noon never reads prompts or transcripts) |
| 15 | Disk | Free merged work automatically |
| 16 | Composer | Model and mode pickers |
| 17 | The split | Everything before marketing |
| 18 | Review pain | Too many steps to merged; reading the changes |
| 19 | Slow moments | Starting a task |

These replace three rows of the worktable's release scope when their tickets
land: Cleanup (manual only), Prompts and transcripts (never read), and the
"Automatic or background cleanup" line under Deferred.

## What a stranger meets today

Read from the code on `main` at `9363f71b`. Paths are from the repository
root.

1. **A task starts slowly and with questions.** Claude Code asks "Do you
   trust the files in this folder?" in every new workspace with "No, exit"
   selected, and Codex asks to trust the project and then to review Noon's
   hooks (`docs/PROVIDER_RELEASE_CONTRACT.md:11-12`); Noon records no trust.
   The workspace has no `.env`, `node_modules` or `.venv`
   (`docs/NOON_HELP.md:59-67`). Nothing measures the start: `runtime.log`
   says only "session {id}: started" (`Runtime/src/server.rs:2373`), and a
   task queued behind another's checkout reads "Preparing workspace".
   New Task offers a project and an agent; `session.start` sends `args: []`
   (`Atlas/Models/AtlasStore+StartTask.swift:34-50`).
2. **Rows don't say what a task is.** A row shows "Agent 3" and a status;
   the instruction's first line is only in the tooltip
   (`Atlas/Models/TaskRowModel.swift:61`, `:84`). A task can't be renamed
   (`Runtime/src/server/start.rs:56-72`). The title each agent writes for
   its conversation is thrown away
   (`Terminal/Sources/AtlasTerminal/TerminalPresentation.swift:479-480`).
   Merged tasks stay in Recent for good.
3. **Review is long and plain.** From "the agent finished" to "merged and
   freed" is about 14 clicks, a typed commit message and four modal
   surfaces; freeing needs the agent stopped first, from a menu
   (`Atlas/Views/LiveChangesView.swift:450`). The diff is Git's raw patch,
   one file at a time, lines tinted green and red, with no syntax colours,
   no changed-word marks and no way to move by change
   (`Atlas/Views/DiffTextView.swift:51-59`).
4. **The work stops at a local merge.** Push sends only the project
   folder's current branch (`Runtime/src/git_panel.rs:788-789`,
   `:1144-1180`), so a task's branch can't be pushed from Noon, and its name
   is `atlas/<uuid>`. A conflict is named and left
   (`Atlas/Views/LiveChangesView.swift:387-390`).
5. **Disk fills.** Every finished task keeps its workspace until the user
   opens Workspace Cleanup; a project stops at 20 worktrees, which is
   `iso-code`'s default and counts the user's own worktrees too
   (`iso-code/src/types.rs:194-199`, `guards.rs:410-424`).
6. **Nothing guides the first session.** The welcome is three text steps
   (`Atlas/Views/FirstRunView.swift`). Help opens the bundled Markdown file
   in whatever app owns `.md` on that Mac, for most people Xcode or TextEdit
   showing the raw text (`Atlas/Models/AtlasStore.swift:834`, `:858-862`).
7. **The window has no scale.** `Atlas/Views` uses 23 distinct padding
   values in 258 places, 16 stack spacings, 11 corner radii and 12 literal
   font sizes; there are four tab styles, two status pills and seven sizes
   of disclosure chevron. The terminal sits in an inset box of a different
   black from the window (`Atlas/Views/SessionInspector.swift:72`).
8. **Support is a personal Gmail address**, printed in Help and on the
   site. A crash is reported by finding a file in
   `~/Library/Logs/DiagnosticReports` by hand.
9. **Details that cost trust.** Stop doesn't end commands the agent started
   in sessions of their own (`docs/WORKTABLE.md`, Known limits, "Stop and
   background commands"). Workspace Cleanup refuses every workspace on
   Debian 12's Git. An update that changes how files are read can show
   every project "Indexing files…" for minutes. "Atlas" and raw UUIDs show
   in review ("On branch atlas/…", `Atlas-Session:` trailers in the user's
   merge commits).

The website (thenoonlight.com, read November 14) leads with "Run agents
without breaking your codebase", says "private beta" with a "Contact for
beta" button beside the download, sends pull requests to "your usual Git
tools", and has no documentation page, issue tracker link or recording.

## Research

Web results are from searches on November 14; I read the result summaries,
not every page. A ticket that relies on one opens the page and checks the
installed agent first. Checked on this Mac: Claude Code 2.1.325 and Codex
0.169.0.

**Setup files and commands.**
- Conductor copies only tracked files into a workspace and runs a `setup`
  script from `conductor.json` there, with the repository root in
  `$CONDUCTOR_ROOT_PATH` for copying or linking `.env`; a user's own
  settings override the file
  ([scripts](https://docs.conductor.build/core/scripts)).
- Claude Code reads `.worktreeinclude` at the project root: gitignore-style
  patterns, and only files Git ignores are copied into worktrees it creates
  ([worktrees](https://code.claude.com/docs/en/worktrees)). Reported
  failures name what a copier must get right: links dropped
  ([68026](https://claudeissues.com/issue/68026-bug-worktreeinclude-copy-drops-flattens-symlinks-carried-framework-bundles-and-v)),
  a folder copied in part with no warning
  ([83098](https://claudeissues.com/issue/83098-bug-worktreeinclude-silently-copies-only-part-of-a-matched-gitignored-directory)),
  non-ASCII names skipped
  ([66615](https://claudeissues.com/issue/66615-bug-worktreeinclude-silently-skips-files-with-non-ascii-characters-in-their-name)),
  tracked files overwritten
  ([79755](https://claudeissues.com/issue/79755-worktree-provisioning-overwrites-git-tracked-files-with-the-primary-checkouts-co)),
  and copies that stopped being APFS clones
  ([99672](https://claudeissues.com/issue/99672-bug-worktreeinclude-files-are-no-longer-apfs-cloned-on-macos-since-2-1-275-full)).
- Conclusion (PL3): read `.worktreeinclude` so one file serves both tools,
  keep the command in Noon's own data and never run one found in the
  repository, copy as clones, and say what was copied.

**Trust.**
- Claude Code keeps folder trust in `~/.claude.json` under
  `projects["<path>"].hasTrustDialogAccepted`; reports say the flag is
  sometimes not saved
  ([36403](https://claudeissues.com/issue/36403-bug-trust-dialog-acceptance-not-persisted-to-claude-json),
  [65864](https://claudeissues.com/issue/65864-trust-dialog-reappears-every-session-hastrustdialogaccepted-not-persisted-on-exi)).
  No flag for it was found in `claude --help`.
- Codex keeps it in `config.toml` as `[projects."<path>"] trust_level =
  "trusted"` and accepts one-off `-c key=value` overrides
  ([config reference](https://developers.openai.com/codex/config-reference));
  whether `-c` can set a project's trust wasn't confirmed. Noon's own test
  scripts already seed that entry in a private `CODEX_HOME`
  (`scripts/check_codex_hooks_installed.py:262-279`).

**Titles.**
- Claude Code 2.1.325 writes `{"type":"ai-title","aiTitle":…}` lines into
  the session's transcript (seen in this session's own file: 20 such
  lines), and `custom-title` after `/rename`
  ([23998](https://claudeissues.com/issue/23998-include-session-name-in-terminal-tab-title-after-rename)).
  Its help says `--name` is "shown in the prompt box, /resume picker, and
  terminal title". Hook payloads carry `transcript_path` but no title
  ([16917](https://claudeissues.com/issue/16917-feature-request-include-session-title-in-hook-input-json)).
- Codex 0.169.0's binary holds the terminal-title items `thread-title`,
  `thread-name`, `project-name`, `run-state`, `git-branch` and others,
  chosen by `tui.terminal_title` (the `/title` command).

**Asking the agent.** Conductor's workflow says: "If the branch has
conflicts, ask an agent to help resolve them, then rerun tests and review
the diff again"
([workflow](https://www.conductor.build/docs/concepts/workflow)); its Create
PR sends the diff to the agent to draft the description.

**Crash reports.** Apple's crash reporting serves App Store apps; whether
MetricKit delivers crash diagnostics to a Developer ID app wasn't confirmed
([forum thread](https://developer.apple.com/forums/thread/821002)). The
`.ips` files macOS writes in `~/Library/Logs/DiagnosticReports` are the
source that is certain.

**The field.** Comparisons of the parallel-agent apps (Conductor, Orca,
Superset, Emdash, the Codex app, Claude for Mac) describe one shared
pattern, worktrees with review and merge in the app, and one shared limit:
past three to eight agents "your review becomes the bottleneck, not the
agents"
([survey](https://rywalker.com/research/mac-coding-agent-apps),
[comparison](https://superset.sh/compare/orca-vs-conductor)). That is why
PL8–PL13 are in the launch and why the map leads it.

## Rules for every ticket

AGENTS.md holds; these are the parts this sprint leans on.

- One observable result and its checks, one branch, one fresh review, then
  `main`, a push and the Play folder.
- Never launch the app, take a screenshot or automate the window. Looking
  at the UI means PL0's renders and the map's (`scripts/render_map.sh`).
- Disposable fixture repositories and private app data. Tests that touch an
  agent's settings use a private `HOME`, `CLAUDE_CONFIG_DIR` or
  `CODEX_HOME`, never the user's.
- Real-agent runs cost money and are allowed for measurement in disposable
  repositories, with XP11's precautions (the agents' update checks off).
- App files sit at their size limits: split before adding, add new Swift
  files to `atlas.xcodeproj/project.pbxproj` (the last ids used are
  `F…090`/`B…090` for files and `A…021` for groups and phases), and lower
  `scripts/file_sizes.txt` only for files being committed.
- New views use PL17's scale from the day it lands.
- When behaviour changes, the same commit changes `docs/NOON_HELP.md`, the
  checklist's rows, and PROTOCOL.md or the provider contract where they
  apply. Manual acceptance is recorded as pending.
- All user-visible text goes through `Core/Sources/AtlasCore/UserText*.swift`
  where the neighbouring text does, and says "Noon", never "Atlas".

## Order

PL0 and PL1 first: they are how the rest is seen and measured. PL17 next,
so new views are built on the scale. Then the lanes, which touch different
files and can overlap as AGENTS.md allows (one in review, the next in its
own task):

- **Start:** PL2, PL3, PL4, PL5.
- **Rows:** PL6, then PL7.
- **Review:** PL8, PL9, PL10, PL11, PL12, then PL13 (it needs PL3's record
  of brought-along files, PL12's "contained" check and, for hosts, PL25).
- **Look:** PL18, PL19, PL20, PL21, with PL16 at any point.
- **First minutes:** PL15, then PL14 (it points at what PL3, PL4 and PL7
  add).
- **Details:** PL22, PL23, PL24, PL25, PL26.
- **Last:** PL27 (the website) and PL28 (the user's walk-through), then a
  release only at the user's word.

---

## Seeing and measuring

### PL0 — See the screens

- **Result:** `bash scripts/render_screens.sh --out DIR` writes a picture of
  each screen of the window, drawn off-screen from made-up data, and a
  `report.json`. No app is launched and nothing is captured from the
  display.
- **Today:** only the map can be looked at (`scripts/render_map.sh`). The
  pieces exist: `test_task_rows.sh`, `test_panes.sh` and
  `test_file_viewer.sh` compile `Atlas/Views/AtlasTheme.swift` and single
  view files with `swiftc` and host them in `NSHostingView` in off-screen
  windows (`scripts/test_task_rows.swift:116-117`); some read pixels with
  `cacheDisplay` (`scripts/test_file_viewer.swift:126-127`);
  `scripts/test_store_hosts.sh:57-63` links `Atlas/Models/*.o` from a
  private Debug build for views that need `AtlasStore`. None writes a PNG.
- **How:** one driver, `scripts/render_screens.swift`, built the same way.
  Each screen is hosted off-screen at 1120 × 720 and 1360 × 850 points,
  drawn at 2× with `cacheDisplay` (it draws AppKit text views, which
  `ImageRenderer` may not) and written as PNG. The data is one committed
  fixture, `scripts/fixtures/screens/`, named as made-up: two projects, six
  tasks (working, waiting for input, needing approval, running in
  background, finished and unmerged, merged) and a nine-file change.
- **Screens, at least:** the welcome; the Tasks list empty and with the six
  tasks; the composer; New Task; a task's details with its Terminal tab and
  with Changes showing a diff; the Merge sheet; a project's Repository tab;
  Workspace Cleanup; Settings; the Attention list; the document tab bar
  with a file open; and the whole window if `ContentView` can be linked
  from the private Debug build.
- **`--check`:** every screen renders at both sizes, not blank, within a
  time bound. Later tickets add measured rules; this one doesn't pretend to
  measure taste.
- **Checks:** the script exits 0 and the pictures open with the Read tool;
  `verify.sh app` runs `--check`; the first run's pictures are kept as
  `build/PL0/before/` for the user and for every later comparison; private
  Debug; fast gate.
- **Docs:** AGENTS.md's Ownership paragraph says that these renders and the
  map's are how agents look at the UI, and that screenshots, app automation
  and GUI test frameworks stay denied. `docs/DEVELOPMENT.md` gets the
  script's use.

### PL1 — Time the start

- **Result:** every task start records how long each of its phases took,
  the task's row says what it is waiting for, and a script reports the
  medians on three repositories.
- **Today:** no phase is timed. The phases, in order: the login
  environment (up to 5 s, `Runtime/src/server/start.rs:123`); Codex's
  probes (up to 2 s, `Runtime/src/codex.rs:40`, `:63-66`); the project's
  lock (`Runtime/src/workspace.rs:117-142`); the checkout through
  `iso-code` (`workspace.rs:158-170`); the baseline
  (`start.rs:314-334`); each copy of another project, one after another
  (`Runtime/src/server/copying.rs:150-184`); the lock again in the
  supervisor (`Runtime/src/supervisor.rs:375-389`); hook setup, including a
  `claude --version` run at every start (`supervisor.rs:435-469`,
  `Runtime/src/tools.rs:157-165`); the spawn (`supervisor.rs:593`).
- **How:** stamp each boundary and write one line per start in
  `runtime.log`: the total and each phase in seconds, with no path and no
  instruction. Keep the last 20 starts for Help → Save Performance Report
  (`Core/Sources/AtlasCore/PerformanceLog.swift`), with the app's own
  stamps beside them: Return pressed, row shown, terminal's first frame.
  The row and the terminal's placeholder name the phase: waiting for
  another task's workspace, checking out, setting up (PL3), starting the
  agent. This closes the Known limit "Tasks started together (SK2b)".
- **Measure:** `scripts/measure_task_start.py` with the stand-in agents on
  this repository, excalidraw and cal.com (`build/SM17/repos`): ten starts
  alone and four together. The table goes into this file under "As
  measured" and into `build/PL1/`.
- **Checks:** phases add up to within 5 % of the total; runtime tests for
  the record; fast and runtime gates; private Debug.

---

## Starting a task

### PL2 — A fast start **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** from Return to the agent's process: a median of 1 s or less
  on this repository and 3 s or less on cal.com, ten starts each. If PL1's
  table shows these bars are wrong, say so to the user with the numbers
  before changing them.
- **Candidates, cheapest first; PL1's table decides how far to go:**
  1. Stop repeating probes. `claude --version` and Codex's two probes run
     at every start; remember each answer for the binary it came from
     (path, size, modified time, inode) and ask again on Rescan or when
     the binary changes.
  2. Prepare a task's copies of other projects together, not one after
     another, if their locks allow it.
  3. A ready workspace, only if the checkout is more than half the total
     on the middle repository: after a task starts, the runtime prepares
     the project's next workspace in the background, and the next task
     claims it. The branch is `atlas/<session id>`, fixed by `iso-code`
     (`iso-code/src/restricted.rs:769`), so the next task's id is allotted
     when the workspace is prepared. At the claim the workspace must be at
     the project's current commit, or it is brought there or thrown away
     and made fresh, and the baseline recorded is the commit at the claim.
     At most one per project; it counts toward the 20 worktrees; it goes
     when the project is removed or unused for a week.
- **Keep:** ISO ownership, the creation baseline, both lock takes, and
  hooks and fsmonitor off during checkout.
- **Checks:** PL1's script before and after, in `build/PL2/`. For the
  ready workspace: data-preservation, concurrency (two tasks claiming at
  once, a claim racing a merge), interruption at each step and restart,
  the project's branch moving between prepare and claim, and removal of a
  project that holds one. Runtime gate; private Debug.

### PL3 — A project's setup **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** once per project the user chooses the ignored files every new
  workspace gets and a command to run in it, and each task starts ready to
  build and test.
- **What the user sees:**
  - In the project's details, **Setup for new tasks**: a checklist under
    "Bring along" and a command under "Then run". Noon fills both with
    suggestions and runs nothing until the user saves.
  - Suggested files: ignored files at the project's root that look like
    local settings (`.env`, `.env.*` but not `.env.example`), and whatever
    a `.worktreeinclude` lists. Dependency folders are offered unticked,
    with the reason: a copied `node_modules` usually works, a copied
    `.venv` doesn't (it holds absolute paths), so `.venv` is never
    suggested.
  - Suggested command, from the lock file found: `pnpm install
    --frozen-lockfile`, `npm ci`, `yarn install --immutable`, `bun
    install`, `uv sync`, `bundle install`, `go mod download`, `cargo
    fetch`. A `conductor.json` with a setup script is offered as a
    suggestion too.
  - At a task's start the setup shows in the task's terminal before the
    agent: what was copied, then the command's output. The agent starts
    when it ends. If it fails or passes ten minutes, the terminal says so
    with the exit status and offers **Run Again** and **Start the Agent
    Anyway**.
- **How:**
  - Stored per project by the runtime on the computer that holds the
    project, so a host's projects keep theirs. New requests
    `project.setup.get` and `project.setup.set`; PROTOCOL.md.
  - The command is the user's own, kept in Noon's data. Noon never runs a
    command it found in the repository: a cloned repository must not make
    Noon run code, the rule workspace creation already follows for hooks.
  - Copying: from the project's own folder, only files Git ignores, never
    over a tracked file, never from outside the project, links copied as
    links, names as bytes. Copy as a clone (`clonefile` on APFS, a reflink
    on Linux where the file system has it) and fall back to a plain copy.
    Report files and bytes; say when a pattern matched nothing. Record
    each copied file's fingerprint: PL13 needs to know a brought-along
    file is unchanged.
  - The command runs in the workspace with the login environment the
    agents get, in a terminal whose output is stored as the task's first
    output, with `NOON_PROJECT_ROOT`, `NOON_WORKSPACE` and `NOON_TASK_ID`
    set. Stop ends its whole process group.
  - A task's copies of other projects get their own project's setup.
- **Checks:** runtime integration tests on fixtures: a link, a non-ASCII
  name, a 600-file folder all arrive; a tracked file is never overwritten;
  `../` and absolute patterns are refused; the copy is a clone on APFS;
  the command's output and exit status are stored; failure and the
  ten-minute limit; Stop during setup leaves no process; the runtime
  killed during setup leaves the task interrupted and the workspace kept;
  one run on the SSH fixture host. Help and checklist rows.

### PL4 — Trust once per project **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** after one yes for a project, Claude Code and Codex start in
  Noon's workspaces of that project without asking whether to trust the
  folder.
- **What the user sees:** at a project's first task, and as a switch in
  the project's details: "Let agents trust Noon's workspaces of *shop-api*?
  Each task works in a fresh copy of this project that Noon makes, and
  Claude Code and Codex ask whether to trust every new folder. If you say
  yes, Noon records that trust for each task's workspace as it creates it."
  **Trust for This Project** / **Keep Asking**. Off behaves as today.
- **Not covered:** Codex's one-time "Hooks need review" (the provider
  contract's rule that Noon doesn't bypass hook trust,
  `docs/PROVIDER_RELEASE_CONTRACT.md:194-195`) and every permission prompt.
- **How, research first; the mechanism isn't settled by the agents' docs:**
  - **Codex:** try the trust as a launch option beside the ones Noon
    already passes (`Runtime/src/codex.rs:540-568`): `-c
    'projects."<workspace>".trust_level="trusted"'`. Nothing is written to
    the user's `config.toml`. If the installed Codex ignores it, leave
    Codex's prompt and say so in the ticket's result.
  - **Claude Code:** look first for a supported way in its current
    documentation (a setting, `--settings`, an environment variable). Only
    if there is none, set `projects["<workspace>"].hasTrustDialogAccepted`
    in `~/.claude.json` before the agent starts: change that one key,
    replace the file in one step, read it back, never create the file, and
    on any parse error or change underneath leave it alone so the agent
    simply asks. Remove the entry when the workspace is cleaned up. Claude
    Code rewrites this file itself, which is the risk the reports above
    describe.
  - `scripts/check_claude_hooks_installed.py` and
    `check_codex_hooks_installed.py` each gain a trust probe, so an agent
    update that changes this is caught before a user meets it.
  - On a host, the runtime there does the same.
- **Bar:** a failure of any step leaves the agent's own question on
  screen. It never leaves a damaged settings file and never trusts a folder
  Noon didn't create.
- **Checks:** in a private home: three starts each with trust on (no
  question, hooks report) and off (the question); the settings file is
  byte-identical except the one key; a second writer changing the file at
  the same moment; cleanup removes the entry. Real-agent runs logged in
  `build/PL4/`. Help's "What Noon shows about an agent" and the provider
  contract.

### PL5 — Model and mode in the composer

- **Result:** New Task and the Tasks list's composer offer the agent's
  model and how far it may go without asking, remembered per project and
  agent.
- **Today:** Noon builds each command line itself
  (`Runtime/src/provider.rs:296-307`, `Runtime/src/codex.rs:516-568`) and
  the app sends no options. The installed agents accept: Claude Code
  `--model <alias or name>` and `--permission-mode` (`plan`, `manual`,
  `acceptEdits`, `auto`, `dontAsk`, `bypassPermissions`); Codex `-m`, `-a`
  (`on-request`, `never`, …) and `-s` (`read-only`, `workspace-write`,
  `danger-full-access`).
- **What the user sees:** beside the agent menu, **Model** ("Agent's
  default", the aliases the agent's help names, and "Other…" for any name)
  and **Mode** ("Agent's default", Plan first, Ask before edits, Edit
  without asking, Work without asking). An **Other options** field takes
  extra arguments. The agent menu gains **Other Command…**, replacing "save
  a draft and open it from Drafts" (`Atlas/Views/NewTaskView.swift:193`).
- **How:** no list of model names is built in, since it would go stale:
  aliases and free text only, and an unknown name shows the agent's own
  error in the terminal. The mode names map to each agent's flags in one
  table in Core, with the agent version it was checked on, and the
  installed-check scripts assert the flags still appear in `--help`. The
  two modes that turn the agent's safeguards off are reachable only through
  Other options. The runtime refuses options Noon owns (`--plugin-dir`,
  `--session-id`, `--mcp-config`, `--resume`, `-c hooks.*`, `-c
  mcp_servers.noon.*`) and a bare `--`. Resume keeps the task's options.
- **Also here, if the user accepts P1.14b (recommended):** the "target
  areas" picker leaves New Task. A newcomer sees two pickers for one idea
  (`NewTaskView.swift:201-248`).
- **Checks:** Core tests for the mapping and the refusals; runtime tests
  that the built command lines hold the options in a valid place; PL0's
  pictures of the composer and New Task; Help.

---

## Knowing what's what

### PL6 — The agent's own title **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** each Claude Code and Codex task carries the short title its
  agent gives the conversation, kept by the runtime and sent to the app.
- **Decision:** the user's, November 14: read the agent's own title and
  remove the promise that Noon never reads prompts or transcripts.
- **Sources, in the order to prefer them; measure before choosing** (two
  real runs of each agent: which source gives a title, when it first
  appears, how often it changes):
  1. **The terminal title** the agent sets in Noon's own terminal (OSC 0
     and 2). Noon owns that terminal and any terminal app shows this text
     on its tab; no file is read; it works for every command-line agent.
     Codex can be told what to put there for Noon's terminal with `-c
     'tui.terminal_title=["thread-title"]'`.
  2. **Claude's transcript:** the `ai-title` and `custom-title` lines of
     the file whose path the hooks give. Read only lines of those two
     types, from where the last read ended, and keep nothing else.
  3. **The instruction's first line**, as today, until a title arrives.
- **How:** in the runtime, so hosts and terminals nobody has opened work
  the same. A scanner on the terminal's output in the supervisor watches
  for title sequences and changes no byte: sequences split across reads,
  both terminators, a 256-byte cap. The title is untrusted text: control
  characters and spinner glyphs removed, one line, 80 characters, never
  used in a path or a command. It is stored on the task with its source,
  updated at most every 2 s, and included in the snapshot.
- **Docs, in the same commit:** remove the promise where it is made
  (`README.md:31-32`, `docs/NOON_HELP.md:659`,
  `docs/RELEASE_USER_GUIDE.md:333-336`, the provider contract, the
  worktable's scope row) and say in Help's privacy section what Noon reads
  from an agent: its hook events, the terminal output Noon stores, and its
  conversation's title. The website follows in PL27.
- **Checks:** unit tests for the scanner (split, oversized, hostile
  input); the real runs in `build/PL6/`; an app from before this ticket
  still reads the snapshot (the upgrade probes); runtime gate.

### PL7 — Rows that say what a task is

- **Result:** a task's row reads as the task: its title, then its state in
  words; merged tasks fold away; a task can be renamed.
- **What the user sees:**
  - First line: the title (the user's own name for it if they gave one,
    else the agent's title, else the instruction's first line), with the
    agent's colour and number as its mark.
  - Second line: what it is doing or waiting for: "Working in
    Runtime/src/…", "Needs approval: run a command", "Waiting for you",
    "Finished 4 min ago · 6 files · merges cleanly". Project and computer
    as today.
  - Sections: Needs you, Working, Finished, and Merged, closed, with a
    count.
  - **Rename Task…** on the row. The map's agent card, the Attention list
    and notifications use the same title; Settings has "Show task titles
    in notifications", on.
  - A row whose work merges cleanly offers **Merge…** on hover (PL10).
- **How:** `session.rename` stores a display title in the runtime
  (today a title can't change: `Runtime/src/server/start.rs:56-72`).
  Ordering in `Core/Sources/AtlasCore/TaskListOrder.swift`; the row in
  `Atlas/Models/TaskRowModel.swift` and `Atlas/Views/TaskRowViews.swift`.
  Search matches titles.
- **Checks:** Core tests for ordering and for which title wins;
  `scripts/test_task_rows.sh`; PL0's pictures of the six states at both
  widths with no clipped title; Help and checklist rows.

---

## From finished to merged

### PL8 — Changes you can read

- **Result:** the whole change in one scroll, coloured like code, with the
  changed words marked and keys to move from change to change.
- **Today:** one file at a time; Git's raw patch; whole lines tinted; no
  syntax colours even in File mode
  (`Atlas/Views/FileViewer.swift:587-610`); nothing collapsed; nothing to
  jump by; 256 KiB a patch (`Runtime/src/review.rs:20`).
- **What the user sees:** every changed file one after another, each under
  a bar with its path, status and +/− counts, which closes it. The file
  list beside it becomes an outline: click to go there, and it shows where
  you are. Lines carry syntax colours over the green and red; inside a
  changed line the changed words are marked; long unchanged stretches fold
  to "42 unchanged lines" and open on a click. ⌥↓ and ⌥↑ go to the next
  and previous change, ⌥⇧↓ and ⌥⇧↑ to the next and previous file.
- **How:** parse the patch once into a model in Core (files, hunks, lines
  with old and new numbers), tested against what Git really prints:
  renames, binary files, "no newline at end of file", mode changes, CRLF.
  Word marks from a token diff of each removed-and-added run, skipped past
  2,000 characters a line or 200 lines a run. Colours through the path
  open documents use (`Atlas/Models/InspectionCoordinator.swift:829-835`),
  for the files in view, within the limits documents have. Files load as
  they scroll into view. New files for the new views: `LiveChangesView.swift`
  has no room.
- **Bars:** the fixture's nine-file change paints in 150 ms and scrolls
  without dropped frames in the harness; a 300-file, 20,000-line change
  opens in 500 ms.
- **Checks:** Core tests for the parser on a corpus made by real `git
  diff`; the numbers in `build/PL8/`; PL0's pictures; Help's "Reviewing and
  merging".

### PL9 — Side by side when there's room

- **Result:** Changes offers Unified or Side by side when its pane is 900
  points wide or more (Focus Details gives that), remembered.
- **How:** a second drawing of PL8's model: old on the left, new on the
  right, lines paired, the same colours, marks, folding and keys.
- **Checks:** PL0's pictures at 900 and 1,400 points; Core tests for
  pairing.

### PL10 — One step to merged **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** from "the agent finished" to "it's in my branch" in two
  clicks, with the commit, the merge and the workspace's end in one sheet.
- **Today:** about 14 clicks and four modal surfaces: Stage All, a typed
  message (there is no default, `Atlas/Models/WorkspaceCommitModel.swift:77`),
  Commit, Merge…, Merge, the task's menu, Stop Task…, Stop Task, Free This
  Workspace…, Free…, a tick, Delete Workspaces, Done.
- **What the user sees:** **Merge…** is offered in Changes and on the row
  whenever the agent isn't working, uncommitted files or not. Its sheet
  lists, each with a tick:
  - "Commit 6 uncommitted files", the files named, the message filled with
    the task's title and editable;
  - "Merge into main", with the check's answer beside it;
  - "Then stop the agent and free this workspace", or "Keep the workspace";
  - "Push main", unticked.
  One button, **Commit and Merge**. Each step shows as it runs; a step that
  fails stops the rest and says what happened and what was and wasn't
  done.
- **How:** the existing requests in order: `session.git.stage`,
  `session.git.commit`, a fresh `session.integration.preflight` on the new
  commit, `session.integration.merge`, then `session.stop` and PL13's
  freeing. No new Git behaviour: every guard each request has today stays
  (the agent working, `index.lock`, hooks, the expected commit).
- **Checks:** store tests against the stand-in runtime for the sequence
  and for a failure at each step (a hook refuses the commit and nothing
  merges; a conflict appears after the commit; the merge's hook fails);
  quitting part-way leaves Git consistent and is reported on reopening;
  the checklist row records the click count.

### PL11 — Update from main, and ask the agent **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** a task that has fallen behind or would conflict has a next
  step in one click.
- **Decision, from research (the user's instruction, judged on
  reliability, maintainability and scale):** Noon does itself what is
  mechanical and certain, and hands the agent what needs judgement, as a
  message the user sends.
  1. **Update from 'main'** is mechanical. When merging the project's
     branch into the task's branch is clean (the check's own proof, the
     other way round), Noon makes that merge commit in the task's
     workspace. It is refused while the agent works or files are
     uncommitted.
  2. **Ask Agent to Resolve…** is judgement. Noon prepares a message
     naming the branch and the conflicting files, shows it for editing,
     and pastes it into the agent's input in the task's terminal. The user
     reads it there and presses Return. Noon never presses Return.
  3. Committing is mechanical: PL10 does it, so no "ask the agent to
     commit".
- **Why paste and not send:** a menu or an approval can hold the agent's
  input, and a pasted Return would answer it, while a paste alone confirms
  nothing. Both agents take input while they work, so Noon keeps no model
  of the agent's screen. It works for any agent in the terminal and has
  nothing to keep up per agent version. The user sees exactly what is said.
- **How:** `session.input` (`docs/PROTOCOL.md:56`) with bracketed-paste
  marks when the terminal has asked for them, and never a line ending. The
  button opens the task's Terminal tab first. It is offered when the hooks
  say the agent is at rest and is off, with the reason, while an approval
  is pending. An ended agent is resumed first (Resume Agent exists). The
  message's words live in `UserText`: "Merge `main` into this branch and
  resolve the conflicts in these files, keeping what both sides intended:
  … Run the tests if you can, commit, and tell me what you chose."
- **Checks:** Terminal tests for the paste (marks, no line ending, 4 KiB
  pieces); store tests for when the button is on; one real run of each
  agent showing the text lands in the input and isn't sent; integration
  tests for Update (clean; a conflict refused with nothing changed; the
  agent working; interruption).
- **Not here:** sending a remark about selected lines of the diff to the
  agent. It is the same mechanism and a natural next ticket.

### PL12 — Pull requests **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** a task's work can be pushed as a branch with a readable name
  and its pull request opened in the browser, and the row says where the
  work stands.
- **What the user sees:** **Push Branch…** in Changes and on the row. The
  sheet shows the exact command, the commit, the remote name
  `noon/<title as a slug>-<four characters of the task's id>` (editable),
  and "never forced, no tags". After the push, **Open Pull Request** opens
  the host's compare page. New commits later: **Push 2 New Commits**. After
  a fetch, a row whose work is in the remote's branch says "Its changes
  are in origin/main".
- **How:**
  - The local branch stays `atlas/<id>`: `iso-code` fixes it and cleanup
    and the Repository tab key on it. The readable name is the push's
    destination: `git push <remote>
    refs/heads/atlas/<id>:refs/heads/noon/<slug>`, recorded on the task.
  - A new request, `session.branch.push`, modelled on the project's Push
    (`Runtime/src/git_panel.rs:1144-1180`): confirmed, bound to the commit
    shown, never forced (a remote branch with other commits is refused
    with that reason and no way to force), pre-push hooks run, the
    Repository tab's sign-in rules, run from the workspace on the
    project's computer.
  - No API, no token, no `gh`: the compare page works for anyone signed in
    to their browser, and works with GitHub Enterprise and forks. GitHub:
    `/compare/<base>...<branch>?expand=1`; GitLab and Bitbucket their
    equivalents; an unknown host gets Copy Branch Name.
  - A parser in Core turns a remote's address into its web address
    (`git@host:owner/repo.git`, `ssh://`, `https://`, ports, credentials
    stripped), with a table of tests.
  - The slug: lowercase letters, digits and hyphens from the title, 40
    characters, a valid ref name, "task" when nothing is left.
  - "Its changes are in origin/main": by ancestry, or, for squash and
    rebase merges, when merging the task's commit into the fetched branch
    changes nothing (`git merge-tree --write-tree` gives that branch's own
    tree).
- **Checks:** integration tests against a local bare remote: the name
  created; a later push; a diverged remote refused; a hook's refusal; the
  commit changing between sheet and push; the squash, rebase, plain merge
  and partial cherry-pick cases of "contained" (the last must say no).
  Help; the site's FAQ in PL27.

### PL13 — Free merged workspaces automatically **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** a workspace whose work is safely elsewhere is freed without
  anyone opening Workspace Cleanup. The user sees what was freed and can
  turn it off.
- **Decision:** the user's, November 14. It replaces "Safe manual cleanup
  ships" in the release scope and takes "Automatic or background cleanup"
  off the deferred list.
- **What may be freed with no click:** everything today's proof requires
  (`docs/PROTOCOL.md:973-1060`), and also all of:
  1. the agent has ended, and the task was merged, or found contained,
     three days ago or more (the setting: 1, 3 or 7 days, or never). Noon
     never stops an agent to free its workspace; PL10's ticked "then stop
     the agent and free" is the user's own click;
  2. the work is merged by ancestry, or pushed and contained (PL12). The
     `atlas/<id>` branch is deleted only when merged by ancestry, as
     today; otherwise it stays, so no commit becomes unreachable;
  3. the ignored files in it are only: files PL3 brought along, unchanged
     since; folders Noon knows as dependencies or build output (the
     folder-setup list); `.DS_Store` and Claude's
     `.claude/settings.local.json`. Any other ignored file keeps the
     workspace and lists it in Cleanup as "has files only you can judge";
  4. no file of it is open and unsaved in Noon, and it is within the 2 GiB
     and 30 s checking budget.
- **What the user sees:** the first time a workspace qualifies, one
  explanation with **Turn On** and **Not Now**. Settings → Workspaces has
  the choice. The sidebar's foot shows "12.4 GB in finished workspaces · 3
  can be freed" and opens Cleanup, which gains a **Freed automatically**
  list (title, project, size, when) kept for 30 days.
- **How:** one proof. The freeing goes through
  `session.workspace.cleanup.commit`, which already proves everything again
  itself ("preview JSON or a UUID alone grants no removal authority",
  `PROTOCOL.md:1068-1074`), with a reason of "automatic" that makes the
  runtime add rules 1–4, so a fault in the app can't widen them. The
  runtime does the scheduling, so a host's helper frees too: when nothing
  is starting, merging or cleaning, one workspace a minute, never in the
  first five minutes. An interrupted freeing follows CL8: it needs
  attention and is never retried by itself. The scheduler's checks also
  supply the standing total, which the Known limit said needed background
  previews.
- **Checks:** runtime tests in which each rule alone keeps the workspace;
  data-preservation fixtures (uncommitted, untracked, unmerged, an unknown
  ignored file, a changed brought-along file, over the budget); the
  scheduler racing a start, a merge and a manual cleanup; interruption at
  each journal step and restart; the day count with a set clock; the SSH
  fixture; the whole cleanup regression (CL0–CL8, LF1–LF2). The fresh
  review reads for one thing: can this delete anything a user could miss.
- **Docs:** the worktable's scope and deferred rows, `docs/ISO.md:88`,
  Help's cleanup section, the checklist.

---

## The first minutes

### PL14 — The first session, guided

- **Result:** a newcomer is walked once from an empty window to two agents
  on their own project's map.
- **What the user sees:** small callouts on the real controls, one at a
  time, with **Skip Guide** always there; it never returns once finished
  or skipped, and Help → Show the Guide Again brings it back.
  1. Tools, as today, with a button to each maker's install page for a
     missing agent.
  2. Add a project. While its map builds: what the boxes and tiles are.
  3. PL4's trust question and PL3's setup suggestion, in their place.
  4. Start two tasks, with two small suggestions that suit any repository,
     or the user's own. The callout says why two.
  5. The first token on the map: "That's Agent 1, on the file it just
     read." The first row that needs the user: where to answer.
  6. The first finished task: Changes, then Merge….
  7. A last card with Help.
- **How:** a small state machine in Core driven by facts the store already
  has (a project exists, a map arrived, a token moved, a task needs input,
  a task finished), with no timers; overlays placed by SwiftUI anchors;
  never in the way of a click; Reduce Motion and VoiceOver honoured; kept
  in the app's preferences; shown to new installs only. Apple's TipKit was
  considered and not chosen: when it shows a tip can't be driven from a
  render or a test.
- **Checks:** Core tests (skipping, reopening part-way, facts arriving out
  of order, the project removed mid-guide); PL0's picture of each callout;
  checklist rows.

### PL15 — Help in a window

- **Result:** Help opens inside Noon: readable, searchable, and reachable
  from an error.
- **Today:** `NSWorkspace.shared.open` on a bundled `.md`
  (`Atlas/Models/AtlasStore.swift:858-862`).
- **What the user sees:** a Help window with the sections listed on the
  left and the page on the right, ⌘F, and "Learn More" on an error opening
  the section that explains it. The first page is **Start here**, forty
  lines at most.
- **How:** draw the bundled Markdown natively, without a web view,
  covering what the three bundled documents use; a build check fails if one
  uses anything else. `docs/NOON_HELP.md` is reordered (Start here first,
  reference after) and loses its notes about unreleased builds. The same
  Markdown is what the website publishes (PL27), so there is one source.
- **Checks:** a test that parses every bundled document with nothing
  unsupported and every link resolving; PL0's picture; the checklist.

### PL16 — Plain words

- **Result:** nothing in the window needs Noon's internals to understand.
- **Today:** strings such as "No provider or Git observations retained."
  (`Atlas/Views/SessionInspector.swift:446`), "Changes attribution is stale
  while source membership refreshes." (`Atlas/Views/GraphInspector.swift:56`),
  "Workspace review returned a different session identity."
  (`Atlas/Models/SessionReviewModel.swift:73`), "Arguments as a JSON array"
  (`Atlas/Views/LiveSessionsView.swift:69`), and "On branch atlas/<uuid>"
  (`Atlas/Views/LiveChangesView.swift:107`).
- **How:** one pass over `Core/Sources/AtlasCore/UserText*.swift` and the
  views' own strings. The words a user is expected to know: project, task,
  agent, workspace, branch, commit, merge, map, system, file. Each message
  says what happened and what to do next. A task's branch is shown by the
  task's title; Copy Branch Name keeps the real one.
  `scripts/check_user_text.py`, in the fast gate, fails on a list of words
  (provider, observation, evidence, retained, membership, session
  identity, runtime) in user-visible strings.
- **Checks:** the script; tests that assert strings are updated; the
  changed strings listed in the commit message.

---

## The look

The reference is Zed and Ghostty. Each ticket shows its before and after as
PL0 pictures in `build/PL<n>/`, and its visual acceptance is the user's.

### PL17 — One scale

- **Result:** every spacing, radius and text size in the window comes from
  a named scale, and a check keeps it so.
- **The scale** (a starting point; adjust with the pictures): spacing 2, 4,
  8, 12, 16, 24, 32; radius 0 for panes, 4 for controls and rows, 8 for
  cards, sheets and popovers; text 11, 12, 13, 15, 20; row heights 24, 28
  and 44 for two lines; lines one pixel.
- **How:** `AtlasTheme.Space`, `.Radius` and `.TextSize`, then a mechanical
  replacement of each literal by the nearest step. No redesign here, so
  the diff can be reviewed. `scripts/check_spacing.py`, in the fast gate,
  refuses a bare number in `.padding(`, `spacing:`, `cornerRadius:` and
  `.system(size:` under `Atlas/Views`, outside the theme and the map's
  drawing files (`WholeMap*.swift`, `MapAgentTokens.swift`,
  `MapGroupLabels.swift`), whose sizes MAP_ZOOM_SPRINT.md measured.
- **Checks:** the script; PL0 before and after with no text newly cut;
  the existing view harnesses.

### PL18 — The window, edge to edge

- **Result:** the window's frame is quiet: panes meet at hairlines, tabs
  look one way, and the terminal fills its pane.
- **What changes:**
  - One tab style in all four places (document tabs, a task's Terminal and
    Changes, the sidebar's Projects, Tasks and Explorer, and Changes'
    project switch): flat text, the current one marked by a thin amber
    line. The filled segmented control stays for choices that aren't
    navigation.
  - The terminal: one background for terminal and pane (today `0c0a09`
    inside `0f0e0c`), no inset box, its own inner padding.
  - Dividers: a one-pixel line with a six-point area to grab (today six
    points drawn, with a grip, `Atlas/Views/WorkspacePanesView.swift:65-113`).
  - The title bar and toolbar as one compact row, with New Task the only
    filled button.
  - No card inside a pane that is already a surface; a task's header keeps
    its agent's colour as an edge, not a wash.
  - Increase Contrast and Reduce Transparency honoured.
  - Try a smaller minimum than 1120 × 720, with the sidebar closing
    itself below it; decide from the pictures.
- **Checks:** PL0 before and after; `scripts/test_panes.sh`; behaviour
  unchanged.

### PL19 — Lists and rows

- **Result:** every list in the window (projects, tasks, files, changes,
  computers) is built from one row.
- **What changes:** heights from the scale; the theme's neutral selection
  everywhere (today projects, Changes and computers use `raised`, and
  projects add an amber outline: `Atlas/Views/NavigatorRails.swift:191`,
  `:234-239`); one hover; one chevron size; one status pill (`StatusBadge`,
  with `SessionStatusPill` retired); one icon size per row height; counts
  in the monospaced face; one empty state (`EmptyState`).
- **Checks:** PL0 before and after; the task-row and Explorer harnesses.

### PL20 — Sheets, buttons and headers

- **Result:** every sheet, every button of a kind and every details header
  is laid out the same way.
- **What changes:** one sheet layout (title, padding, buttons at the
  bottom right) for the eight sheets; one primary button (Merge… is a
  system button beside an amber Commit today,
  `Atlas/Views/LiveChangesView.swift:372`); `RepositoryActionButtonStyle`
  folded into the shared styles; one Reconnect; one header for the five
  inspectors (today three insets and three title sizes).
- **Checks:** PL0 before and after.

### PL21 — Your terminal font

- **Result:** Settings → Terminal: the font, its size and line height, for
  terminals, diffs and the editor.
- **Today:** the system's monospaced font at a size the user can change
  (`Terminal/Sources/AtlasTerminal/TerminalPresentation.swift:168`).
- **How:** a picker of the fixed-width fonts installed; the system's font
  when the chosen one is gone; cell sizes worked out again on a change.
  The theme stays Noon's.
- **Checks:** Terminal tests of cell sizes with three fonts; PL0's
  picture.

---

## Details that cost trust

### PL22 — Stop ends what the agent started **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** after Stop Task, no process the agent started for that task
  is left, or Noon names the ones that are.
- **Today:** Stop signals the terminal's foreground group and the agent's
  own group, then kills after 750 ms (`Runtime/src/supervisor.rs:206-215`,
  `:797-814`). Commands in sessions of their own (Claude's background
  shells, Codex's commands, MCP servers) aren't signalled; this was never
  checked with a real agent. `Runtime/src/background.rs:30-67` already
  finds the agent's tree across sessions.
- **How:** measure first: with each real agent, start a dev server in the
  background, stop the task, list what remains. Then, while a task runs,
  keep a record of every process seen in the agent's tree (its id and
  start time). On Stop, after the agent's own 750 ms, signal each one
  still alive whose id and start time match, then kill. Never signal by
  working folder: the user's own editor and shell may be in the workspace.
  Stop Task… says how many commands it will also end.
- **Checks:** process-lifecycle tests (a child in its own session, a
  double fork, a reused process id that must not be signalled); the real
  runs before and after in `build/PL22/`; the SSH fixture; the Known limit
  rewritten.

### PL23 — Feedback and crash reports

- **Result:** a user can send what went wrong from inside Noon in a
  minute, and is offered the chance after a crash. Nothing is sent without
  a click.
- **What the user sees:** Help → Send Feedback…: what happened, an
  optional address for a reply, "Attach diagnostics" ticked with **Show
  What's in It**, and Send. After Noon or its background service quit
  unexpectedly, on the next opening: "Noon quit unexpectedly. Send the
  report?" with **Show Report**, **Send** and **Don't Send**. Help →
  Report an Issue opens the public tracker with the versions filled in.
- **How:**
  - Crashes are found by looking in `~/Library/Logs/DiagnosticReports` for
    `Noon-*` and `atlas-runtime-*` files newer than the last opening. No
    crash SDK.
  - One destination type in the app. Until the user's endpoint exists,
    Send writes an email to the support address with the zip attached,
    through the system's share service; afterwards it posts to one HTTPS
    address at thenoonlight.com that takes up to 10 MB, keeps it and sends
    a notice. The endpoint is the site's work and needs the user's account.
  - The zip is Save Diagnostics' own, with the home folder written `~`.
  - Each release keeps its debug symbols (`docs/RELEASE_PACKAGING.md`), so
    a report can be read.
  - The support address in Help, the install guide and Send Feedback… (planned
    as `support@thenoonlight.com`; the owner's Gmail for now, November 16).
- **Checks:** unit tests for finding crash files, the `~` rule and the
  size cap; a local server for the post; a test that no other path opens a
  network connection; the checklist.
- **The user's part:** the mailbox, the endpoint, and issue templates in
  `noon-releases` (public, issues already on).

### PL24 — Names a user reads

- **Result:** no "Atlas" and no raw id in words Noon writes for the user.
  What only tools read stays as it is.
- **What changes:** Noon's own screens show a task's branch by the task's
  title (with PL16). New merge commits read `Merge Noon task "<title>" into
  main`; their `Atlas-Session:` and `Atlas-Source:` trailers
  (`Runtime/src/merge.rs:635-638`) become `Noon-Task:` and `Noon-Source:`
  once whatever reads them accepts both. The plugin Claude Code lists,
  `atlas-observer`, "Local Atlas session status"
  (`Runtime/src/provider.rs:210`), is renamed if that doesn't change what
  Claude asks the user.
- **What stays, for the reason HISTORY.md gives (data and integrations
  carry over):** the bundle id and data folder, `atlas-runtime` and
  `atlas-layout`, the `ATLAS_*` variables, `.git/atlas-iso`, the local
  `atlas/<id>` branches, and Codex's hook command, whose text is what
  Codex's trust is tied to.
- **Checks:** merge tests for old and new trailers; a real Claude Code run
  showing no new question; a search of user-visible strings for "Atlas".

### PL25 — Cleanup on a host's older Git **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** Workspace Cleanup, by hand and automatic, works on Git 2.39,
  which Debian 12 ships, and a host whose Git is older than Noon supports
  is told so when it connects.
- **Today:** the proof runs `git var GIT_CONFIG_SYSTEM` and its siblings
  (`Runtime/src/workspace_cleanup_preview.rs:331`), which Git 2.39 lacks,
  so every workspace is kept (`build/RC15/linux-validation-review.md`,
  M1). The user deferred it for 0.4.0; with PL13 it decides whether a
  host's disk ever empties.
- **How:** find the same configuration and attribute paths in a way older
  Git supports, keeping the configuration-race, content and deletion
  safeguards. Find out whether Ubuntu 22.04's Git (2.34) can be supported
  the same way; state the oldest Git Noon supports on a host, and check it
  when connecting, so an older one is told plainly at the start.
- **Checks:** the cleanup suites natively on Git 2.39 and on the oldest
  supported version in containers; a fresh review; the Known limit
  removed.

### PL26 — The map survives an update **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

- **Result:** after an update that reads files differently, each project
  shows its last complete map and tiles at once, says "Updating for this
  version: 4,100 of 31,435 files", and changes over when the new index is
  whole.
- **Today:** a new extractor version drops every file's stamp and marks
  the index as building (`Runtime/src/codegraph/base.rs:250-254`,
  `Runtime/src/codegraph/store.rs:747-763`); the tiles shown are kept only
  in memory, so after reopening into a rebuild the frames read "Indexing
  files…" (`Atlas/Models/ArchitectureMapListings.swift:53`, `:83-86`).
- **How:** keep the last complete index readable while the new one builds
  beside it, and swap in one step; rebuild the projects on the map first.
  Say what it costs in disk while both exist.
- **Checks:** runtime tests: after a version change the old pages are
  still served, marked as updating; killed part-way, the old pages are
  still served and the rebuild starts again; the swap is one step; the old
  index's space is returned. Numbers on cal.com in `build/PL26/`.

---

## Telling people

### PL27 — The website for the launch

Pushing the site is outside AGENTS.md's standing permissions: prepare it as
a branch of `snehith01001110/theNoonLight` and push at the user's word, then
check Pages and the live page.

- **Headline:** the promise, in the user's words to approve: "See every
  agent." Under it: Noon runs Claude Code and Codex side by side, and its
  map shows where each one is working, what they share and what will
  collide.
- **Status and price:** "Public beta. Free now; a paid version will come
  later, and we'll say what stays free before anything changes." (the
  user's words to approve). "Private beta" and "Contact for beta" go.
- **Sections:** the map first, then starting a task (setup, trust once),
  review (the readable change, two clicks to merged), pull requests,
  automatic cleanup, computers over SSH.
- **Trust:** no account and no analytics, still true; a report leaves only
  when the user presses Send; Noon reads the title an agent gives its
  conversation. The sentence that Noon never reads conversations goes.
- **Questions:** the pull-request answer changes; requirements stay Apple
  silicon and macOS 27, with why.
- **Help:** the bundled Markdown published as pages, from the same files.
- **Links:** the issue tracker, the support address, release notes.
- **Pictures:** the map drawn by the real renderer (`render_map.sh`) with
  agents on it, and a place for the user's recording.

### PL28 — The launch walk-through (the user's)

A stranger's first hour, done by the user on the candidate build; about
ninety minutes. Agents prepare the list as checklist rows and mark nothing
passed. Every finding becomes a ticket.

1. A new macOS account on macOS 27: download from the site, open it, no
   Command Line Tools, no agents; follow the guide's install buttons.
2. The guide on a real project: trust once, the setup suggestion, two
   tasks, the tokens, an agent waiting, a notification.
3. Read a change, then Commit and Merge in two clicks; the workspace
   freed.
4. Push Branch and Open Pull Request on a test repository.
5. Stop a task that started a dev server; nothing is left running.
6. Send Feedback; the offer after a forced quit.
7. Install 0.4.0, update to the candidate through Check for Updates;
   history kept; the map shown while it updates.
8. A Debian 12 host: add it, run a task, clean up.
9. The window beside PL0's pictures.

Also the user's, before any marketing: the Sparkle key backed up and moved
out of the repository (already under Waiting on the user), the support
mailbox, the report endpoint, the tracker's templates, and a recording of
sixty to ninety seconds for the site.

---

## Left out, and why

- **Older macOS (14, 15, 26):** the user's decision, launch on 27. It is
  the largest limit on who can try Noon, and the second-Mac check stays
  open in the worktable.
- **A light appearance:** the reference look is dark, and every colour is
  a fixed dark value (727 uses). After launch.
- **A demo project and usage analytics:** offered, not chosen.
- **The agent's last message on a row:** the user chose the title only.
- **Remarks from the diff to the agent:** PL11's mechanism makes it small;
  the user didn't tick it as a pain.
- **A command palette, more agents' hooks (Gemini CLI, OpenCode),
  accounts and billing, team features, Intel:** after launch.
- **Renaming local task branches to `noon/<id>`:** a change in `iso-code`
  with upgrade handling. PL12 gives the remote branch a readable name and
  PL16 and PL24 hide the local one in Noon. For the user to decide later.

## As measured

**PL2, November 16** (`scripts/measure_task_start.py`, ten starts alone and
three together, stand-in agent; `build/PL2/`). Load average 6-7 while measured
(other gates ran); this repository was measured again at about 6.

| Repository (files) | Starts | Median total (PL1) | Median total | Max | checkout | waiting |
| --- | --- | --- | --- | --- | --- | --- |
| atlas (1,115) | 10 alone | 1.58 s | 0.96 s | 1.04 s | 0.45 | 0.12 |
| atlas | 3 together (PL1: 4) | 2.75 s | 2.12 s | 2.49 s | 0.43 | 0.60 |
| excalidraw (1,315) | 10 alone | 1.27 s | 1.05 s | 1.06 s | 0.53 | 0.12 |
| excalidraw | 3 together (PL1: 4) | 3.64 s | 2.30 s | 2.66 s | 0.49 | 0.60 |
| cal.com (7,702) | 10 alone | 2.35 s | 1.95 s | 3.00 s | 1.40 | 0.13 |
| cal.com | 3 together (PL1: 4) | 6.74 s | 6.38 s | 6.84 s | 1.61 | 2.01 |

The checkout is now about half of a start (0.45 of 0.96 s here, 1.40 of 1.95 s
on cal.com); both bars are met without preparing workspaces ahead.

**PL6, November 16** (two real runs of each agent, a one-word prompt, in a
worktree of this repository, which both already trust; `build/PL6/real-runs.jsonl`):
the terminal title is the source for both, so Claude's transcript isn't read.

| Agent | Titles set, seconds from start | Noon keeps |
| --- | --- | --- |
| Claude Code 2.1.325, run 1 | 0.7 "✳ Claude Code", 1.8 "✳ Ok" | "Ok" |
| Claude Code 2.1.325, run 2 | 0.2 "✳ Claude Code", 1.2 "✳ Ok reply" | "Ok reply" |
| Codex 0.169.0 (`tui.terminal_title=["thread-title"]`), run 1 | 0.9 its thread's id, 4.8 "Reply with ok" | "Reply with ok" |
| Codex 0.169.0, run 2 | 0.7 its thread's id, 4.9 "Reply with ok" | "Reply with ok" |

**PL1, November 16** (`scripts/measure_task_start.py`, this Mac, a stand-in Claude
Code that answers the SessionStart hook; disposable local clones; ten starts one at
a time, then four at once; medians of the runtime's own phases in seconds;
`build/PL1/`):

| Repository (files) | Starts | Median total | Max | checks | login_environment | agent_check | waiting | checkout | baseline | copies | supervisor_start | launch_lock | agent_setup | spawn |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| atlas (1,095) | 10 alone | 1.58 s | 2.51 s | 0.04 | 0.00 | 0.00 | 0.21 | 0.60 | 0.17 | 0.00 | 0.17 | 0.05 | 0.36 | 0.00 |
| atlas (1,095) | 4 together | 2.75 s | 4.47 s | 0.05 | 0.00 | 0.00 | 0.91 | 0.56 | 0.12 | 0.00 | 0.15 | 0.58 | 0.30 | 0.00 |
| excalidraw (1,315) | 10 alone | 1.27 s | 1.90 s | 0.04 | 0.00 | 0.00 | 0.15 | 0.54 | 0.11 | 0.00 | 0.10 | 0.05 | 0.27 | 0.00 |
| excalidraw (1,315) | 4 together | 3.64 s | 4.63 s | 0.03 | 0.00 | 0.00 | 1.33 | 0.65 | 0.14 | 0.00 | 0.13 | 0.77 | 0.32 | 0.00 |
| calcom (7,702) | 10 alone | 2.35 s | 2.50 s | 0.03 | 0.00 | 0.00 | 0.15 | 1.54 | 0.11 | 0.00 | 0.11 | 0.05 | 0.29 | 0.00 |
| calcom (7,702) | 4 together | 6.74 s | 9.54 s | 0.03 | 0.00 | 0.00 | 3.11 | 1.83 | 0.12 | 0.00 | 0.17 | 0.89 | 0.34 | 0.00 |

Read: alone, the checkout is the largest phase (0.5–1.5 s, the most on cal.com),
then the agent's setup (0.3 s, its `claude --version` included) and the waits
around the worker and supervisor processes (`waiting` about 0.15 s alone, and
`baseline` and `supervisor_start` about 0.1 s each, which look like the control
loop's 50 ms tick). Together, starts queue for the project's lock twice: before
the checkout (`waiting`, up to 3 s on cal.com) and again before the launch
(`launch_lock`, up to 0.9 s). PL2's bars (1 s on this repository, 3 s on cal.com)
hold for cal.com alone and are 0.6 s short on this repository.
