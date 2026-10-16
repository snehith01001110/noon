# Atlas 0.1.0 — install, use and report problems

These instructions are prepared for the first public release. The current
candidate (RC1) is an ad-hoc-signed build. Its Developer ID signing,
notarization, release acceptance and publication are pending.
Use only the eventual accepted download, not a preliminary development ZIP.

## 0.1.0 release notes — draft for publication

The first release brings local project navigation, isolated coding-agent tasks,
interactive terminals, change review, explicit Git merges and a project map to
Apple Silicon Macs. Claude Code and Codex use your separately installed tools
and existing accounts; Atlas follows both through their hooks.

Tasks disappear when removed, and finished task history no longer prevents
project removal. The task composer, click targets and map panning have been
revised. The systems map replaced the old area map: Atlas lays systems out
automatically, refreshes the map as files change, and dragging pans the view.
The area editor and declared roles are gone; arrangements saved by older versions
stay on disk, unused. Manual usability acceptance is still pending.
File → Workspace Cleanup provides confirmed permanent removal of eligible
stopped, clean, merged workspace files while retaining source repositories,
branches and history. It explains each refusal with a next step.

**Starting and working:**
- A first-run welcome guides you through Git, an agent and a first project.
- One agent menu in the composer and New Task chooses Claude Code or Codex.
- Missing tools are named, with Install Command Line Tools and Rescan.
- Reconnect restores a lost connection to Atlas's task service without
  stopping running agents.
- View → Bigger Text and Smaller Text size the terminals and diffs.
- **Parallel agents:** each task is a numbered, colored agent ("Agent 1") you
  can rename. On the map its token moves to the system it's working in and
  names the file; the Agents list shows what each one is doing, and files two
  agents both changed are named before you merge.
- Help → Atlas Help is the in-app guide.

**The map:**
- **Opening:** a project with one system opens on its inside, and folders
  show how much code they hold.
- **Connections:** one connections view, with Interactions and Dependencies
  as filters with counts.
- **"Partial map":** it says what wasn't read and why. Vendored, minified and
  generated code never makes a map partial.
- **Newly mapped:**
  - imports between Python folders;
  - type references between the folders of a Swift app, and the outside
    Swift packages it uses;
  - lazy JavaScript imports, web pages and Cloudflare Workers;
  - a Dockerfile of its own as an image;
  - Supabase functions beside the Postgres database their migrations
    declare.
- **Larger repositories:** they map with up to 256 MiB of text. **Read
  everything**, in Map coverage (ⓘ), reads up to 512 MiB and 250,000 files
  for one project, and shows what each map took.
- **Keyboard and VoiceOver:** the outline, Find and inspector are built to be
  used with both. Hands-on acceptance is pending.

**At scale:** Atlas stays responsive with many projects, tasks and large
change sets. It pauses background reads while no window is open.

This version requires macOS 27.0 or later, with 27.0.1 as the tested host. Intel,
older macOS, automatic updates and automatic cleanup are deferred. Final download,
checksum and support contact must be added after notarization and acceptance;
these draft notes do not announce availability.

## Requirements and installation

An Apple Silicon Mac with macOS 27.0 or later is required. The tested host is
27.0.1; future macOS compatibility is maintained as versions become available.
Intel and older macOS versions are outside this release's support scope.

Download the published ZIP and compare its SHA256 with the published checksum.
Extract it, move Atlas.app to Applications, then open it normally. The accepted
download must be Developer ID signed, notarized and stapled; development copies
are not substitutes for this distribution check. Rust and the full Xcode IDE are not required
to run the downloaded app. A working Apple Git installation is required: Atlas
invokes `/usr/bin/git` for project inspection, review and merges. Workspace
setup uses the `git` found first on your `PATH`, which is the same Git when
Atlas is opened from the Finder. Xcode supplies these
tools on development Macs; otherwise install Apple's Command Line Tools.
Atlas checks for Git and for Claude Code and Codex when it starts. When
something is missing, the task composer and New Task say what to install:
- **Install Command Line Tools** opens Apple's installer;
- **Rescan** looks again after you install or update a tool, so you don't
  have to restart Atlas.

You can also run `xcode-select --install` yourself; see
[Apple's installation instructions](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools).
Atlas looks for agents in your PATH and in `~/.local/bin`, Homebrew, npm,
nvm, Volta and bun folders, including when it is opened from the Finder. The
release still needs a check on a clean Mac.

Install and authenticate Claude Code or Codex separately using the provider's
instructions. Atlas reuses the installed tools, account and permission settings;
it does not install tools or log in for you.

How Atlas works with each agent. This was checked against the installed
versions and with automated test fixtures; a full task with your own account
has not been run yet.
Atlas works with the latest Claude Code and Codex as you update them.
- **Claude Code** (checked with 2.1.296 and 2.1.299): Atlas sends your
  instructions and shows what the agent reads, edits and asks.
- **Codex 0.160.0 and later:** Atlas sends your instructions and shows the
  agent's tool use and when it needs you, through Codex hooks. The hooks were
  checked end to end with 0.162.1, with a stand-in model; earlier versions were
  checked for launch and hook loading. You trust Atlas's hooks once, when Codex
  says "Hooks need review"; later tasks don't ask again. You answer approvals
  in its terminal. If a Codex version's hooks aren't available, Atlas shows
  whether it is running; if a future Codex drops the options Atlas starts it
  with, Atlas says so and you can still run it as a plain terminal.
- **Older Codex versions, custom commands and other agents** run as a plain
  terminal, with your own instructions.

To start, add a Git repository with an initial commit, create a task, and
answer approvals or questions in its terminal.

For an upgrade, finish or explicitly stop tasks and quit the old app before
replacing the application bundle. Keep its Application Support data and original
project repositories; replacing the app is not a data reset. Install/upgrade
retention must still be accepted by the user on the final candidate.

## What this release provides

Atlas manages local projects, isolated agent workspaces and interactive terminals.
You can review changes, explicitly merge reviewed work and browse the project map.
Claude's and Codex's supported hooks provide conservative activity observations;
when a Codex version's hooks aren't available, Atlas shows process status. If a
Codex update sends an event this version of Atlas can't read, Atlas shows
"Waiting for Codex status" until the next prompt instead of a status it can no
longer follow. A finished response does not establish
that tests passed. Map connections represent bounded static source evidence.

Removing a task hides it while keeping its history and workspace files.
Projects with only inactive tasks can be removed without deleting their source.
Use File → Workspace Cleanup to reclaim eligible stopped, clean, merged workspace
files. Close external editors, terminals and other processes using that workspace
until cleanup finishes, check eligibility and confirm permanent deletion. There
is no recovery copy. A workspace with untracked or ignored files (for example
`node_modules` or build output) is refused. So is every workspace of a project
that tracks symbolic links. For those, Atlas explains a safe manual removal
that never forces. Branches, source repositories, baselines and history remain;
locked Git/ISO registration remains bookkeeping. Interrupted cleanup reports
needs attention and never automatically retries deletion.

Gemini/OpenCode are experimental. Automatic updates, automatic cleanup, recovery
copies, provider conversation attachment, verified test reporting and execution
after Atlas fully quits are deferred. Help → What the Map Understands explains
how to read the systems map, what it reads, its limits, and what it says when a
map is partial.
Help → Third-Party Notices lists the open-source components Atlas includes.

## Data and privacy

Atlas stores project/session metadata, drafts, baselines, terminal output,
operation records and agent names in local application data. Workspace files are local Git
worktrees; they share the source repository's object store. Removing a task or
project does not erase those records. Uninstalling the app bundle does not remove
its application data, source repositories or retained workspaces.

Inside each project's own `.git`, Atlas keeps:
- for each task, a branch and a locked worktree registration;
- for the project, an `atlas-iso` folder of workspace state.

These stay after a task or project is removed, and after Atlas is
uninstalled, as Git metadata of your repository. File → Workspace Cleanup
removes an eligible workspace's files.

Atlas launches installed coding agents with the task instructions in the
workspace. Those agents may send prompts, code and other information to their
provider under that provider's settings and policies. Existing provider account
credentials and access permissions remain in effect. Systems selected from the
map are context, not an operating-system access sandbox. Review provider approvals before
granting access.

Supported activity hooks use a temporary local Unix socket and normalized event
metadata. Atlas's side channel excludes transcripts, prompt/tool contents and
credentials: the hook reads a finished shell command only to find the workspace
files it read, and sends just those paths; terminal output is still retained separately and can contain
sensitive information. Source indexing reads supported files locally and does
not run project package scripts to infer relationships. The map stores names,
locations and short descriptions, never the values of environment files, and
an image's command shows only the program it runs. Explicit merges run the
repository's Git hooks, as your own `git merge` would. Skip hooks skips only
pre-merge-commit and commit-msg.

## Reporting a problem

During the initial friends rollout, report problems directly to the person who
gave you the Atlas download. Include Atlas/macOS/provider versions, the action
you took, the observed result and a small reproduction in a disposable project.
Share only relevant excerpts of terminal output; inspect them for sensitive
information before sharing. Describe UI click/trackpad/layout problems so they
can be reproduced manually. A public support contact/link must accompany the
download before broader publication; no address has been invented here.
