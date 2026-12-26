# Noon Help

## Start here

Noon runs the coding agents you already use, Claude Code and Codex, several at
once on your own projects, and shows you where each one is on a live map of
your code. Each task works in its own workspace (a Git worktree on its own
branch); its changes reach your project's branch only when you merge them.

1. **Add a project:** File → Add Project… (⌘O), and choose your repository's
   folder. Its map builds in a few seconds: each box is a part of your code,
   each tile a file.
2. **Start two tasks:** type what you want in the New Task box and press
   Return; then another. Each gets its own agent, number and colour.
3. **Watch them work:** each agent's token sits on the file it last read or
   edited. A row under **Needs you** is waiting for an answer in its terminal.
4. **Review and merge:** when a task finishes, open its **Changes**, then
   **Commit and Merge…**. Nothing reaches your branch before that.
5. **Nothing to tidy up:** a merged task's workspace is deleted by itself once
   its agent has stopped.

A workspace isn't a sandbox: an agent can reach any files your permission
settings allow, so review its approval requests.

On a new install a short guide walks you through these steps on the real
controls, once; Help → Show the Guide Again brings it back.

The rest of Help is reference: what you need, each part of Noon in turn,
and what to do when something goes wrong. Search it with ⌘F. The map has its
own guide: [The systems map](MAP_GUIDE.md).

## What you need

- **An Apple Silicon Mac with macOS 27 (tested on 27.0.1).**
  The build targets macOS 14, but macOS 14/15 acceptance remains pending.
- **Git from Apple's Command Line Tools.** Noon uses `/usr/bin/git`, and the
  `git` first on your `PATH` to set up workspaces (the same Git when you open
  Noon from the Finder); you don't need the full Xcode app.
- **At least one agent, installed and signed in:** Claude Code, or Codex
  0.160.0 or later. Noon works with the latest versions as you update them;
  if a Codex update changes how Codex starts, Noon says so. Older Codex
  versions run only as a plain terminal from a saved draft. Noon
  uses your installed tools, account and permission settings. It doesn't
  install agents or sign in for you.

When something is missing, the welcome screen, the task composer and New Task
say what to install:
- **Install Command Line Tools** opens Apple's installer.
- **Rescan** looks again once you've installed or updated a tool, so you
  don't need to restart Noon.

Agents run with your login shell's environment, as in Terminal: what your
`.zprofile` and `.zshrc` set (API keys, proxies, and PATH folders from tools
such as pnpm, fnm, mise or pyenv) reaches them, even when you open Noon from
the Finder. Noon reads it once when it starts; after changing your profile,
quit and reopen Noon. If your profile takes longer than 5 seconds or fails,
agents get only Noon's basic environment, and Help → Troubleshooting → Reveal Logs says so. A
profile can skip slow steps when `ATLAS_RESOLVING_ENVIRONMENT` is set.

Noon looks for agents in that PATH and in `~/.local/bin`, Homebrew, and the
npm, nvm, Volta and bun folders.

## Getting started

1. **Add a project:** File → Add Project… (⌘O). Choose the folder that holds
   your code. A Git repository is added as it is (choosing a folder inside
   one adds the whole repository, and Noon says which); a folder without Git,
   or a repository with no commits yet, gets "Set up version control" first
   (below).
2. **Start a task:** type your instructions in the New Task box in the Agents
   list and press Return, or use New Task (⌘N) for more options. Choose
   Claude Code or Codex in the agent menu; Noon remembers your choice. You
   can also pick systems from the map as context for the agent. Instructions
   can be up to 32 KB, enough for a pasted brief or error log; the task is
   named by their first line. To give the agent images or files, paste them
   (⌘V), drop them on the box or click the paperclip: up to 10 files, 20 MB
   each and 50 MB together. They are copied to the task's computer when you
   press Return, a host's included, never into the project, and go when the
   task's workspace does. Claude Code and Codex are told where they are.
3. **Work with the agent:** answer its questions and approvals in its
   terminal. To give it more files, drop them on its terminal, or press ⌘V
   there with a screenshot copied: they are copied to the task's computer and
   their paths appear in the agent's input. Nothing is sent until you press
   Return.

**What a task's workspace holds:** each task works in its own workspace, a
fresh checkout of your project's current commit on its own branch (a Git
worktree). Edits you haven't committed aren't in it, and neither are files
Git ignores, such as `.env`, `node_modules`, `.venv` or build output, so the
agent installs or creates what it needs there, unless the project's setup
brings them along (below). Commit what the agent should start from before you
start the task. Making the checkout runs your Git filters (Git LFS fetches its
files) but never your repository's Git hooks; only Merge runs those. Each
workspace takes disk space until it is freed: by itself once the task is merged
and its agent has stopped, or when you remove the task (below, "Cleaning up
workspaces").

**Setup for new tasks:** in a project's details (select the project), the
**…** menu's **Setup for New Tasks…** chooses once what each new task starts
with:
- **Bring along:** files Git ignores that are copied from the project's folder
  into each new workspace, such as `.env`. Noon suggests local settings files
  it finds and what a `.worktreeinclude` file lists; dependency folders are
  offered unticked (a copied `node_modules` usually works; `.venv` is never
  suggested, it holds paths of the folder it was made in). Patterns are
  gitignore patterns, relative to the project's folder. Only ignored files are
  copied, never over a file the workspace already has, never from outside the
  project; links stay links, and on APFS each copy is a clone that takes no
  space until it changes.
- **Then run:** a command run in the workspace before the agent starts, such
  as `npm ci` (Noon suggests one from the lock file it finds, or a
  `conductor.json` setup script). Its output is the first thing in the task's
  terminal, with `NOON_PROJECT_ROOT`, `NOON_WORKSPACE` and `NOON_TASK_ID` set.
  If it fails or runs past ten minutes, the task says so and offers **Run
  Again** and **Start the Agent Anyway**; Stop ends it and everything it
  started. Noon never runs a command it finds in the repository: you choose
  and save it. A task's copies of other projects get their own project's
  setup. A resumed task isn't set up again.

## Working on another computer (SSH)

Choose **File → Add Project over SSH…**, pick an alias from your SSH config,
or enter `user@host[:port]`. An IPv6 address with a port uses brackets, such
as `user@[2001:db8::1]:2222`.

You need SSH access that works in Terminal, a Linux computer on Intel or ARM,
Git 2.39 or later (Debian 12's; Noon says so when a computer's is older), and the
agents you want to run installed there. Noon uses your usual SSH
configuration. Its connection terminal shows SSH's own host-key, passphrase
and password prompts; Noon never stores a password or forwards your SSH agent.
Check a new computer's fingerprint before accepting it.

Noon puts its helper in `~/.noon` on that computer. Choose a folder in the
browser, or enter its absolute path, then click **Add Project**. A folder without
Git, or a repository with no commits, opens **Set up version control** first.
Review the files, exclusions and Git identity, then choose **Set Up and Add**;
setup and its first commit happen on that computer only after confirmation.
Cancel returns to the host's folder browser. Agents and their separate
workspaces run on that computer. Its
projects appear under the computer's alias, with a connection dot; its tasks
say **on <alias>**. Changes, files, maps and Git actions work through the
connection. Install Git and agents on that computer, then use **Rescan**.

**Open in Terminal** opens a shell in the chosen folder over SSH. Finder and
local editor actions are available for this Mac's files. **Copy Path** for a
remote file includes its computer, for example `build-box:/home/me/repo/file`.
Noon doesn't copy the remote project onto your Mac.

Closing a pane or disconnecting leaves the computer's tasks running. They also
keep running when Noon quits; the quit question counts this Mac's tasks. Use
the computer's menu to reconnect, disconnect, or explicitly **Stop Noon's helper**
after its confirmation. Reconnecting restores the computer's saved tasks.

### If the connection drops

Noon keeps the last known tasks on screen and shows **Reconnecting to <alias>…**.
It does not mark tasks as ended from a broken connection. Input fails visibly
while disconnected. Tasks continue on the host; output, Changes and the map
catch up after reconnecting. Closing a pane never disconnects a computer.

Saved computers reconnect when Noon opens, even if they are initially offline.
Attempts pause while the Mac sleeps and resume on wake. For a saved computer
that needs a password or passphrase, choose **SSH Authentication…** from its
menu. Dismissing that existing prompt keeps the saved connection's attempt.
Disconnect and Stop Helper stay disconnected until you reconnect or reopen Noon.

Only one Mac controls a host at a time. A second connection takes over; the
first says **Connected elsewhere** and waits until you choose **Reconnect**.
A helper crash or host reboot leaves tasks **Interrupted**, with their workspace
and recovery explanation. Claude Code and Codex tasks can Resume there.
The helper exits after 15 minutes with no tasks and no connection; reconnecting
starts it again and restores saved projects and history.

If SSH warns **REMOTE HOST IDENTIFICATION HAS CHANGED**, Noon refuses the key.
Verify the new fingerprint with the computer's owner first. Only after confirming
it is the same computer, remove its old entry with `ssh-keygen -R <host>` in
Terminal (for a nonstandard port, use `ssh-keygen -R '[host]:port'`), then reconnect
and check the new fingerprint. Noon never accepts a changed key for you.

Helper updates come with Noon. An older helper keeps serving its running tasks;
Noon installs the new helper alongside it and switches automatically after the
computer is idle. The computer's tooltip shows its helper version and the task
count while it waits. The helper itself refuses an update if work starts meanwhile.
Reconnecting during this wait keeps the running tasks on their original helper.
If the helper is from a newer Noon, update Noon on this Mac; Noon leaves that
helper running. For a legacy or unknown helper version, finish its tasks, choose
**Stop Noon's helper**, then reconnect to update it.

Remove a computer's projects and finish its tasks before **Remove Host…**. It forgets the saved
connection and, unless you turn off **Also remove ~/.noon**, permanently removes the
helper, history and settings there, after its workspaces have been cleaned up. That needs
a connection; to forget a computer you can't reach, turn it off and the files stay.
There is no recovery copy. An interrupted removal can leave an old hidden
`.noon-removing-…` folder in the home folder; keep it until you've checked
what remains.

## Folders without Git

You can add an accessible project folder on your Mac or a connected Linux host,
including one that does not use Git yet. This does not mean every folder is
eligible: Git must be available on that computer, and the setup safety limits
below still apply. For your Mac, use **File → Add Project…**; for a host, use
**File → Add Project over SSH…**.

Noon keeps each agent's work apart and merges it back with Git, so a project
is a Git repository. When the folder you add isn't one, Noon offers to set it
up, and does nothing until you click **Set Up and Add**:

- **What Noon creates:** a hidden `.git` folder in your folder (a Git
  repository on branch `main`) and a first commit, "Initial commit", of the
  files there. Setup runs on the computer that holds the folder; no Git
  remote is added and nothing is pushed. Your files are not changed, moved or deleted.
- **What it leaves out:** build output and dependency folders it finds, such
  as `node_modules`, `.venv`, `target` beside a `Cargo.toml`, `build` or
  `dist` beside a `package.json`, `Pods` or `DerivedData`, and `.DS_Store`
  files. Each is a checkbox, all checked; Noon writes the checked ones into a
  new `.gitignore`. A folder that already has a `.gitignore` keeps it as it is,
  and nothing more is left out.
- **Your name and email:** the first commit uses Git's own name and email.
  If Git has none, the sheet asks, and Noon saves them in that repository only,
  never in your global Git settings.
- **A repository with no commits yet:** Noon records the current files (what
  your `.gitignore` allows) as the first commit, as your own `git commit`
  would, so **your repository's Git hooks run**. If one refuses, its output is
  shown, nothing is committed, and what you had staged is put back.
- **Warnings:** a large folder takes a few minutes, and Noon's map draws at
  most 250,000 files; a folder in iCloud Drive, Dropbox or another synced
  location gets a warning (Git and syncing clients don't mix well; a copy
  outside it is safer). Noon refuses your home folder, a whole disk, Desktop,
  Documents, Downloads and other protected system or account folders, a folder it can't write,
  and one with over 1,000,000 files and folders.
- **Cancel:** before the first commit starts, Cancel removes what Noon
  created (the `.git` folder and the `.gitignore` it wrote) and nothing else.
  Once the commit starts it finishes. If the task service stops during setup,
  it finishes or takes back the interrupted setup when it restarts.
  Disconnecting from SSH leaves the host's task service running.
- **To undo afterwards:** remove the project from Noon, then delete the
  `.git` folder (and `.gitignore`, if Noon wrote it) on the computer that holds
  the folder. On your Mac, Finder shows hidden files with ⌘⇧. For an SSH folder,
  use your file tools on that host. If you delete `.git` while the project is still in Noon,
  add the folder again and Noon sets it up anew.

## Working with tasks

- **Model, mode and effort:** New Task has **Model** (the agent's default,
  Claude Code's aliases or the models from the Codex CLI installed on the
  project's computer). Choose **Other…** to enter a model ID by hand, including
  models from a custom provider. Account access can vary for the listed Codex
  models. **Mode** lets you choose Plan first,
  Ask before edits, Edit without asking, or Work without asking (Claude
  Code's `--permission-mode` plan, manual, acceptEdits or auto; Codex's
  sandbox and approval options), and **Effort**: low, medium, high, xhigh or
  max (Claude Code's `--effort`; Codex's `model_reasoning_effort`). Not every
  model takes every level; what the agent does then is its own (its terminal
  says).
  **Other options** takes any further arguments; the modes that turn an
  agent's safeguards off, and Codex's `ultra` effort, are only there. Effort
  set both above and in Other options is refused. The composer's agent menu
  has Model, Mode and Effort too, and its agent button shows the chosen model
  and effort ("Claude Code · opus · high"). All are remembered per project and
  agent, and Resume keeps a task's. A model or effort you switch to in a
  task's own terminal (`/model`, `/effort`) becomes the project's choice for
  that agent, as the agents keep it for their new sessions; a later pick in
  Noon wins, and one written in Other options stays yours. A change made in
  another terminal, outside Noon or in another task, doesn't move a project
  whose task you didn't type in. To see it, Noon
  reads the effort Claude Code's hooks report and the model Codex's do, plus
  Claude Code's saved `model` (its `settings.json`) and Codex's saved
  `model_reasoning_effort` (its `config.toml`); nothing else of those files. **Other Command…** runs
  another agent or your own command with the same instructions.
- **Skills in the task box:** a skill named in the instructions runs when the
  task starts: in Claude Code start with `/name` and its arguments
  (`/release 1.2`), in Codex mention `$name` anywhere. Type `/` at the start
  (Claude Code) or `$` and a letter (Codex), in the composer or New Task, and
  the matching skills are listed with what each does and where it comes from
  (Project: committed in the repository; Yours: your own folders; Plugin).
  Up and Down choose, Return or Tab uses one, Escape closes the list; with no
  list, every key does what it did. The list is only a help: whatever you
  type is sent as typed, and a pasted `$PATH` opens nothing. Noon reads the
  skills' names and descriptions on the computer where the task will run
  (a project's committed skills, as the new workspace will hold them) and
  keeps none of it. Not listed, though typing them works: built-in commands
  (`/init`), Codex's plugin skills, Claude Code's project-scoped plugins, and
  skills only in "Also works in" projects. Map systems chosen for the task
  are added after your text, so they become part of a skill's arguments.
- **Starting:** a new task's row and terminal say what it waits for:
  **Waiting for another task's workspace** (another task's checkout, a merge or
  a cleanup is using the repository), **Checking out**, **Preparing its other
  projects**, then **Starting Claude Code** (or Codex). Help → Troubleshooting → Save Performance
  Report… includes how long each of your last starts took, phase by phase.
- **The Agents list** (the sidebar's second tab) shows your tasks, each led
  by its agent, in four sections, each with a count:
  **Needs you** (an agent waiting for an answer or an approval), **Working**,
  **Finished**, and **Merged** (tasks whose work is merged, folded until you
  open it), then your saved drafts. A task and its agent go by one name,
  with the agent's colour on the row's edge: the name you gave it, else the
  title its agent gave the conversation, else your instruction's first
  line. Under it, what the task is doing or waiting for ("Waiting for you",
  "Needs approval", "Edited server.rs in Runtime", "Finished 4 min ago"),
  then its agent kind and project, and on the right its Git work: lines
  added and removed (**+42 −8**), files changed, and commits ahead of (**↑**)
  and behind (**↓**) the branch it merges into; point at them for the
  sentence. A line follows only when there is something to know: where its
  changes meet another task's, that it works outside its workspace, or that
  it merged. **Rename…** (the row's context
  menu, the task's actions menu, the agent's menu on the map, or a click on
  the name at the top of the task) gives it your own name; leave it empty
  to go back. The map, the Attention list and notifications use the same
  name (Settings → Notifications → "Show task names" turns it off in
  notifications). Search matches names, instructions and projects. To run
  another agent or your own
  command, save a draft and open it from Drafts.
- **Opening a task:** its details pane has a **Terminal** tab (⌘1) and a
  **Changes** tab (⌘2); View → Reveal Task in Explorer (⌘3) shows its files
  in the sidebar. The Attention Inbox (⌘⇧I) lists tasks that are waiting for
  you.
- **Text size:** View → Bigger Text (⌘= or ⌘+), Smaller Text (⌘−) and Default
  Text Size change the terminals, diffs, files and the editor. Noon remembers
  the size. Settings → Appearance chooses the font (any fixed-width font on your
  Mac) and the line height for all of them, and whether long lines wrap and
  changes show side by side.
- **Theme:** Settings → Appearance → **Add Theme…** adds the dark themes in a Zed
  theme file (`.json`), and the whole window and its terminals take the first at
  once; your agents keep running. Choose between them and Noonlight there, or
  **Remove** one. To change a theme, edit its file and add it again. The
  theme's warning colour marks what waits for you, its error colour what
  failed; agents keep their own colours. Light themes aren't supported.
- **Stop Task…** (in the task's actions menu) ends the agent and what it
  started that still runs (a dev server, a watcher, even one in a session of its
  own; the confirmation says how many); its workspace and changes are kept. A
  program that only works in the workspace, such as your own terminal, is never
  stopped. For Claude Code and Codex, task actions → **Resume
  Agent** starts the agent again in that workspace with its conversation (for
  Codex, its newest conversation there). A task that can be resumed, such
  as one that stopped when Noon closed, shows a large **Resume Agent** over its
  terminal, which can't be used until you click it; its Changes tab stays
  usable, with **Resume** in a bar above.
- **What Noon shows about an agent:**
  - **Trust, once per project:** each task's workspace is a Git worktree of
    your project, and Claude Code and Codex trust a worktree when they trust
    the project's own folder. So each asks at most once per project, in the
    first task's terminal (and never, if you already use it in that folder);
    the answer covers every later task. Noon records no trust and changes no
    agent's settings. Codex's one-time "Hooks need review" is separate.
  - Claude Code: what it reads, edits and asks. The first time, Claude may ask
    whether you trust the project, with "No, exit" selected: choose "Yes, I
    trust this folder" in the task's terminal.
    Until Claude's hooks report, the task reads "Waiting for Claude".
  - Codex: its tools and when it needs you, through Codex hooks. Codex first
    asks "Trust this folder?" for the project (with "Trust and continue"
    selected), then, the first time, says "Hooks need review": trust Noon's
    hooks. Until they report, the task reads "Waiting for Codex"; a resumed
    Codex reports from your next prompt. Codex shows
    their command as `"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event`: for
    each task Noon sets `ATLAS_CODEX_HOOK` to its own `atlas-runtime`. Codex
    asks once more after you update from an earlier Noon, and each time you
    switch between this Noon and an earlier one. If you skip it, or a Codex
    version's hooks aren't available, Noon shows whether Codex is running and
    which files it writes.
  - Any other agent or command (Gemini CLI, OpenCode, your own): which files
    it writes, as it writes them, and "Working" while it writes and its
    terminal shows progress. Noon can't see what it reads.
  - When an agent's reply ends while a command it started still runs (tests,
    a build, a dev server), the task shows **Running in background** and
    notifies you only when the command ends. A command still running when
    you send your next prompt, such as a dev server, holds no later reply:
    those finish as usual.
  - A finished response doesn't mean the tests passed.

### A task that works in several projects

When a change spans projects (an API and the app that calls it), choose the
other projects under **Also works in** when you start the task. The agent
gets its own copy of each, beside its main one, and is told where they are.
Noon remembers the choice for each project; in the composer the remembered
projects show as a chip ("+ backend, ui") you can click to leave off for
one task.

It stays one task: one row ("also in backend, ui"), one agent on the map,
moving into the other projects as it works there. Its Changes has a switch
for each project, and each project's copy is reviewed, merged and cleaned
up on its own, like any task's workspace. Stop, Resume, Archive and Delete
act on the whole task. A copy is a separate folder: a relative path such as
`../backend` from the task's folder doesn't reach it.

Claude Code and Codex are given each copy as a working folder and told where
it is when they start; they hear about the other tasks in each of those
projects, and are told once if they edit a project's own folder instead of
their copy (when Noon sees the edit: their file tools, or a plain shell
command; some combined commands aren't seen there). Gemini CLI, OpenCode and custom commands get the copies too but
aren't told: name them in your instructions (the `ATLAS_TASK_COPIES`
environment variable lists them). When one project's change depends on the
other's, merge that one first: the API before the app that calls it.

## Notifications

**How hard Noon's own window calls for you:** Noon → Settings… → Notifications →
**Agent attention**:

- **Subtle** (the default): a working agent's token glows on the map and its
  row's bar breathes; a task with news gets an amber dot.
- **Bold:** working agents' glows are wider, and a task whose agent finished,
  waits for an answer or an approval, or failed stays lit in its agent's colour
  in the Agents list until you open it.
- **Loud:** a working agent's token is drawn huge on the map, and the row of a
  task whose agent finished, waits for you or failed flashes in its agent's
  colour until you open it (steady with Reduce Motion).

Noon sends macOS notifications when an agent finishes a response, needs input or
approval, or reports an error. A successful process exit also counts as finished;
a failed exit or interruption is an error. Stopping a task yourself is silent.
Click a notification to open that task's terminal. An alert is short:
what happened ("Agent needs approval"), then the task's name, cut to about 60
characters, and its project ("Fix the login redirect — noon-website"). With
**Show task names** off it names only the project. No other
part of your instructions and no terminal output is shown.

macOS asks permission before the first notification. You can also use **Noon →
Settings… → Notifications → Allow…**. That tab turns notifications, each kind
and sounds on or off. If permission is denied, its **Open System Settings…**
button lets you allow Noon. macOS Focus and notification settings govern banners
and sounds. Noon must stay running; closing its window is fine. Old task states
are not replayed when Noon opens or notifications are turned back on. Agents
without hooks can report process exits, but not response completion or input.

## Browsing files

- **Files open in tabs in the middle of the window,** beside the map: View
  File in Changes, a file name in an agent's hover card on the map, and Open
  File under a system's sources each open the file in a tab and show it
  (Map is always the first tab). A tab updates by itself while an agent
  edits its file. ⌘W closes the tab (on the map it closes the window);
  ⇧⌘] and ⇧⌘[ (or ⌃Tab and ⌃⇧Tab) move between tabs, and a middle click
  closes one. Drag a tab along the bar to put it in another place (Map stays
  first); the order is kept. Files with the same name show the folder that tells them
  apart; point at a tab for its full path and task or project. Open tabs
  come back when you open Noon again.
- **Split editor:** ⌘\ (View → Split Editor, or a tab's menu) shows the tab a
  second time beside itself, so you can see two places of one file, two files,
  or the map beside a file. Up to three editors fit, each with its own tabs;
  the map stays in one of them. ⌥⌘0 puts them one above another, or side by
  side again; drag the line between two to resize them, double-click it to
  make them even. The bright line over a tab marks the editor in use: what you
  open opens there (or beside it, while it shows the map), and shortcuts act
  there. ⌘K ⌘← and ⌘K ⌘→ go to the editor beside it, ⌃⌘← and ⌃⌘→ take the
  tab along, ⌘K ⇧⌘← and ⌘K ⇧⌘→ move the tab among its neighbours, ⌘K ← and
  ⌘K → move the whole editor. Closing an editor's last tab closes the editor.
  One file in two editors is one text: what you type in one shows in the other,
  and closing one of its tabs loses nothing.
- **The Explorer** (the sidebar's third tab, beside Projects and Agents)
  shows files without starting a task: your project's own folder (with All
  projects, one section per project), then the workspace of each running
  task and of the selected task, named after its agent in its color. Click
  a section's name to open or close it; Noon shows up to six open sections
  at once. Click a folder to open it, a file to open it in a tab, with ⌘F to
  find; you can edit it there (see Editing files). Pictures show as pictures. Files
  an agent changed carry their `git status` letters, and the lists update
  by themselves while agents work. The filter at the top finds loaded files
  by name; each section's ⋯ menu has Show Ignored Files, Refresh and
  Collapse All. The arrow keys move through the list; Return opens the
  file. While the Explorer shows, it follows the file you are looking at: its
  folders open, its row is highlighted, and the list scrolls to it when it is out
  of sight. Folders you open come back when you open Noon again.
- **Reveal in Explorer** shows a file in the Explorer, its folders opened:
  right-click a changed file in Changes or a tab, use the ⋯ menu at the
  end of a file's path, click a folder in that path, the icon beside a file in an agent's hover
  card, or Reveal beside a map system's source. ⌘3 shows the selected
  task's workspace.
- **From the map to a file:** select a system on the map (or in the
  navigator) and its details list **Files (N)** under What it is: the files
  it stands for, 200 at a time (Load More shows the next 200). Click one to
  open it in a tab; right-click for Open, Reveal in Explorer and Copy
  Path. A folder's list includes files that a system inside
  it (a Worker, an app) owns on the map. The list is read when you select
  the system and isn't refreshed by itself: select it again for a fresh one.
- **File cards:** a folder with no systems inside it opens like any system
  (double-click, its chevron, Return), and shows its files as small cards
  in name order, up to 120 (in a big folder, the first by name among the
  first 200 listed), then "and N more" (click it for the full list). Click a file
  card for its details; double-click or Return opens it in a tab. An
  agent's token stands on the card of the file it last read or edited.
  Back (⌘[) returns to the folder's card.
- **Go to File (⌘P, File → Go to File…)** finds a file by name: type part
  of its name or path (letters in order, like `uapp` for `ui/app.tsx`). It
  searches the selected task's workspace, or else the project you're
  focused on (or your only project); the menu at the top switches to another
  project or a running task's workspace. ↑ and ↓ move, Return opens the file
  in a tab, ⌘Return (or ⌥Return) shows it in the Explorer, Esc closes.
  Files you opened recently come first, and with nothing typed Go to File
  lists them. Pressing Return while it is still searching opens the first
  match once it's found. Ignored files aren't searched.
- **Find in Files (⇧⌘F, Edit → Find in Files…)** searches the text of every
  file: the sidebar's Search tab (the magnifying glass). Type, and results
  appear by file as you pause; **Aa** matches case, **ab** whole words, and
  **.\*** takes a regular expression (as ripgrep's). The filter button shows
  **Files to include** and **Files to exclude**: comma-separated patterns
  such as `*.ts`, `src` (a folder anywhere) or `./docs` (only at the top).
  The line under the field says where it searches: your project's folder or
  a task's workspace, as Go to File does; click it to choose another. Click a
  line to open its file with the match selected; right-click a file for
  Reveal in Explorer and Copy Path. Ignored files, binary files and files
  over 8 MB aren't searched. A search shows at most 2,000 lines and stops
  after 15 seconds; when it stops early it says so (narrow it with Files to
  include). Results don't follow later edits: press the arrow to search
  again. Searching never slows Changes or the map, and over SSH the search
  runs on the host.
- **Reveal in Finder** and **Copy Path** are above an open file.
- **In Changes**, switch a file's preview from **Diff** to **File** to see
  the whole file with its added lines in green and changed lines in amber.
  Right-click a changed file to view it, reveal it or copy its path.
- **A project's files and Git:** the Explorer lists the project's folder;
  its **Repository** (branch, upstream, Fetch, Pull, Push, history) shows in
  the details pane when you click the project's name, and also with nothing
  selected (for the project you're focused on, or your only project). Hide
  Details (⇧⌘W) hides it.
- Noon shows text files up to 2 MiB (the first 2 MiB of a larger one), and
  Markdown, SVG, PDFs and pictures as they look (see Previews). Other files on
  this Mac (videos, fonts) are previewed in their tab by macOS's Quick Look, as
  in Finder; on an SSH host Noon says what the file is.

## Previews

- **Markdown and SVG files** open beside their preview. The switch above the
  file picks **Source**, **Side by Side** or **Preview**, and Noon remembers it;
  a narrow tab has room for Source or Preview only. Drag the line between the
  two to resize them; double-click it for halves. ⇧⌘V goes between the source and
  the preview, and ⌘K V shows them side by side (the preview alone in a narrow tab).
- **The two sides scroll together,** and the page follows what you type before
  you save it. When an agent rewrites the file, you stay where you were. A search
  result, or a line named in a terminal, always shows in the source. With the file
  open in two editors, each preview follows the source beside it.
- **Links in the page:** a file opens in a tab, a heading scrolls to it, and a web
  or mail address opens in your browser or mail app when you click it. Noon opens
  no other kind of link, and says so.
- **Pictures in the page** come from the same project or task. Pictures on the web
  aren't loaded, so that opening a file contacts no server: their names show as links.
- **PDFs** show their pages, on an SSH host too: scroll, zoom, **Fit Width**, select
  text, and find with ⌘F while the PDF has the keyboard. When an agent writes the PDF
  again, you stay on your page.
- **Pictures** fit the tab. Pinch or double-click to zoom, or use the buttons under
  the picture; its size is beside them. GIFs play.
- **Limits:** PDFs and pictures up to 64 MiB, Markdown and SVG up to 512 KiB (longer
  ones show as source). Diagrams written as code (Mermaid) and formulas show as their
  code. If a host's helper is too old to send a PDF, Noon says so; it updates when the
  host has no running tasks.

## Editing files

- **Type in a file's tab** to edit it: undo and redo (⌘Z, ⇧⌘Z), find and
  replace (⌘F, ⌥⌘F), Tab types a tab, and there are no smart quotes or spelling
  corrections. A dot on the tab (and in the window's close button) means
  unsaved changes. **⌘S** (File → Save, or Save above the file) saves the
  file; **⌥⌘S** (Save All) saves every file with unsaved changes. Noon never
  saves by itself.
- **Around the text:** over it, the file's path (click a folder to see it in
  the Explorer) and its actions, with **⋯** for Copy Path, Copy Relative
  Path, Reveal in Finder and Wrap Long Lines. The line you are on is marked,
  indent guides show the blocks, and the bracket at the caret is boxed with
  its partner. The status bar at the window's foot has the line and column,
  what is selected, the indentation, encoding, line endings and language.
- **File icons** are coloured by language in the Explorer, the tabs, the path,
  Go to File and Search. On the map they stay plain: colour there means an
  agent.
- **The minimap** at the right shows the whole file in small, with the part
  on screen marked: click a place to go there, or drag the marked part. The
  editor hides it when it is narrow. **Sticky scroll** keeps the lines you
  are inside (a class, a function, a loop) at the top while you scroll;
  click one to go to it. Both are in the ⋯ menu and in Settings →
  Appearance → Files and changes.
- **What saving does:** Noon writes exactly your text as UTF-8 and replaces
  the file in one step, so it is never half written. A byte order mark the
  file had is kept, and so are its line endings (a file with Windows CRLF
  line endings stays CRLF, and Return types CRLF in it). The file keeps its
  permissions. Not kept: extended attributes, ACLs, file flags, the creation
  date and Finder information. Noon doesn't save over a link, a locked or
  read-only file, a file with other hard links, or a file over 2 MiB, and
  never creates folders.
- **Saving into a task's workspace** is refused while its agent is working
  ("The agent is working; wait until it stops, or stop the task."), and
  while a merge or a workspace operation runs; a project's own folder
  refuses while a pull or branch switch updates it. Your text stays in the
  tab, unsaved; save again when it finishes. Your save shows in the task's
  Changes like any change, but the map never counts it as the agent's edit.
- **Changed on disk:** Noon reads the open file every few seconds. A file
  without unsaved changes simply follows what is on disk. If another program
  (an agent, another editor) changes the file while you have unsaved changes,
  Noon keeps your text and says **Changed on disk** with **Reload** (shows
  the file as it is now; asks first, and your changes and their undo are
  lost) or **Keep Mine**. Saving over a changed file is refused with the
  same choice and **Overwrite**, which replaces the file with your text.
  Noon never overwrites a change it hasn't shown you.
- **If a save's answer is lost** (the task service is busy or restarted),
  Noon reads the file back: if it holds your text, it is saved; otherwise
  Noon says so, keeps your text unsaved, and offers Check Again.
- **Shortcuts** are VS Code's. While you type in a file they act on the file;
  anywhere else the same keys keep the meaning the menus show (⌘F finds in the
  file, or in the workspace). **⌘B** (or ⌘0) shows and hides the sidebar.
  - **Lines:** ⌥↑ ⌥↓ move them, ⌥⇧↑ ⌥⇧↓ copy them, ⇧⌘K deletes them, ⌘Return
    and ⇧⌘Return add one below or above, ⌘] and ⌘[ (or Tab and ⇧Tab with
    several lines selected) indent and outdent, ⌘L selects. With nothing
    selected, ⌘X and ⌘C take the whole line, and ⌘V puts it back above the
    line you are on.
  - **Comments:** ⌘/ switches the lines' comments, ⌘K ⌘C adds and ⌘K ⌘U
    removes them, ⌥⇧A makes a block comment.
  - **Moving and selecting:** Home and End go to the line's ends, ⇧⌘\ to the
    matching bracket; ⌃⇧⌘→ and ⌃⇧⌘← grow and shrink the selection (word,
    brackets, lines); ⌃PageUp ⌃PageDown and ⌘PageUp ⌘PageDown scroll without
    moving the cursor.
  - **Several cursors:** ⌥-click adds a cursor (or takes away one that is
    there), ⌥⌘↑ and ⌥⌘↓ add one above or below. ⌘D selects the word at the
    cursor, then the next place it stands, once more each time; ⌘K ⌘D leaves the
    last one out and goes on; ⇧⌘L (or ⌘F2) selects them all. ⌥⇧I puts a cursor
    at the end of each line selected. For a box, drag with ⌥⇧, or press
    ⌥⇧⌘ with the arrows or PageUp and PageDown. Typing, deleting, moving, the
    line shortcuts, copying and pasting then happen at every cursor: as many
    lines as there are cursors are pasted one to each. ⌘U takes the last cursor
    move back, Esc leaves the first cursor only. While you type in a file ⌥⌘↑
    and ⌥⌘↓ add cursors; anywhere else they go to the next or previous task.
  - **Folding:** ⌥⌘[ hides the lines indented under the cursor's line, or those
    around it, and ⌥⌘] shows them again; so does a click on the arrow beside a
    line's number (they show while the pointer is over the numbers) or on the
    "⋯" after a folded line. ⌘K ⌘L does either, ⌘K ⌘[ and ⌘K ⌘] also fold and
    unfold everything inside, ⌘K ⌘0 folds the whole file, ⌘K ⌘J unfolds it, and
    ⌘K ⌘1 to ⌘K ⌘7 fold what is that deep (1 is the outermost), except where
    the cursor is. Lines
    between `#region` and `#endregion` fold too. The arrow keys step over what
    is folded; a search result or definition in it opens it. Copying or
    deleting a selection across folded lines takes them too. Folds stay
    while the file is open, not after you quit.
  - **Finding:** ⌘F opens the find bar with the word at the cursor or the
    selected text. Return and ⇧Return (or ⌘G and ⇧⌘G, also with the bar
    closed) go to the next and previous match, ⌥Return selects them all, Esc
    closes the bar. ⌥⌘C, ⌥⌘W and ⌥⌘R switch Match Case, Match Whole Word and
    Use Regular Expression, in the sidebar's Search tab too, where ⇧⌘J shows
    the files to include and exclude. ⌘E looks for the selection.
  - **Replacing:** ⌥⌘F shows the second row. Return or ⇧⌘1 replaces the
    selected match and goes on, ⌘Return replaces them all; one ⌘Z undoes
    either. With a regular expression, `$1` is what its first brackets
    matched, `$&` the whole match, `\n` a new line and `\t` a tab. The bar
    marks at most 20,000 matches; Replace All replaces every one.
  - **Also:** ⌘K ⌘X trims spaces at the lines' ends, ⌥Z wraps long lines, and
    ⌃⇧M makes Tab go to the next control instead of typing a tab. Where your
    keyboard types a letter with ⌥ (ż on a Polish one), it types the letter.
  - **⌘K shortcuts** are two keys: press ⌘K, let go, then the second. The
    status bar shows that Noon waits for it; Esc cancels.
- **Every shortcut and command:** Help → Keyboard Shortcuts (⌘K ⌘S) lists VS
  Code's shortcuts for the Mac and what each does in Noon, and why some do
  nothing, then Noon's own; search it by name or keys. The **command palette**
  (⇧⌘P or F1) finds a command by its name and runs it: type part of it, or its
  words' first letters. The ones you used last come first.
- **Getting around:** ⌃G goes to a line (`12`, or `12:5` for a column). ⌃- goes
  back to where you were, in this file or another, and ⌃⇧- forward again.
  ⇧⌘T reopens the tab you closed last, ⌘K ⌘W closes every tab without unsaved
  changes. ⇧⌘E shows the file in the Explorer, ⌃⇧G the selected task's Changes
  (or the project's Repository), ⌘K P copies the file's path and ⌘K R shows it
  in Finder.
- **Definitions:** F12 goes to where the name at the cursor is defined, ⌥F12
  shows that place over the text (Return opens it, ← and → go through several,
  Esc closes it), ⌘K F12 opens it in the editor beside this one, and ⇧F12 lists every place the word stands in the Search tab.
  If several definitions fit, a list asks which. Noon goes by names and doesn't
  run your language's compiler: it looks among the function's own variables and
  parameters, then in the file, unsaved text included, then in the project or
  the task's workspace, the nearest files first. So it can offer another type's
  method of the same name.
- **Symbols:** ⇧⌘O lists what the file defines, starting where your cursor is,
  and ⌘T finds a definition in the whole project by part of its name. Both know
  Swift, TypeScript, JavaScript, Python, Go, Rust, Java and Kotlin; F12 also
  finds most definitions in C, C++, C#, Ruby, PHP, Dart, Lua and shell files.
  ⌘T knows the project's folder as last committed and a task's workspace as it
  is.
- **Zen Mode (⌘K Z)** puts away the sidebar, the details, the terminal panel and
  the status bar, so only your tabs show. ⌘K Z again, or Esc twice, brings
  them back. Agents go on working.
- **New files:** File → New File… makes an empty file in a project or a running
  task's workspace; type its path. File → Save As… (⇧⌘S) writes the open
  file's text, unsaved changes included, to another name and shows that one in
  the tab; the file you had open stays as it was last saved. Both need a folder
  that exists, and neither replaces a file that is already there.
- **Another language:** ⌘K M chooses how the open file is coloured and
  commented, until its tab closes.
- **Read-only files:** a file over 2 MiB, or with bytes that aren't valid
  UTF-8, opens read-only with a note; pictures and
  other files can't be edited in Noon. Changes' File preview is read-only.
- **Closing and quitting:** closing a tab with unsaved changes (its ×, ⌘W)
  asks Save, Don't Save or Cancel; Close Other Tabs leaves such tabs open.
  Quitting Noon (or installing an update) asks first: Save All saves every
  file and quits once all are saved (if one can't be saved, Noon stays open
  and shows why), Discard Changes quits without saving, Cancel keeps Noon
  open. If a task or project is removed while one of its files has unsaved
  changes, the tab stays, marked (deleted) and read-only, so you can copy
  your text before closing it. Workspace Cleanup keeps a task's workspace
  while Noon has unsaved changes to its files, and Remove All Noon Data
  waits until you save or discard them. If another program replaced the
  file at the very moment you saved, your text keeps the file's name and
  Noon tells you where the other version was kept beside it.
- **Syntax colours:** Swift, JavaScript (with JSX), TypeScript, TSX, HTML,
  CSS, Python, Go, Rust, JSON, Markdown, YAML and shell files are coloured by
  their file name's
  extension: keywords red, strings green, comments grey, numbers and
  constants pink, functions yellow-green, types amber. Colours follow your typing:
  text you just changed shows plain for a moment, and the file is coloured
  again about half a second after you stop typing. Files over 512 KiB (and
  read-only files cut short or with invalid UTF-8) show without colours, as
  does text past the first 100,000 coloured pieces or a parse that takes over
  2 seconds; other languages and Changes' File preview stay plain. A line
  longer than 10,000 characters (a minified file's) stays plain, and so
  does a line with very many coloured pieces (more than 120, or 40 with Wrap
  off, as in minified code), so typing and scrolling stay smooth. Colouring
  never delays Changes or other reads: it waits for them.

## Terminals

- **Load 47 on 18 cores** at the right end of the status bar: this Mac (or the named
  host) has had a load of more than twice its cores for a minute, so builds take
  longer and tests with time limits may fail. Noon only says so, to you and to agents
  that ask `noon_status`; it pauses nothing.
- **View → Terminal (⌃`)**, or **Terminal** in the status bar at the window's
  bottom, shows the terminal panel under the map and your files, as VS
  Code's. **View → New Terminal (⌃⇧`)**, or the panel's **+**, opens your
  login shell in the project's own folder: the selected task's project, else
  the project you're focused on; the arrow beside **+** chooses another project
  or a running task's workspace. Over SSH the shell runs on that computer.
- Each terminal has a tab; **×** closes it, which ends the shell and what
  runs in it (as closing a Terminal window does: programs you started in
  the background with `nohup … &` keep running). Typing `exit` closes the tab; a shell that fails
  keeps its tab and says how it ended. Drag the line above the panel to
  resize it (double-click for the default); the chevron hides it. The
  status bar counts the terminals running.
- **Open a file an agent names:** hold ⌘ over a path in a task's terminal or your
  own (`src/app.ts:42`, `~/notes/plan.md`, a full path) and click it. It opens in a
  tab in Noon, at the line if one is given; a folder shows in the Explorer. A file
  outside your projects opens read-only, and its tab isn't reopened after you quit.
  If nothing has that name, a note at the terminal's foot says so. A name with no
  folder (`app.ts`) isn't a link; find it with Go to File (⌘P). Web addresses open
  in your browser, as before. On an SSH host the file is the host's.
- **Your terminals aren't tasks.** No agent runs in them, Noon doesn't watch
  them for the map, and they aren't merged or cleaned up. While a terminal
  open in a task's workspace runs, that workspace isn't freed (Free says to
  close the terminal first). Terminals on this Mac end when you quit Noon; on an SSH host they keep
  running while Noon is away and come back when it reconnects, until the
  host's helper stops (15 minutes after Noon left, with no task running).
  At most 16 run at once.

- **Keys in a terminal:** ⌘↑ and ⌘↓ scroll a line, ⌘Home and ⌘End to the
  start and the end. In a terminal of your own, ⌘K clears everything above the
  line you are on; nothing is sent to the shell, and what was cleared can come
  back when Noon opens again. An agent's terminal is never cleared. Every
  other key, with ⌃, ⌥ or F1 to F12, goes to the program in the terminal.

## Noon for iPhone

Noon for iPhone shows the tasks Noon has open. Open one to watch its terminal
live and type to its agent, from any network. Nothing else needs installing
or turning on, on either device.

- **Pair:** choose Noon → Settings → iPhone → **Pair iPhone…** and scan the
  code with the iPhone's camera, or in Noon for iPhone. The code works once,
  for 10 minutes, and carries no key: your iPhone makes its own. Until it's
  used, anyone who sees it can pair, so don't share it. If your phone is
  already paired, a pairing link asks before it replaces that pairing.
- **How it connects:** both the Mac (while a phone is paired and Noon is
  open) and the phone (while the app is open, connected or trying to) stay
  connected to a relay, which is how they find each other (the Mac to two, so that one
  may fail). The traffic then goes directly
  when the phone can reach the Mac (the same Wi-Fi, for example), otherwise
  through the relay, which passes encrypted traffic it can't read.
  Settings → iPhone → Reaching this Mac shows the relays and whether your
  iPhone can reach this Mac from anywhere, or only on this Mac's network
  because no relay can be reached.
  **Change…** takes your own relay (`deploy/relay/` in Noon's source
  has what you need to run one; add `?token=…` to its address if it asks
  for a token), and a spare if you have one, or goes back to Noon's default.
  Each phone follows the next time it connects, once your Mac has reached the new
  relay; keep the old one running until they all have. Until then your Mac stays
  connected to it too.
- **Keeping the Mac reachable:** a sleeping Mac can't answer. **Keep this
  Mac awake while it's plugged in** (on unless you turn it off, in Reaching
  this Mac) stops a Mac on power from sleeping when left alone while an
  iPhone is paired. The display still sleeps, and closing the lid or
  choosing Sleep still sleeps the Mac. On battery it sleeps as usual.
- **To report a connection problem:** in Noon for iPhone, open the task list's
  menu and choose **Copy Connection Details** (it's on the pairing screen too),
  then paste it into your report. It lists the last connection events with
  their times, and nothing from your terminals, no names and no addresses.
- **When the phone can't connect, it says why:** the iPhone has no
  internet; the Mac went to sleep, or Noon was closed there, and when (the
  Mac says so before it goes); the relay can't be reached; or the Mac isn't
  answering (asleep or offline without saying so, or Noon closed). It keeps
  trying, and connects by itself once the Mac is back.
- **What a paired phone can do:** see your tasks, read their terminals and
  type to their agents, as you can at the Mac. Settings → iPhone →
  **Remove** disconnects it, and it can't connect again unless it pairs
  again.
- **A phone paired over SSH by an earlier Noon** is forgotten, and the line
  that Noon added for it to `~/.ssh/authorized_keys` is removed when Noon
  starts (nothing else in the file changes). Pair it again.
- **Notifications:** in Noon for iPhone, press **Turn On** above the tasks, or
  use its … menu → **Notifications**. **Alerts** tell you when an agent
  finishes, needs you or hits an error, while the app is closed; while you're
  using Noon on the Mac they wait, and one you've seen there isn't sent. The
  **Live card** shows what your agents are doing on the Lock Screen and in the
  Dynamic Island while they work. Tap either to open the task. Noon must be
  open on the Mac and the Mac awake; a card that says "Not updated lately"
  hasn't heard from it for 20 minutes. "Show task titles in notifications"
  (Settings → Notifications on the Mac) decides whether they name the task.
- **Size:** with a task open on both, its terminal has the size of the
  device you used last, and the other one shows that screen whole, scaled to
  fit. Type on either one, or press **Use This Mac's Size** or **Use iPhone
  Size**, to give the terminal that device's size.
- Noon must be open on the Mac and the Mac awake. The phone says when it
  can't reach Noon, and connects again on its own.

## Reviewing and merging

1. Open the task's **Changes** tab. It reads like `git status` for the
   task's branch against your project's current branch: "Your branch is
   ahead of 'main' by 2 commits.", then the files under git's headings.
   Work already in that branch isn't listed. It updates by itself.
2. While the branch is ahead, Noon checks the merge by itself, without
   changing anything: "Merges cleanly into 'main'." or the conflicting files.
3. **Only commits merge.** Files under "Changes to be committed", "Changes
   not staged for commit" or "Untracked files" aren't included. Ask the
   agent in its terminal to commit them, or commit them yourself in
   Changes (below).
4. Click **Merge…** (in Changes, or on the task's row when you point at
   it: offered whenever the agent isn't working, uncommitted files or not).
   The **Commit and Merge** sheet lists each step with a tick: commit the
   uncommitted files (named; the message is the task's title, editable),
   merge into your branch (with the check's answer; its hooks run unless you
   tick to skip them), then stop the agent and free the workspace or keep it
   (a workspace holding files Git ignores, such as `.env`, is kept then and the
   files named; it goes later, as Settings → Workspaces says), and push
   your branch (off unless you tick it; only the merge and what was already
   waiting for the upstream, never to a new remote branch). One button runs them in order; each shows as it runs, and one that
   fails stops the rest and says what was and wasn't done. If Noon stops in
   the middle, Changes says so when it opens again. Noon creates a merge
   commit on your project's branch. Merge never pushes: push from the project's
   Repository tab when you're ready (after a merge, Changes offers **Push
   …** when your branch has an upstream). If the task's commits add a
   file that your project folder already has but Git doesn't track (an
   ignored file such as `.env`), Noon won't merge, because Git would
   replace your copy: move it aside, then check again.

**Merging in a terminal:** a task's branch merged into your project's branch
any other way (`git merge` in your project's folder, a pull that brings a
merged pull request) is seen within a few seconds: the task reads
**Merged into 'main'**, its running neighbours are told what it changed, as
after Merge…, and a task waiting for it starts. Noon looks at the branch
your project's folder has checked out, and counts a task as merged when its
own commits arrive there. A squash or a rebase done outside Noon makes new
commits, so it isn't recognised; neither is a task that only took your
branch's commits. Your own commits there, or ones you pull, are told to running
tasks too, once: how many, and which of their files changed.

**Behind or in conflict with your branch:** when your branch has commits the
task's doesn't, Changes offers **Update from 'main'**: Noon merges your branch
into the task's in its workspace, but only when that merge is clean, the
agent isn't working and nothing is uncommitted (it makes one merge commit as
you, without hooks). Noon then tells the agent, at its next step, which files
arrived and to read them again before relying on them. Update suits a task
that is waiting or has just started; for one deep in its work, finishing and
merging it, or a new task on the updated branch, loses less: an agent whose
files change under it mid-task does much worse than one that starts on them.
When the merge would conflict, **Ask Agent to
Resolve…** shows a message naming the branch and the files, for you to edit;
Noon opens the task's terminal (resuming an ended agent first) and pastes it
into the agent's input. Read it there and press Return: Noon never sends it
for you. It's off while the agent waits for an approval or is working.

**Starting a task after another is merged:** in New Task, Start: "After …
is merged" keeps the new task waiting (Tasks, under Waiting) until the task
it names is merged; then it starts by itself on the branch as it is, with
that task's work in it. Two tasks that touch the same code do much better
one after the other than side by side. A waiting task never starts by
surprise: if the task it waits for ends without being merged, it says so
and keeps waiting; **Start Now** and **Cancel** are always there.

**Pushing a task's branch for a pull request:** **Push Branch…** (in Changes or
the task's menu) shows the exact command, the commit and the name the branch
gets on the remote, `noon/<the task's title>-<four characters>` (editable), and
says it's never forced and pushes no tags. Your branch's own name stays
`atlas/…`. After the push, **Open Pull Request** opens your host's page for it
in the browser (GitHub, GitLab and Bitbucket, Enterprise and forks included;
no sign-in in Noon); for another host, **Copy Branch Name**. New commits later:
**Push 2 New Commits**. A remote branch with someone else's commits refuses the
push; Noon never forces it. Once a fetch shows the task's work in your remote's
branch (merged, squashed or rebased), its row says "Its changes are in
origin/main". Noon makes that fetch itself, so a pull request merged on GitHub,
by you or by the agent, shows within a few minutes; **Pull** then brings it into
your own branch.

**Reading the change:** Changes lists the changed files; a click marks one.
**Double-click** a file (or right-click it, **Open Diff**) to open its diff as
a tab in the center, beside the map and your open files, as an editor opens a
diff: one tab per file, closed with its × or ⌘W. Lines carry their old and
new numbers and their code colours over the green and red (for JavaScript,
TypeScript, HTML, CSS, Swift, Python, Go and Rust), and the words that
changed inside a changed line are marked. Unchanged stretches Git leaves out
show as "42 unchanged lines": click to open them. The tab follows the agent's
edits as they happen. **Unified** or **Split** (when the tab is wide enough)
puts the old lines on the left and the new on the right; Noon remembers the
choice. **⌥↓** and **⌥↑** go to the next and previous change, **⌥⇧↓** and
**⌥⇧↑** open the next and previous changed file in the same tab (also in the
Navigate menu). The tab's bar opens the whole file (**Open File**, a document
tab).

**Committing in Changes:** when the agent isn't working (it has stopped, or
it's waiting for you), Changes shows a message field with **Stage All**,
**Skip hooks** and **Commit** (⌘↩ in the field). Each file has **Stage** or
**Unstage**, and its right-click menu has **Discard…**. Noon runs Git as you
would in Terminal: your name and email, your commit hooks and signing.
- **Discard** returns a tracked file to the task's last commit (its staged
  and unstaged changes are lost) and deletes an untracked file permanently;
  Noon asks first and names the files. It never deletes a folder or follows a
  link out of the workspace, and it leaves alone a file whose name on disk
  differs only in capital letters from the one listed, saying so.
- While the agent is working, these controls are hidden: ask the agent to
  commit, or wait. Noon also refuses while a merge or Workspace Cleanup runs,
  or while Git's `index.lock` file exists (another Git command is running).
- A commit's hooks may run for up to 5 minutes; if they take longer, Noon
  interrupts them as Ctrl-C would. Tools such as pre-commit and lint-staged
  set your unstaged changes aside while they run and put them back when
  interrupted this way; if a change seems missing after that, look in
  `git stash list` and `~/.cache/pre-commit`.
- Quitting while a commit runs asks first.

**Git LFS and other Git filters:** when your repository's tracked files use a
Git filter (Git LFS sets one up), Noon reads them without running it.
Changes checks a Git LFS file itself: it compares the file with the size and
fingerprint Git LFS stored for it, so an unchanged file isn't listed. A file
under another filter, or one Noon can't check, can show as changed when it
isn't (Changes says so when one is listed), and Noon can't count
uncommitted files. When files changed on either branch since the task
started use the filter, Noon can't check or make the merge:
merge that work with your own Git tools, from the task's workspace (task
actions → Open Workspace in Finder). Workspace Cleanup checks Git LFS
files the same way: a workspace whose LFS files hold exactly their stored
content can be freed when that content is also in your repository's own Git
LFS storage (where `git lfs pull` puts it), so nothing is lost. A workspace
with files under another filter is kept.

## Your repository: fetch, pull, push

Click a project's name in the sidebar (or View → Project Repository, ⇧⌘R) to
see its **Repository** tab, the project's overview: a card with the branch
your project folder is on, how many commits it is ahead of (⇡) and behind (⇣)
its upstream, when it last fetched and its uncommitted changes, with Fetch,
Pull and Push; how many commits, branches, tasks and remotes it has; then
its branches, remotes and whole history. Branches are listed as yours, then
Tasks (each with its agent); branches left by tasks you removed stay in the
repository but aren't listed. Point at a branch, or right-click it, for
Switch… and Show Task. The sidebar shows ⇡ and ⇣ beside a project too.

**History:** every commit of the branch, newest first and grouped by day;
scroll to the end and older ones are read. Click a commit to open it as a
tab, as GitHub shows one: its message, author and time, its parents (each
opens the same way), "Showing N changed files with X additions and Y
deletions", and every file's diff (click a file's bar to fold it; Unified or
Split). A merge is shown against its first parent. Right-click a commit to
copy its ID or message.

- **Fetch** downloads from the upstream's remote (or `origin`) without
  changing your files.
- **By itself,** Noon fetches only your branch's upstream, and only while a task
  has pushed work that isn't merged there yet: after its agent's turn ends and
  every five minutes. Your branch and files don't change. To turn it off, run
  `git config --global noon.autoFetch false` (or without `--global`, for one
  repository), for example if your SSH key asks for approval at each use.
- **Pull** fetches, then moves your branch forward only when it can do so
  without merging (a fast-forward). It never merges, rebases, stashes or
  commits; if your branch and the remote have both moved on, it stops and
  changes nothing. Pull is refused while tracked files in your project folder
  have uncommitted changes: commit or stash them first.
- **Push** sends only the branch you're on, to its upstream (or to `origin`
  as a new branch). It never force-pushes and never sends tags. Noon shows
  the exact command and asks first, and pushes exactly the commit it showed:
  if the branch moved or you switched branches since, nothing is pushed.
  Pull is checked the same way. Your pre-push hooks run.
- **Switch…** moves your project folder to another existing branch. It's
  refused while tracked files have uncommitted changes, and for a branch a
  task's workspace is using; the branch's tooltip says why.
- **Your files are safe:** Pull and Switch never replace a file Git doesn't
  track, ignored ones such as `.env` included: Noon refuses and names the
  files. Once Pull or Switch starts changing files it can't be cancelled; if
  you quit then, Git finishes on its own and Noon reports the result when you
  open it again.
- **Sign-in:** Noon never shows a password prompt. Your Mac's saved Git
  logins (the keychain helper) and the SSH keys in your SSH agent work, as
  they do in Terminal; if a remote needs a password Noon doesn't have, the
  operation fails with a message. A Git credential tool that opens its own
  window (such as Git Credential Manager) can still do so. An SSH host Noon
  hasn't connected to before fails until you connect once in Terminal, unless
  you set your own `core.sshCommand`.
- One operation runs per project at a time, and Pull, Push and Switch aren't
  available while a merge into the project runs. Quitting while one runs
  asks first.

## Removing tasks and projects

- **Removing a task deletes it:** its workspace, its branch, its Git
  registration, its history in Noon and its agent's conversation (the Claude Code
  or Codex files for that workspace). If it holds work that is nowhere else,
  Noon first says how much ("3 commits and 2 uncommitted files") and asks; to
  keep that work, cancel, then merge or push it. Commits on another branch or
  pushed to a remote don't count as lost. There is no undo. A running task is
  stopped first. A program working in the workspace, or a worktree of another
  repository inside it, stops the removal and is named.
- **Removing a project** (once its tasks are inactive) doesn't change its
  source. Its finished tasks are deleted with their workspaces. If some hold work
  that isn't anywhere else, Noon says how much and asks whether to delete it or
  keep it; what you keep stays in Workspace Cleanup until you decide.
- On a computer whose Noon helper is from an older version, removing a task
  hides it, as before, until the helper updates.

## Cleaning up workspaces

**Freed by themselves:** as soon as a task's work is merged into your branch and
its agent has ended, Noon deletes its workspace and branch, with the files Git
ignores in it (build output, dependencies, logs). The task stays in the list with
its history; it can't be resumed. Settings → Workspaces → "Free merged workspaces"
can wait 1, 3 or 7 days instead, or never do it. Some things always keep a
workspace: uncommitted, untracked or unmerged work; a program working in it or
holding one of its files open; a file of it unsaved in Noon; and a task that made
no commits, which is yours to remove. When quitting Noon is what ended the agent,
the workspace waits a day, so you can resume the task. An editor outside Noon that
holds unsaved text without keeping the file open can't be seen: save in your
editor. Noon does this a few minutes after it opens at the latest, never while
anything starts, merges or cleans. If it is interrupted, Noon finishes it by itself. Work merged only on your remote (not yet in
your local branch) isn't freed until you pull.

**When Noon needs your decision,** the foot of the sidebar says so ("3 finished
tasks need your decision · 38 GB"). It opens File → Workspace Cleanup…, which lists
the finished tasks that are still on your computer, with what each holds and its
size. A removed task is asked about at once, one still in your list a day after it
ended. With nothing to decide, the foot isn't there.
- **Show** opens the task, to commit or merge its work. Once that is merged, the
  workspace goes by itself.
- **Keep** leaves it as it is. Noon asks again only once something in it changes.
- **Delete…** deletes the task: its workspace, **including files Git ignores**
  (build output, `node_modules`, settings like `.env.local`), its `atlas/…` branch
  and its history. Noon first says which commits and files aren't anywhere else.
  **There is no recovery copy.**
- **Delete All** does the same for every task under "Needs your decision", after
  one question that names them.
- **What Noon asks about:** uncommitted, staged or untracked (not ignored) files,
  unmerged commits, also in a worktree an agent made inside the workspace, a task that made no
  commits, a workspace you locked with `git worktree lock`, and anything Noon
  couldn't read. The row says which.
- **What it never touches:** running tasks, your project folders and their other
  branches.
- **If one can't be deleted,** for example because a program works in it or it
  changed after the question, it is kept and the window says why.
- **Freed automatically,** at the end of the list, names what went by itself in the
  last 30 days.
- **There is no limit on workspaces** beyond your free disk space; other Git
  worktrees of the project don't count against Noon's tasks.

## The systems map

The map shows each project's systems (its packages, services, apps and
routes) and how they connect. It updates by itself as files change.

**What the map shows.** The map shows the projects you choose, on this Mac
and on your other computers:
- the eye beside a project in the sidebar shows or hides it on the map
  (the last one shown stays);
- click a project's name to show just that one;
- when you work on another computer, click **This Mac** or the computer's
  name above its projects to show only that computer's projects, or choose
  **Add These Projects to the Map** from its … menu;
- the menu at the top of the window offers All Projects, All on This Mac,
  All on each computer, and a tick for every project;
- a project's **Show on Map** adds it to what the map shows; **Show Only
  This Project** shows it alone.

Noon remembers your choice when it reopens. A project on another computer
comes back on the map once that computer connects.

A project opens on its **whole map**: every system is a frame holding its
files as small tiles, and lines join the systems whose files import each
other.
- **Whole map and Structure:** the grid button beside the project's name
  switches to Structure, the systems as cards with what their manifests
  declare, and back. Noon remembers the choice for each project.
- **Connections:** bright lines are proven imports. Lighter ones are
  likely: Noon matched a name to the one place it is declared, without a
  compiler's proof. Lines join the boxes as they are drawn: systems far
  out, frames closer in. Rest on a file's tile (or select the file) to see
  its own lines: amber to what it imports, blue from what imports it.
- **Communities:** the palette button colours the systems whose files import
  each other more than the rest. A community shows where imports cluster;
  it isn't a team or a system.
- **Details:** select a system to see its connections with other systems.
  Click a tile to select its file: the files it imports and the files
  importing it, each one a click away. Double-click a tile to open the file.
- **An agent in another project:** when an agent reads or edits a file of
  another project you added to Noon, its token moves there (Noon adds that
  project to the map if it isn't shown). The task's row says where it is; in
  amber when it is in a project's own folder rather than a copy, since those
  changes aren't part of the task's review.
- **Agents:** each task's token stands on the tile of the file it last
  touched, glowing in the agent's colour while it works there; the files a
  task changed are lit in its colour (a deleted one dashed), a file two
  tasks changed has a dashed amber ring, and the selected file an amber
  outline. Rest on a tile to see who changed it; Map coverage (ⓘ) lists
  what each colour means. Only tasks listed in Tasks mark files: an
  archived task's changes aren't drawn.
- **While it loads:** Noon indexes a project's files after its map is made
  (for every project the first time a new version of Noon reads files
  differently). The header says what it is doing ("Indexing 12,400 of
  31,435 files…") until the tiles appear; a large project takes a few
  minutes. A project with no files to index says so and offers **Show
  Structure**.
- **Open a system:** double-click it (on the whole map, the camera moves
  onto its frame).
- **Go back:** ⌘[.
- **Move around:** drag to pan; + and − zoom; F fits. Zoom stops at half
  the fitted size and goes in until a file's tile is large.
- **At every zoom:** boxes, names, lines and agents are drawn as their size on
  screen allows: far out a system is a plain block and an agent a dot in its
  colour; closer in the frames, the tiles, the folders' and files' names
  appear. Names never cover each other; one that doesn't fit is cut or waits.
  The Map Guide's "What the map shows at each zoom" has the details.
- **Hover:** point at a system to light its connections; rest on a
  connection or an agent to see a card about it.
- **Choose a system** in the navigator to show it.

Help → What the Map Understands explains how to read the map, what it reads,
and what it says when a map is partial.

## If something goes wrong

- **"Noon isn't connected":** click **Reconnect**.
  Your tasks and files are kept.
- **Most error messages** have **Copy Details** for the technical
  information.
- **Closing the window** leaves Noon and its tasks running; click the Dock
  icon (or choose Window → Noon) to open it again. When you quit with tasks
  running, Noon asks whether to keep it running or stop them.

## Your data and privacy

- **Local data:** Noon keeps project and task records, drafts, terminal
  output and operation records in its local application data. Workspaces are
  local Git worktrees that share your repository's objects.
- **What removing and uninstalling keep:** removing a project, or
  deleting the app, doesn't erase those records, your repositories or kept
  workspaces. To remove everything Noon keeps, and the Claude Code and Codex
  conversations of its tasks, choose Noon → Remove All
  Noon Data… before deleting the app.
- **Time Machine** skips task workspaces and the map's caches, so backups
  don't copy your repository once per task. A workspace's commits live in
  your repository and are backed up with it; its uncommitted changes aren't,
  so commit or merge work you want in your backups.
- **What Noon reads from an agent:** its hook events (what it reads, edits,
  runs and asks), the output of its terminal, which Noon stores, and the
  title it gives its conversation, which it sets on Noon's terminal (as any
  terminal app shows on its tab) and Noon shows on the task's row. Nothing
  else of its prompts or conversation is read, but for whether a prompt is another
  Claude Code session's message, and which session sent it.
- **Noon for iPhone:** a paired phone reads your task list and the terminals
  you open on it, and types to their agents. The Mac (while a phone is
  paired and Noon is open) and the phone (while the app is open, connected
  or trying to) both stay connected to a relay, the Mac to a spare one too
  (Settings → iPhone shows which), even when their traffic goes directly. Noon's
  App Store launch uses two relays operated by Noon. Earlier Macs may use n0's
  public relays. Choosing the defaults contacts each candidate once to find those
  that answer fastest. The connection is encrypted end to
  end, so a relay passes traffic it can't read, but it sees both devices'
  IP addresses, their device keys (which stay the same, so it can tell
  later connections are theirs) and when they connect. While a phone is
  paired or being paired and Noon is open, Noon may also ask your router to
  open a port for it (UPnP, NAT-PMP or PCP), so the two connect directly more often;
  anything but your paired phone (or one pairing with your code) is
  refused there.
- **Notifications on your iPhone** (off until you turn them on there): Noon
  sends them to Noon's server at `relay.thenoonlight.com`, which hands them to
  Apple, since only the app's maker can. Your Mac encrypts the task's name and
  what happened with a key only your Mac and your iPhone have. The server sees
  your Mac's IP address, the iPhone's address at Apple, when, which kind it is
  (an agent finished, needs you, or hit an error; or a change of the live card)
  and which alerts are about the same task, not which task. It stores and logs
  none of that; to limit how much anyone sends, it holds the two addresses in
  memory for a few minutes.
- **What agents send:** Noon starts your installed agents with your
  instructions in the task's workspace. Those agents may send prompts, code
  and other information to their providers, under each provider's settings
  and policies. Review their approval requests before granting access.
- **What Noon tells your agents:** when several tasks work on one project,
  Noon tells each agent about the others, from what it observes: when the
  agent starts, which other tasks run (the name each goes by in Noon, the first line
  of what you asked it, its agent kind, where it changed files); at a prompt, what
  changed since; and when it reads or is about to edit a file another task
  changed, or runs a script that names one, a one-line note saying who and when, and whether a merge is
  predicted to conflict there. Each note shows in the task's activity.
  Noon doesn't carry messages between agents. When one Claude Code task messages
  another with Claude Code's own tool, both rows in the Agents list say so for ten
  minutes, and their tooltips after that; Noon records who, to whom and when, not the
  text (an agent's terminal may show it, and Noon keeps terminal output).
  Don't put a password or key on the first line of a task's instructions: up to 120
  characters of that line reach the project's other agents (those of its "Also works
  in" projects too), and their providers.
  Agents can also ask Noon (three read-only tools: who works where, one
  file's story and what others changed in it, where a name lives). To start tasks without those tools,
  turn off Noon → Settings… → General → "Let agents see other tasks"; the
  notes are given either way. What Noon told an agent, and what it asked,
  shows on its card on the map and in the task's Coordination popover
  ("Recently, Noon and the agent"); pointing at the task's row says how often
  ("Noon told this agent about other agents' work 3 times recently"). Both
  show what Noon still holds of the recent activity of all
  tasks, so an old note drops out on a busy project.
  A task that also works in other projects is told where each copy is and
  where its original is, hears about the other tasks in each of those
  projects when it reads or edits a file in its copy, and is told once
  (every ten minutes at most) when it edits a project's own folder instead
  of its copy, since such changes aren't reviewed or merged with the task.
- **Activity observation:** Claude Code's activity reaches Noon over a
  temporary local connection, without transcripts, prompt or tool contents,
  or credentials. Terminal output is kept separately and can contain
  sensitive information.
- **The map** reads your files locally and never runs your code.
- **Merging, committing, pulling, pushing and switching** run your
  repository's Git hooks, as your own Git would. Merge's Skip hooks skips only the pre-merge-commit and
  commit-msg hooks; Commit's skips the pre-commit and commit-msg hooks.
- **Fetch, Pull and Push,** and the fetch Noon makes by itself while a pushed
  task waits to be merged, use your Git sign-in (keychain, SSH agent) to talk
  to your remotes, as Terminal would; Noon never stores or reads passwords.
  Merge never pushes; only the Repository tab's Push does, when you confirm.
- **Agents share your repository's Git settings.** A task's workspace uses
  your repository's `.git` folder, so an agent can change its Git settings,
  and some settings make Git run a program (Git itself, or Noon when it
  makes a later task's workspace or fetches). Noon runs your repository's hooks only
  for Merge, Commit, Pull, Push and Switch (as your own Git would), never its
  fsmonitor, but review what agents run as you would any program you give
  access to your files.

## Upgrading

Noon checks for a new version once a day, and **Noon → Check for
Updates…** checks now. The check downloads a short list of releases from
GitHub (the address Noon's releases are published at); it sends nothing about
you or your projects beyond what any download sends. When there is a new
version, Noon shows its notes and asks before installing it. Settings →
General turns the daily check off; **Check Now** there checks at once. Every update is
signed, and Noon refuses one whose signature doesn't match.

Installing quits Noon and opens the new version. If tasks are running, Noon
first asks, as on any quit: **Keep Noon Running** leaves them running and
the update waits until Noon next quits (Check for Updates… offers to install
it now), and **Stop Tasks and Quit** stops them, keeping their workspaces, so
Resume continues each conversation in the new version. Your data and repositories stay where they are.

New versions are also posted at [thenoonlight.com](https://thenoonlight.com);
replacing the app by hand works too.

## Reporting a problem

The quickest way: **Help → Send Feedback…**. Say what happened, add your
email if you'd like a reply, and leave **Attach diagnostics** ticked (**Show
What's in It** saves the zip so you can look first). Nothing is sent until you
press Send, which writes an email to
[snehithn5@gmail.com](mailto:snehithn5@gmail.com) in your mail app with
the zip attached. If Noon or its background service quit unexpectedly, the next
time you open Noon it offers to send the crash report the same way (**Show
Report**, **Send…**, **Don't Send**), your home folder written `~`. **Help →
Report an Issue** opens the public issue tracker with your versions filled in.
Noon has no analytics, and sends nothing by itself except the notifications you
turned on in Noon for iPhone.

Or email [snehithn5@gmail.com](mailto:snehithn5@gmail.com) yourself. Include:
- your Noon, macOS and agent versions;
- what you did and what happened, ideally reproduced in a small throwaway
  project;
- the error's Copy Details;
- the easiest way to send the rest: **Help → Troubleshooting → Save Diagnostics…** saves one
  zip with Noon's versions, its log and any freeze samples (below), and
  each project's recent map runs and a summary of what its map covers
  (which analyzers ran, and the kinds of limit they reached). Error
  messages in the log and runs can name a file or folder involved. File
  contents, task instructions, terminal output and transcripts are never in
  it, and your home folder is written `~`. Tick "Include each project's map
  and full coverage" only if the problem is with a map: that adds every
  folder, file, package and service name the map holds, and names it read
  from files (image references, routes). The zip's `manifest.json` lists
  every file in it;
- or, by hand, Noon's log: Help → Troubleshooting → Reveal Logs shows `runtime.log` in Finder
  (`runtime.log.1` is the one before it). It records when tasks start, end
  and fail and what went wrong, but never your instructions or the
  terminals' output. If Noon's window stops responding for more than a
  quarter of a second, the log says for how long and what Noon was doing;
  a pause over 2 seconds may also leave a `stall-…txt` file beside it
  (at most three are kept), which helps find the cause;
- if Noon quit unexpectedly, its crash report: in Finder choose Go → Go to
  Folder, enter `~/Library/Logs/DiagnosticReports`, and attach the newest
  file whose name starts with `Noon` or `atlas-runtime`.

Check the log, crash reports and any terminal output for sensitive
information, such as file paths, before sharing them.

## Terms

Noon is free and open source under the Apache License 2.0. Copyright ©
2026 Snehith Nayak. Its source and license are at
[github.com/snehith01001110/noon](https://github.com/snehith01001110/noon).
You may use, change and share Noon under that license. It grants no right
to the Noon name or logo as trademarks, so a changed copy you share needs a
name and icon of its own. Third-party software in Noon keeps its own licenses
(`THIRD_PARTY_NOTICES.md` in the app's Resources).

Noon is provided "as is", without warranty of any kind, and its author isn't
liable for any damage or loss of data or code from using it. The agents you
run have their own terms; you're responsible for what you let them do and for
the changes you merge.
