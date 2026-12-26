# Noon — install, use and report problems

Download Noon from [thenoonlight.com](https://thenoonlight.com)
(the ZIP is attached to each release of
[noon-releases](https://github.com/snehith01001110/noon-releases/releases)),
where each version's SHA-256 checksum is listed. Support:
[snehithn5@gmail.com](mailto:snehithn5@gmail.com). Use no other copy.

## 0.8.0 release notes

Noon 0.8.0 lets you give agents images and files, makes tasks on a computer you
reach over SSH much quicker to type in, and starts several tasks at once with
less waiting.

**Give agents images and files**
- **Paste, drop or pick files for a new task,** up to 10 files, 20 MB each and
  50 MB together. They're copied to the task's computer, over SSH too, and never
  into your project. Claude Code and Codex are told where they are.
- **Drop files on a running task's terminal,** or press ⌘V there with a screenshot
  copied. Their paths appear in the agent's input. Nothing is sent until you press
  Return.

**Computers over SSH**
- **Typing keeps up while other agents are busy,** on slow connections too.
- **Recent output shows first.** When you open or return to a terminal with a lot of
  output, Noon shows the latest part while it fills in the rest.
- **Update Now…** appears in the terminal when a helper update is waiting for your
  tasks to finish. It names what has to stop before you decide.
- **A task that can't start because its computer is disconnected says so,** and names
  the computer. What you wrote is kept.

**Starting tasks**
- **Tasks started together wait less for each other.** One that's ready no longer
  waits while the next one's workspace is made.
- **The task box remembers its project** after you reopen Noon, with the model and
  effort saved for it.
- **Adding a folder gives clearer Git guidance.** Noon names repositories inside the
  folder and says when a leftover `.git` or a repository without a first commit
  needs attention.
- **The old area picker is gone from New Task.** Choose the map's systems instead.
  Areas you chose for earlier tasks still show.

**Files and tabs**
- **Drag tabs into the order you want.** Map stays first, and the order is kept.
- **The Explorer follows the file you're looking at.**
- **Go to Definition finds more names,** such as a lambda's parameters.

**Removing things**
- **Removing a task now deletes its agent's conversation too:** the Claude Code or
  Codex files for that task's workspace. You can't undo it. Remove All Noon Data does
  the same for every task. A task whose workspace Noon freed by itself keeps its
  conversation until you remove the task.
- **Remove Host… now deletes Noon's files on that computer** unless you turn that
  off. If it can't be reached, Noon asks you to reconnect or keep the files.
- **Each task has its own temporary folder,** deleted with it.
- **Remove All Noon Data also turns off Open at Login.**

**iPhone**
- **Connections go through two relays run by Noon,** on separate computers. If one is
  down, your iPhone can reconnect through the other. Noon keeps the relays your paired
  iPhones already use until they've moved.

**Fixes**
- Noon opens again after a power loss that left its database's files out of step.
- Agents are told when Noon couldn't list another task's changes, instead of hearing
  that nobody changed a file.
- Reading Changes no longer touches the Git index an agent is using.
- What agents started ends with Noon if Noon is quit by the system or its background
  service goes away.
- Noon's updater is now Sparkle 2.11.1, a security update.

## 0.7.0 release notes

Noon 0.7.0 cleans up after finished tasks by itself, tells your iPhone when an
agent needs you, opens the files agents name with a ⌘-click, and keeps agents
working side by side better informed. Files open in a new editor laid out like
VS Code's.

**Finished tasks clean up after themselves**
- **Merged workspaces are now deleted automatically, by default.** Once a
  task's work is merged and its agent has ended, Noon deletes its workspace and
  branch, including files Git ignores (build output, dependencies, logs, local
  `.env` files).
  - This was off in 0.6.0. It starts soon after you update, including for tasks
    already merged. Squashed and rebased merges count too.
  - A 1, 3 or 7 day setting becomes "As soon as they're merged". Never stays
    Never. Change it in Settings → "Free merged workspaces".
  - Uncommitted or unmerged work is never deleted without asking you. A merged
    task whose agent ended because you quit Noon waits a day.
- **One list for what needs you.** When a finished task holds work that isn't
  anywhere else, the foot of the task list says so. It opens File → Workspace
  Cleanup, where each task shows what it holds and its size: Delete, Delete All
  or Keep.
- **Remove now deletes a task** instead of hiding it: workspace, branch and
  history. Noon asks first and says what work would be lost. You can't undo it.
  - Tasks you removed in earlier versions are also deleted if they hold no work
    of their own. If they do, they're in the same list.
- **A cleanup can't stop halfway.** A commit or fetch elsewhere in the repository
  could leave a workspace half deleted for good. Noon finishes those by itself
  now, also the ones 0.6.0 left.
- **Nothing stays behind in your repository or in Noon's own folder:** worktree
  records, branches and settings of finished tasks go, and so do stray files
  agents left beside their workspaces, once nothing has touched them for a day
  and no task is running.
- **No more 20-workspace limit.** "Too many task workspaces" is gone.

**Your iPhone**

Most of this needs the new Noon for iPhone, which you build from the source. It
isn't publicly on TestFlight or the App Store. An iPhone app built from 0.6.0
still works, without the new features.

- **A live card on the Lock Screen and in the Dynamic Island** shows what your
  agents are doing. It sounds when one needs you, finishes or hits an error.
  - Off until you press Turn On in the iPhone app. While you're using the Mac,
    news waits.
  - The Mac must be awake with Noon open. Starting a card while the app is
    closed needs iOS 17.2 or later.
- **Notification text is encrypted for your iPhone.** It passes through Noon's
  server and Apple, which can't read task names or any text.
  - They can see whether it says finished, needs you or error, plus its size and
    time.
  - The server also sees your Mac's IP address and your iPhone's address at
    Apple. It stores and logs none of this. More at
    [thenoonlight.com/privacy](https://thenoonlight.com/privacy/).
- **A task opens on the phone at its final size,** instead of scrolling through
  its history first.
- **A task open on both devices fits both.** The one you used last sets the
  size. The Mac shows "Open on <phone>" with "Use on This Mac". The phone offers
  "Use iPhone Size".
- **Scrolling in the phone's terminal** is reworked, and the keyboard can be
  hidden.
- **Bad networks:** the phone reconnects within seconds and says when typing may
  not have arrived. A second, spare relay covers a failed one, and you can set
  your own in Settings.
- **Open Noon when you log in** (off until you choose it), so your phone can
  reach the Mac after a restart.
- **Privacy Mode,** in the task list's … menu: ask for Face ID (or the device's own
  unlock) to open Noon, and hide task names in notifications and on the live card. Both
  are off until you choose them. The app switcher always hides Noon's screen.
- **Copy Connection Details** on the phone, for reporting a connection problem.

**Agents working side by side**
- Agents hear about each other at their next tool call, once, by task name.
- They're also told about your own commits and pulls on the main branch.
- They're warned before a script edits a file another task changed.
- Each agent is told the first line (up to 120 characters) of what you asked the
  others. Don't put a password or key there.
- Agents can now read another task's changes to a file, including uncommitted
  ones.
- Task rows show which Claude Code agents messaged each other.
- A pull request merged on GitHub shows without pressing Fetch. To turn this
  off: `git config noon.autoFetch false`.

**The editor**
- **Files open in a layout you know from VS Code,** in Noon's own colours: the
  folder path on top, indent guides, matching brackets, and line, column,
  indentation and language in the status bar.
- **A minimap, and sticky scroll,** which keeps the enclosing lines at the top.
  Both are on; switch them off in Settings → Appearance.
- **VS Code's Mac shortcuts work,** except those for things Noon doesn't have, such as
  a debugger. Help → Keyboard Shortcuts (⌘K ⌘S) lists every one and what it does.
  ⌘N, ⌘O, ⌘1 to ⌘3 and ⇧⌘W keep their meaning in Noon.
- **New with them:** a command palette (⇧⌘P), several cursors, folding, find and
  replace with regular expressions, Go to Definition (F12), and up to three editors
  side by side (⌘\).
- **Markdown and SVG files open beside their preview,** which follows what you
  type. The two sides scroll together, and links open in tabs. Show both, the
  source or the preview.
- **PDFs and images open in Noon,** also on a computer over SSH, with zoom, and
  you stay on your page when an agent writes a PDF again. Videos and other files
  are previewed in their tab, for projects on this Mac.
- **Coloured file icons,** and colours for JSON, Markdown, YAML and shell files.
- **"Open in Visual Studio Code" is gone,** and so are the buttons for other
  editors. Reveal in Finder and Copy Path stay.
- A scrolled file could come back at line 1 when you returned to its tab. It
  keeps its place now.
- A file its colouring can't handle now shows without colours. In 0.6.0 it could
  end Noon's background service.

**In the app**
- **⌘-click a file an agent names** in a terminal and it opens in Noon, at its
  line, also on a computer over SSH. A file outside your projects opens
  read-only.
- An ended agent's terminal shows a large **Resume Agent** button.
- "Needs approval" clears as soon as you answer. A refused or interrupted turn
  reads Ready.
- The status bar says when a computer is overloaded.
- **Your own theme:** Settings → Appearance → Add Theme… takes a Zed theme file with
  a dark theme and recolours the whole window, open terminals included. Agents
  keep running. Light themes aren't supported.
- **More keys reach programs in a terminal:** Shift or Control with an arrow or
  function key did nothing before. Text a program marks as blinking may now
  blink.

**Fixes**
- **Codex 0.180.0 works:** Noon 0.6.0 couldn't start a chat with it.
- **Codex chats get their own titles** while Noon's tools stay available to them. To
  leave those tools out: Settings → General → Skip cross-task tools for Codex.
- **New Task lists Codex's models,** read from the Codex installed on the project's
  computer. Other… still takes any model ID.
- **Long drafts** no longer make the task box jump: it grows to a limit, then scrolls, and
  shows the cursor after a paste.
- **Tasks stuck at "Launch failed":** a task whose agent was running when Noon was
  ended abruptly could read "Launch failed" and couldn't be resumed. It can now,
  also one that 0.6.0 left that way.
- The map stopped colouring changed files after you deleted a finished task's
  record.
- An agent that had merged `main` could still be told its copy was old.
- A subagent could use up news meant for the task's main agent.
- iPhone pairing works with Mac user names longer than 21 characters.
- One failed read of the paired-phones list could forget every phone.
- A source file that hangs its parser no longer stops every project's map. A map
  that failed because Git was slow is tried again.
- Resizing Settings or Help no longer holds the main window's map still.
- Switching to an ended terminal no longer trims its output.
- Add Project over SSH says which repository it added when you picked a folder
  inside one.
- A task set to start after another is refused at once if it could never start.
- A login shell no longer stays behind when Noon's background service quits
  early.
- Side-panel dividers no longer light up under the mouse.

**Computers over SSH** get these changes once Noon's helper there updates, which
needs no task running and no Noon terminal open.

**Mac requirements** are unchanged: Apple silicon, macOS 27 (tested on 27.0.1),
Apple's Command Line Tools. Noon → Check for Updates… offers 0.7.0 from 0.6.0
and earlier (0.4.2 can't check: download it by hand).

**Acceptance:** automated checks cover these changes. On a real locked iPhone,
the live card sounded, named the task needing a response, cleared when answered
on the Mac, came back after an app update and opened the task on a tap.
Everything else here, the cleanup and ⌘-click included, hasn't been confirmed by
hand yet.

## 0.6.0 release notes

Noon 0.6.0 is the first release since Noon became open source, adds a way
to follow and answer your agents from an iPhone, and draws a task's new
files on the map.

**Your agents on your iPhone**
- **Settings → iPhone pairs an iPhone** with a QR code. A paired phone
  lists your tasks live, opens a task's terminal live and types to its
  agent. While the phone has a task open, the task's terminal takes the
  phone's size; leaving it gives back the Mac's.
- **It works from any network, with nothing else to install** on either
  device: no Remote Login, no SSH, no VPN. Both devices stay connected to a
  relay, which is how they find each other; the traffic goes directly when
  it can (the same Wi-Fi, for example), otherwise through the relay. It's
  encrypted end to end, so the relay can't read it, but it sees both
  devices' IP addresses, their device keys and when they connect. Noon's
  default relay is, for now, the nearest of n0's public relays (n0 makes
  iroh, the networking library Noon uses), which are meant for testing;
  Settings → iPhone → Change… takes your own (`deploy/relay/` in the source
  has what you need to run one). While a phone is paired or being paired,
  Noon may ask your router to open a port for it (UPnP, NAT-PMP or PCP), so
  that more connections go directly.
- **The code works once,** for 10 minutes, and carries no key: the phone
  makes its own. Remove disconnects a phone until it pairs again.
- **Keep this Mac awake while it's plugged in** (on while an iPhone is
  paired; turn it off in Settings → iPhone) keeps a Mac on power
  reachable; closing the lid or choosing Sleep still sleeps it. When the
  phone can't connect, it says why: no internet, the Mac asleep or Noon
  closed (and since when), the relay out of reach, or the Mac not answering.
- **Noon for iPhone isn't on the App Store or TestFlight yet.** Build it
  from the source (`noon-phone/` in the repository; the steps are in
  `docs/PHONE.md`).

**The map**
- **A task's new files are on the map,** in the frame their folder belongs
  to, outlined in the agent's colour ("Added by …"). A new, empty
  repository's map no longer stays a blank box while a task fills it.

**Agents on a slow computer**
- **Noon no longer holds up an agent when a disk stalls.** On a computer
  with a slow disk or a network home folder, Claude Code could show
  "UserPromptSubmit hook … timed out after 2s" and wait those two seconds.
  Noon now gives up after half a second, silently, and tells the agent what
  it missed at the next chance. A computer reached over SSH gets this once
  Noon's helper there updates, which needs no task running and no Noon
  terminal open on it.

**Open source**
- **Noon is open source under the Apache License 2.0,** at
  [github.com/snehith01001110/noon](https://github.com/snehith01001110/noon).
  About Noon and Help's Terms say so.

**Updates**
- **Noon's updater is now Sparkle 2.9.6,** which fixes how an update's
  file differences are applied when they hold a symbolic link, and hardens
  how an update is installed.

**Mac requirements** are unchanged: Apple silicon, macOS 27 (tested on
27.0.1), Apple's Command Line Tools. Noon → Check for Updates… offers 0.6.0
from 0.5.1 and earlier (0.4.2 can't check: download it by hand).

**Acceptance:** automated checks cover these changes; hands-on acceptance
is still pending, and Noon for iPhone hasn't yet been tried on a real
iPhone.

## 0.5.1 release notes

Noon 0.5.1 makes terminals on a computer reached over SSH respond again,
shows tasks merged on GitHub as merged, and smooths a few rough edges from
0.5.0.

**Terminals over SSH**
- **A task's terminal no longer stalls on a large shared computer.** Since
  0.4.1, Noon's helper paused each task's terminal every few seconds to
  look at the computer's running programs (so Stop can end what the agent
  started); on a big machine used by many people that look took long
  enough to make typing, resizing and scrolling lag. It now looks on the
  side and reads only your own programs. Stop ends what it ended before.
- **To get it on a computer you reach over SSH:** Noon's helper there (in
  your own `~/.noon`, no admin needed) updates once nothing runs on it.
  Stop that computer's tasks and close its Noon terminals, reconnect, then
  Resume each task: the agents carry on in the same conversation.

**Agents working side by side**
- **Merged on GitHub reads as merged:** after a Fetch or Pull, a task whose
  work is in `origin/main` but not yet in your `main` reads "In
  origin/main" in the Agents list, and Changes offers Pull main…. After the
  pull it reads "Merged into main". Noon never fetches on its own for this;
  a squash or rebase merge on GitHub isn't recognised yet.
- **Options that would take an agent out of Noon are refused** when a task
  starts: Claude Code's `--worktree`, `--tmux`, `--cloud`, `--from-pr`,
  `--teleport` and the like, which would resume another session or run the
  agent outside Noon's terminal and workspace.
- **No suggested merge order:** it's gone from the Agents list, the
  Repository pane and a task's "Where its changes meet".

**Details**
- **No menu bar icon:** everything in its menu is in the main menus.
  Closing the window still leaves Noon running; click its Dock icon or
  choose Window → Noon to bring it back.
- **New Terminal opens in the project's own folder,** never a task's
  workspace; the arrow beside + still opens one in a task's workspace.
- **Closing the last terminal** hides the panel, without a "No such
  terminal" alert.
- **Settings' text size follows ⌘+ and ⌘−** while Settings is open.
- **The map stays still while you move or resize the window,** and a
  project hidden from the map looks hidden in the Projects list.

**Mac requirements** are unchanged: Apple silicon, macOS 27 (tested on
27.0.1), Apple's Command Line Tools. Noon → Check for Updates… offers 0.5.1
from 0.5.0 and earlier (0.4.2 can't check: download it by hand).

**Acceptance:** automated checks cover these changes; hands-on acceptance
is still pending, and the SSH fix hasn't yet been measured on a large
shared computer.

## 0.5.0 release notes

Noon 0.5.0 is about many agents at once: they hear when work lands, start
after each other, and Noon sees merges you make yourself. It also brings a
terminal panel, Find in Files, a Git history you can read, and typing that
keeps up over SSH.

**Agents working side by side**
- **Told what landed:** when a task is merged, each running agent is told
  at its next step which of its files changed and the one Git command that
  shows the change. "Update from 'main'" tells it which files arrived.
- **Merges made in a terminal count:** a task merged with `git merge` in
  your project's folder, or by a pull, reads "Merged into main" within
  seconds and the other agents are told, as after Merge…. An agent that
  takes `main` itself isn't told again.
- **Start after another task:** in New Task, Start → "After … is merged"
  waits and starts on the merged result.
- **Who is working where:** New Task lists the running tasks and warns when
  the systems you pick are being changed; finished work others build on
  says to merge it first; clean forecasts read "no text conflicts".
- **One name** for a task and its agent, no more "Agent 2"; Rename…
  changes it everywhere.

**New places to work**
- **A terminal panel** (⌃`): your own shells under the map and files, with
  your prompt and PATH; several tabs; on a host over SSH too.
- **Find in Files** (⇧⌘F): a Search tab in the sidebar, with case, whole
  word and regular expressions, files to include and exclude.
- **Git history:** the project's Repository tab shows its whole history;
  a commit or a task's changes open as a tab with their diff.
- **The Agents list** (was Tasks): roomier rows with each task's commits
  and lines changed.

**Seeing agents**
- **A working agent is plain to see:** its token pulses with a halo, and
  tokens keep their size at every zoom. Settings → Notifications → "In the
  window": Subtle, Bold or Loud.
- **The map stays still when Git writes:** an agent's own merge or
  checkout no longer moves its token or counts as its edits.

**Details**
- **Typing over SSH keeps up:** echo stays under 100 ms with busy agents
  (was seconds), and locally under a millisecond.
- **Workspace Cleanup is easier to read:** a summary, why each workspace is
  kept, and Free This Workspace… for one.
- **Questions asked mid-operation drop down as sheets,** so the window
  keeps updating behind them.
- **The task box remembers Model and Effort,** and follows `/model` or
  `/effort` typed in the task's terminal.
- **Full screen beside the camera** (Settings → Appearance), off by
  default.

**Mac requirements** are unchanged: Apple silicon, macOS 27 (tested on
27.0.1), Apple's Command Line Tools. Noon → Check for Updates… offers 0.5.0
from 0.4.3 and earlier (0.4.2 can't check: download it by hand).

**Acceptance:** automated checks cover these changes; hands-on acceptance
of most of them is still pending.

## 0.4.3 release notes

Noon 0.4.3 fixes 0.4.2's freeze at launch.

- **Noon no longer freezes on "Connecting…"** after it opens. In 0.4.2, the
  setting for the menu bar icon made Noon rebuild its menus without end.
- **The menu bar icon is always shown again,** as in 0.4.1: Settings →
  General no longer has "Show Noon in the menu bar".

**Updating from 0.4.2:** 0.4.2 freezes before it can check for updates.
Force quit it (⌥⌘Esc), download 0.4.3 from
[thenoonlight.com](https://thenoonlight.com) and replace Noon in your
Applications folder, or run `brew upgrade --cask noon`. Your projects and
task history are kept. From 0.4.1 or earlier, Noon → Check for Updates…
offers it.

Everything new in 0.4.2 is included. **Mac requirements** are unchanged:
Apple silicon, macOS 27 (tested on 27.0.1), Apple's Command Line Tools.

**Acceptance:** automated checks cover the fix. Hands-on acceptance of
0.4.2's changes is still pending.

## 0.4.2 release notes

Noon 0.4.2 is a tidier Noon: a new Settings window, shorter messages, Effort
beside Model and Mode, your skills suggested as you type, and a window that
fits smaller screens. It includes everything below; earlier versions don't.

**A tidier Noon**
- **A new Settings window** in four tabs: General, Appearance, Notifications
  and Workspaces. New there: show Noon in the menu bar, check for updates
  automatically (with Check Now), wrap long lines, show changes side by side,
  and free the workspace after merging by default.
- **Shorter messages:** every message, warning and error says what happened
  and the one thing to do.
- **Less clutter:** the toolbar's Layout menu (its items are in the View
  menu), the task pane's text-size menu (View menu and Settings →
  Appearance) and its files-changed banner, and repeated titles and icons
  are gone. The map's connection counts are in Map coverage (ⓘ).
- **Help → Troubleshooting** holds the logs, diagnostics and performance
  report.

**Starting a task**
- **Effort beside Model and Mode,** in New Task and in the task box's agent
  menu: the agent's default, low, medium, high, xhigh or max, remembered per
  project and agent and kept on Resume. Claude Code gets `--effort`; Codex
  gets `model_reasoning_effort`. Not every model accepts every level. Codex's
  `ultra` is still set through Other options.
- **Your skills, suggested as you type:** `/` at the start (Claude Code) or
  `$` and a letter (Codex) lists the matching skills from the project as
  committed, your own skills folders and Claude Code plugins. Return or Tab
  uses one; the task runs it. Noon reads only each skill's name and
  description, and keeps neither.
- **A steadier task box:** adding or deleting a line no longer makes the
  sidebar jump.

**The map**
- **An agent's tile shows its file's connections,** quieter than the file
  you point at. Turn it off in Settings → General.
- **Softer lines:** rounded corners, gently curved direct lines, and dots and
  a ring on the file you point at.
- **No more lines between agents** that changed the same files. The task row,
  the hover card and the amber rings still show what tasks share.

**The window**
- **Fits smaller screens:** the title bar and toolbar are one row, and the
  smallest window is 760 × 600 (was 1120 × 720). In a narrow window, a task's
  details and the sidebar take turns.
- **One look throughout:** sheets lay out their buttons the same way, a
  task's header keeps its agent's colour as a top edge, and panes use thin
  dividers instead of cards.
- **Accessibility:** Increase Contrast strengthens lines, secondary text and
  the selection; Reduce Transparency makes the labels over the map solid.

**Details**
- **Shorter notifications:** "Agent 2 needs approval" over the task's name
  and project.
- **Workspace Cleanup frees workspaces holding Xcode's package clones**
  (`SourcePackages` in a build folder), which used to be kept and could reach
  the limit of 20 workspaces per project.
- **Git 2.39 Workspace Cleanup** also passes on a Debian 12 host.

**Mac requirements:** Apple silicon, macOS 27 (tested on 27.0.1), Apple's
Command Line Tools. Host requirements are unchanged from 0.4.1.

**Updating:** Noon → Check for Updates… offers this update to earlier
versions that have the in-app updater.

**Acceptance:** automated checks and off-screen renders cover these changes.
Hands-on acceptance of the new Settings, the window layout, Effort, skill
suggestions, notifications and the map's lines is still pending.

## 0.4.1 release notes

Noon 0.4.1 is about seeing every agent and getting their work merged with
fewer steps. It includes everything below; earlier versions don't.

**Starting a task**
- **Faster starts:** about a second from Return to the agent running on a
  medium repository. A starting row says what it is waiting for.
- **A project's setup:** files Git ignores (such as `.env`) copied into each
  new task, and a setup command you choose run before the agent. It is never
  read from the repository.
- **Model and mode in the task box:** Plan first, Ask before edits, Edit
  without asking or Work without asking, remembered per project and agent.
- **Help explains folder trust:** an agent asks once per project; a task's
  workspace inherits the trust you gave the project's folder (as before).

**Knowing what's what**
- **Rows that read as the task:** the agent's own title for its task (from the
  title it gives its terminal), the state in words, and sections for Needs
  you, Working, Finished and Merged. Rename Task… sets your own name.
- **One look for every list,** a theme-wide spacing scale, tabs and dividers,
  and your terminal font, size and line height in Settings → Appearance.
- **Help in its own window,** searchable, opening on Start here; "Learn More"
  on an error opens the section that explains it. A new install is guided
  through its first session once, and you can skip it.

**From finished to merged**
- **Changes you can read:** the whole change in one scroll with syntax
  colours, changed words marked and unchanged lines folded; side by side when
  the pane is wide enough.
- **Commit and Merge…:** commit, check and merge in two clicks, optionally
  freeing the workspace and pushing.
- **Update from 'main':** Noon merges the project's branch into a task's when
  it merges cleanly. **Ask Agent to Resolve…** pastes a message for you to send
  (Noon never sends it).
- **Push Branch… and Open Pull Request:** a readable branch name, opened in
  your browser. Noon has no GitHub sign-in.
- **Free merged workspaces automatically,** off until you turn it on: only
  after the days you choose, never while an agent or a program works there.

**Across projects and the map**
- **The map shows the projects you choose,** on one or several computers,
  and fills the window at any zoom. Names are readable, lines stay drawn, and
  you can't zoom so far that the map is lost.
- **Agents are followed into other projects** they read or edit, and a task
  can work in several projects ("Also works in"), each reviewed and merged on
  its own.
- **The map survives an update:** after an update that reads files
  differently, the last map stays shown while the new one is built.

**Details**
- **Stop ends what the agent started,** including commands in sessions of
  their own. Shared servers (ssh, tmux and others) are kept and named.
- **Workspace Cleanup no longer needs Git 2.42:** checked with Git 2.39 on a
  Mac; not yet on a Debian 12 host. A computer whose Git is older than 2.39 is
  told so when it connects.
- **Folder setup over SSH:** a plain folder or a repository with no commits on
  a Linux host can be set up as a project, with the same review as on the Mac.
- **Help → Send Feedback… and Report an Issue,** and an offer to send a crash
  report after Noon quits unexpectedly. Nothing is sent without your click.
- **Merge commits** read `Merge Noon task "<title>" into main`.

**Privacy change:** Noon now reads the title an agent gives its terminal, to
name the task. It reads nothing else of your prompts or transcripts.

**Mac requirements:** Apple silicon, macOS 27 (tested on 27.0.1), Apple's
Command Line Tools. Host requirements are unchanged from 0.4.0.

**Updating:** earlier Sparkle-enabled versions are offered this update through Noon → Check
for Updates…. The first launch rebuilds each project's map index in the
background, keeping the last map shown meanwhile.

**Acceptance:** Automated checks, off-screen renders and paid real-agent runs
cover these changes. Hands-on acceptance of the new screens, SSH with real
agents and a downloaded install and update is still pending.

## 0.4.0 release notes

Noon 0.4.0 adds Linux projects over SSH alongside projects on your Mac.

- **Add Project over SSH.** Choose an SSH alias or enter an address, answer SSH's own prompts, then browse for a repository on the host.
- **Work across computers.** Tasks, files, Changes, Git actions and maps follow their owning computer. Remote tasks show the host name; remote paths offer Copy Path and Open in Terminal.
- **Keep remote tasks running.** Disconnecting, sleeping or quitting Noon leaves host tasks running. Saved computers reconnect on launch; reconnect restores task history and output. A second Mac takes over explicitly.
- **Update helpers safely.** Noon installs its helper in `~/.noon`, retains active tasks on an older helper, and switches only after the host is idle. A newer helper stays running and asks you to update Noon.
- **SSH credentials stay with SSH.** Noon uses your SSH configuration, does not forward your agent, and never stores a password or passphrase. Changed host keys are refused for you to investigate.
- **Remove hosts deliberately.** Forget a connection or explicitly remove its helper/data after projects, active work and retained workspaces are cleared.

**Mac requirements:** Apple silicon, macOS 27 (tested on 27.0.1), Apple's Command Line Tools, and local agents if you run tasks on the Mac. No new macOS 14/15 compatibility claim is made before second-Mac acceptance.

**Host requirements:** Linux x86_64 or aarch64, working SSH access, Git, the agents you want installed and signed in there, and about 200 MiB free in the home folder. macOS and Windows hosts are unsupported.

**Updating:** Earlier Sparkle-enabled versions can receive this signed update through Noon → Check for Updates…. For manual installation, quit Noon before replacing the app; keep application data and original projects to retain history.

**Acceptance:** Automated checks use disposable Linux hosts and shell/provider stand-ins. Manual UI, real-agent SSH, downloaded install/update and Release performance acceptance remain pending.

**Known limitation:** Git 2.39 on Linux cannot use Workspace Cleanup; cleanup safely refuses and retains the workspace. Compatibility is deferred.

## 0.3.0 release notes

Noon 0.3.0 makes it easier to start with a folder of code and keeps the workspace responsive as you work.

- **Start with a folder.** Add a folder without Git, or a repository with no commits. Noon explains the setup, lets you exclude detected dependency/build folders, and records the first commit with your consent. Existing ignore rules are respected. Progress and Cancel are built in; setup adds no remote and uploads nothing.
- **Faster terminals.** Output wakes the terminal as it arrives, with less processing on the main thread. Large map and Changes replies decode alongside terminal replies.
- **Smoother layout.** Divider drags update the panes without rebuilding the window. The map holds its size until the drag settles; Focus Map and Focus Details switch immediately.
- **Less background work.** Only task rows whose information changes redraw. Off-screen Changes refresh every 15 seconds; selected and visible tasks keep the faster refresh.
- **Quicker task switching and launch.** Visited terminals keep their content and host. Projects and tasks load while Noon discovers your shell environment and tools.
- **Shared animations.** Working pulses and trails share a clock that pauses when hidden or Reduce Motion is enabled, with recovery after a stall.
- **Performance reports.** Help → Save Performance Report… exports a JSON report and a readable summary for diagnosing responsiveness.

**Requirements:** Apple silicon, macOS 27 (tested on 27.0.1), Apple's Command Line Tools, and Claude Code or Codex installed and signed in. Older macOS acceptance remains pending.

**Updating:** Noon 0.2.0 and 0.1.0 can receive the signed update through Noon → Check for Updates…. For manual installation, quit Noon before replacing the app; keep its application data and original projects to retain history.

**Good to know:** a terminal's first visit can briefly wait for its replay; off-screen Changes counts may lag by up to 15 seconds. Noon remains dark-only and needs at least 760 × 600 points; below about 850 points wide with a task's details open, the sidebar steps aside (⌘0 brings it back in place of the details).

Manual UI, install/update and Release performance acceptance remain pending.
The version targets macOS 14 at build time, but this release makes no new
public macOS 14/15 compatibility claim before second-Mac acceptance.

## 0.1.0 release notes

The first release brings local project navigation, isolated coding-agent tasks,
interactive terminals, change review, explicit Git merges and a project map to
Apple Silicon Macs. Claude Code and Codex use your separately installed tools
and existing accounts; Noon follows both through their hooks.

Tasks disappear when removed, and finished task history no longer prevents
project removal. The task composer, click targets and map panning have been
revised. The systems map replaced the old area map: Noon lays systems out
automatically, refreshes the map as files change, and dragging pans the view.
The area editor and declared roles are gone; arrangements saved by older versions
stay on disk, unused. Manual usability acceptance is still pending.
File → Workspace Cleanup provides confirmed permanent removal of eligible
stopped, clean, merged workspaces, including their Git registrations and
merged task branches, while retaining source repositories and task history.
It explains each refusal with a next step.

**Starting and working:**
- A first-run welcome guides you through Git, an agent and a first project.
- One agent menu in the composer and New Task chooses Claude Code or Codex.
- Missing tools are named, with Install Command Line Tools and Rescan.
- Reconnect restores a lost connection to Noon's task service without
  stopping running agents.
- View → Bigger Text and Smaller Text size the terminals and diffs.
- **Parallel agents:** each task is a numbered, colored agent ("Agent 1") you
  can rename. On the map its token moves to the system it's working in and
  names the file; the Tasks list shows what each one is doing, and files two
  agents both changed are named before you merge.
- Help → Noon Help opens the bundled guide, a Markdown file, in your text
  editor; so do What the Map Understands and Third-Party Notices.

**The map:**
- **Opening:** a project with one system opens on its inside, and folders
  show how much code they hold.
- **Connections:** one view shows all mapped connections across the whole
  repository; dependency arrows are lighter and thinner.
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
- **Larger repositories:** every project automatically uses the larger
  reading budget, up to 512 MiB of text and 250,000 files. Map coverage (ⓘ)
  shows what each map took; no checkbox is needed.
- **Keyboard and VoiceOver:** Find, the Files tab and the inspector are built
  to be used with both. Hands-on acceptance is pending.

**At scale:** Noon stays responsive with many projects, tasks and large
change sets. It pauses background reads while no window is open.

This version requires macOS 27.0 or later, with 27.0.1 as the tested host. Intel,
older macOS and automatic cleanup are deferred.

## Requirements and installation

This release supports Apple Silicon Macs on macOS 27 (tested on 27.0.1).
The build's deployment target is macOS 14, but macOS 14 and 15 acceptance
remains pending on a second Mac; this release makes no compatibility claim
for them. Future macOS versions are checked as they become available. Intel
Macs are outside this release's support scope.

Download the published ZIP and compare its SHA256 with the published checksum.
Extract it, move Noon.app to Applications, then open it normally. The accepted
download must be Developer ID signed, notarized and stapled; development copies
are not substitutes for this distribution check. Rust and the full Xcode IDE are not required
to run the downloaded app. A working Apple Git installation is required: Noon
invokes `/usr/bin/git` for project inspection, review and merges. Workspace
setup uses the `git` found first on your `PATH`, which is the same Git when
Noon is opened from the Finder. Xcode supplies these
tools on development Macs; otherwise install Apple's Command Line Tools.
Noon checks for Git and for Claude Code and Codex when it starts. When
something is missing, the task composer and New Task say what to install:
- **Install Command Line Tools** opens Apple's installer;
- **Rescan** looks again after you install or update a tool, so you don't
  have to restart Noon.

You can also run `xcode-select --install` yourself; see
[Apple's installation instructions](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools).
Agents run with your login shell's environment (what `.zprofile` and
`.zshrc` set, read once when Noon starts, within 5 seconds), including when
Noon is opened from the Finder. Noon looks for agents in that PATH and in
`~/.local/bin`, Homebrew, npm, nvm, Volta and bun folders. The
release still needs a check on a clean Mac.

Install and authenticate Claude Code or Codex separately using the provider's
instructions. Noon reuses the installed tools, account and permission settings;
it does not install tools or log in for you.

How Noon works with each agent. This was checked against the installed
versions and with automated test fixtures; a full task with your own account
has not been run yet.
Noon works with the latest Claude Code and Codex as you update them.
- **Claude Code** (checked with 2.1.296 through 2.1.303): Noon sends your
  instructions and shows what the agent reads, edits and asks.
- **Codex 0.160.0 and later:** Noon sends your instructions and shows the
  agent's tool use and when it needs you, through Codex hooks. The hooks were
  checked end to end with 0.162.1, with a stand-in model; earlier versions were
  checked for launch and hook loading. You trust Noon's hooks once, when Codex
  says "Hooks need review"; later tasks don't ask again. You answer approvals
  in its terminal. If a Codex version's hooks aren't available, Noon shows
  whether it is running; if a future Codex drops the options Noon starts it
  with, Noon says so and you can still run it as a plain terminal.
- **Older Codex versions, custom commands and other agents** run as a plain
  terminal, with your own instructions.

To start, add the folder that holds your code (a folder without Git, or a
repository with no commits, gets "Set up version control": a `.git` folder and
a first commit, with your consent), create a task, and answer approvals or
questions in its terminal.

Noon checks for updates daily (Sparkle; Noon → Check for Updates… checks
now) and asks before installing a signed update; installing quits through
Noon's own quit, which asks before stopping running tasks. New versions are
also posted at [thenoonlight.com](https://thenoonlight.com). For a manual upgrade, finish or explicitly stop tasks and quit the old app before
replacing the application bundle. Keep its Application Support data and original
project repositories; replacing the app is not a data reset. Install/upgrade
retention must still be accepted by the user on the final candidate.

## What this release provides

Noon manages local projects, isolated agent workspaces and interactive terminals.
You can review changes, explicitly merge reviewed work and browse the project map.
Claude's and Codex's supported hooks provide conservative activity observations;
when a Codex version's hooks aren't available, Noon shows process status. If a
Codex update sends an event this version of Noon can't read, Noon shows
"Waiting for Codex status" until the next prompt instead of a status it can no
longer follow. A reply that ends while a command the agent started still
runs shows "Running in background" until the command ends; one still running
when you send your next prompt (a dev server) holds no later reply. A finished
response does not establish that tests passed. Map connections represent bounded static source evidence.

Every task works in its own copy of its project (a Git worktree) under Noon's
application data: a fresh checkout of the project's current commit on its own
branch. Uncommitted edits and files Git ignores (`.env`, `node_modules`,
`.venv`, build output) aren't in it, so the agent installs or creates what it
needs; each workspace takes disk space until Workspace Cleanup, or removing
a merged task, frees it. Making the checkout runs your Git filters (Git LFS
fetches its files) but never your repository's Git hooks; only Merge runs
those. In a repository whose tracked files use a Git
filter (Git LFS sets one up), Noon reads files without running it: Changes
compares Git LFS files with their stored size and fingerprint, but files
under other filters, and LFS files it hasn't checked yet, can show as
changed when they aren't, uncommitted files
can't be counted, a merge whose changed files use the filter can't be
checked or made (use your own Git tools), and cleanup keeps the workspace
unless its only filtered files are Git LFS files holding exactly their
content, with that content also in the repository's Git LFS storage. Removing a task
deletes it whole: its workspace, branch and history, after saying which work isn't
anywhere else. Removing a project deletes its finished tasks the same way and never
changes its source; if some hold work, Noon asks whether to delete or keep it.

A finished task's workspace is deleted by itself once its work is merged and its agent
has ended, with the files Git ignores in it. What only you can decide is listed in File →
Workspace Cleanup, and the foot of the sidebar says when something is there: each task
with what it holds and its size, and Show, Keep or Delete…, or Delete All after one
question. There is no recovery copy. Running tasks are never touched. A deletion that is
interrupted finishes by itself, also one that an earlier version of Noon left half done.

Gemini/OpenCode are experimental. Recovery copies, provider conversation attachment, verified test reporting and execution
after Noon fully quits are deferred. Help → What the Map Understands explains
how to read the systems map, what it reads, its limits, and what it says when a
map is partial.
Help → Third-Party Notices lists the open-source components Noon includes.

## Data and privacy

Noon stores project/session metadata, drafts, baselines, terminal output,
operation records, maps and agent names in local application data
(`~/Library/Application Support/dev.thenoonlight.atlas`). Workspace files are
local Git worktrees there; they share the source repository's object store.
Time Machine skips the workspaces and the map's caches; a workspace's
uncommitted changes are therefore not in your backups. Removing a task deletes
its record and history. Removing a project deletes its map.

Inside each project's own `.git`, Noon keeps:
- for each task, an `atlas/<task>` branch and a locked worktree registration;
- for the project, an `atlas-iso` folder of workspace state and an
  `atlas-operation.lock` file.

Cleaning up a task's workspace removes its registration and, when merged, its
branch. When no Noon workspace is left in a project, Noon removes its `atlas-iso`
folder and lock as well; the next task makes them again.

While a task runs, its activity hooks use a short-lived folder in `/tmp`
(`atlas-git-…`, `atlas-hooks-…`, `atlas-codex-…`); Noon removes it when the task
ends, and on its next start removes any left by a crash.

## Uninstalling Noon

Choose Noon → Remove All Noon Data…. Noon checks for running tasks and lists
work that would be lost. After confirmation, it removes local workspaces, Noon's
Git bookkeeping, its application data and preferences, and its login item. Then
it quits. Move Noon to the Trash. Your project checkouts and their commits stay.

Use Remove Host separately for each remote computer. Removing a connected host
defaults to deleting its `~/.noon` after its projects and tasks are cleaned up.
If a host is unreachable, reconnect first or explicitly choose **Forget Host
and Keep Files**.

Noon removes supported Claude Code and Codex transcripts it can match to the
exact workspace of a removed task. Provider accounts, shared settings, and
history for other projects stay. Some Codex history may be retained when another
conversation depends on it or when its ownership can't be established.

If you deleted Noon's data folder in Finder, install or reopen Noon with the
same data folder location and add the original projects again. Workspace
Cleanup can then find Noon's Git records and workspaces that survived. Review
any work it reports before removing it. A different Noon data folder keeps the
old installation's workspaces separate.

Noon launches installed coding agents with the task instructions in the
workspace. Those agents may send prompts, code and other information to their
provider under that provider's settings and policies. Existing provider account
credentials and access permissions remain in effect. Systems selected from the
map are context, not an operating-system access sandbox. Review provider approvals before
granting access.

Supported activity hooks use a temporary local Unix socket and normalized event
metadata. Noon's side channel excludes prompt/tool contents and credentials:
the hook reads a finished shell command only to find the workspace files it
read, and sends just those paths. Noon also reads the title an agent gives its
conversation, from the title the agent sets on Noon's terminal (shown on the
task's row); terminal output is retained separately and can contain sensitive
information. Source indexing reads supported files locally and does
not run project package scripts to infer relationships. The map stores names,
locations and short descriptions, never the values of environment files, and
an image's command shows only the program it runs. Explicit merges run the
repository's Git hooks, as your own `git merge` would. Skip hooks skips only
pre-merge-commit and commit-msg.

## Reporting a problem

Email [snehithn5@gmail.com](mailto:snehithn5@gmail.com). Include Noon/macOS/provider versions, the action
you took, the observed result and a small reproduction in a disposable project.
Attach Noon's log (Help → Troubleshooting → Reveal Logs shows `runtime.log` and the previous
`runtime.log.1` in Finder; it records task starts, ends and failures, never
instructions or terminal output) and, if Noon quit unexpectedly, the newest
crash report named `Noon…` or `atlas-runtime…` from
`~/Library/Logs/DiagnosticReports`. Share only relevant excerpts of terminal
output; inspect them, the log and crash reports for sensitive information
such as file paths before sharing. Describe UI click/trackpad/layout problems so they
can be reproduced manually.

## Terms

Noon is free and open source under the [Apache License 2.0](../LICENSE):
copyright © 2026 Snehith Nayak. It grants no right to the Noon name or logo
as trademarks, so a changed copy you share needs its own. It is provided "as
is", without warranty of any kind, and its author isn't liable for any
damage or loss of data or code from using it. The agents you run have their
own terms; you're responsible for what you let them do and for the changes
you merge.
