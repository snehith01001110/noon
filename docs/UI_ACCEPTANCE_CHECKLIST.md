# UI acceptance checklist

These are the visual checks that agents can't run here (screenshots and app
automation are denied), grouped by flow. A pass is about 30–40 minutes.
Report anything that looks wrong; agents fix it and run the code checks, and
you recheck. Tick items off here, or tell an agent which ones passed.

**Setup:**
- **App:** a private Debug build. In Xcode, run **atlas → My Mac**; it builds
  this checkout into `build/XcodePlay`.
- **Disposable repositories:**
  - `build/ReleaseAcceptance/claude-demo` and `codex-demo`, for tasks and
    merges;
  - `build/R1ManualFixtures/atlas-cleanup-demo`, for cleanup.
- **Large repository:** cal.com or another one with many thousands of files,
  for the large-repository checks.
- **Older macOS:** a second Apple Silicon Mac on the latest macOS 14.x or
  15.x, for "Older macOS" below. Copy a Developer ID Release build to it (a
  candidate; Sparkle doesn't load in an ad hoc copy). An unnotarized one opens
  with right-click → Open.

## First run and identity

- [ ] **FD3: a folder without Git** (on a scratch folder copied from a real
  project; Add Project, ⌘O): the panel reads "Add a project to Noon" /
  "Choose the folder that holds your code."; the first screen's step 2 reads
  "Add a project".
  - A copy with `node_modules`: "Set up version control for “…”", the
    paragraph about a hidden `.git` folder, "N files, size", and
    "Leave out of version control:" with `node_modules` checked (and
    `.DS_Store` files if any). Set Up and Add shows the step ("Recording N
    files…") and a moving bar, then the project is added and selected;
    `.gitignore` lists `/node_modules/` and `git log` shows "Initial commit".
  - The same without `node_modules`: no checkboxes, no `.gitignore` written.
  - A folder holding other repositories: an amber line names them and says their
    files won't be in tasks' workspaces; one with no commit checked out has its own line.
  - Only if `git config user.email` prints nothing on this Mac (skip
    otherwise): the name and email fields show, the name prefilled; Set Up
    and Add stays off until both are filled, and they land in the folder's
    `.git/config`, not `~/.gitconfig`.
  - A repository with no commits (`git init` in a copy): "This repository
    has no commits yet…", no checkboxes, the hooks note; the first commit is
    made.
  - Cancel mid-way on a large copy (thousands of files): Cancel while
    "Recording…" leaves no `.git` and no `.gitignore`; the folder's files are
    as they were. Once "Finishing the first commit…" shows, Cancel is off.
  - Choosing a subfolder of a repository adds the repository, with "Added
    <path>, which holds that folder."
  - Choosing Desktop (or Documents, Downloads, the home folder) is refused
    with "…Choose the folder that holds your code."
  - A copy inside iCloud Drive or Dropbox: one amber line, "This folder is
    synced by iCloud Drive…"; it can still be set up.
  - Every sentence above is readable in the sheet; failures are red, the
    warnings amber; nothing says "runtime", "unborn" or "worktree".
- [ ] **Noon's look (noonlight theme and logo):** visual check pending.
  - The Dock, About, the update dialog and a Finder window show the arch and
    sun, and at small sizes it still reads as an n with a sun.
  - The window is a warm near-black with cream text, with no blue-grey left:
    sidebar, toolbar, map, sheets and popovers.
  - New Task, Merge, Commit and the composer's send button are amber with dark
    text, in an inactive window too. New Task doesn't sit in a glass pill.
  - The sidebar's Projects | Tasks | Explorer and a diff tab's Unified | Split
    show dark text on amber, keep working by keyboard, and icons appear on a
    narrow sidebar. With VoiceOver on, each tab is read by its own name.
  - A working agent reads aqua and one waiting for you reads amber, side by side.
  - UI3: a selected task, system or file in a list is a neutral fill, never
    amber, beside a waiting one's amber dot or hand; on the map the selected
    card, frame or tile keeps its amber outline. Errors (a refused push, a
    failed merge, a file that can't be read) are red; warnings stay amber.
    Every link (Show git output, Open, Reveal, "+N more", a commit's
    parents) is aqua, and with Full Keyboard Access each takes a focus ring. A
    failed push reads red both in the merge offer and in Repository; a
    failed map read is red, "Not mapped yet" amber. Agents 4 and 5 are blue
    and violet. Empty views ("No file open") show a grey icon.
  - A terminal, an editor tab and a diff use the theme's colours; the caret is
    amber, the letter under a block caret is readable, and selected text is
    readable in both.
  - Grey text from Claude Code and Codex is readable in the terminal.
  - Alerts: if the default button uses Noon's darker amber, its white label
    is readable.
- [ ] **Your own theme (TH1, pending):** with an agent working, a file with
  unsaved text open and words in the composer, Settings → Appearance → Add
  Theme… and choose a Zed theme (`~/.config/zed/themes/Moonlander.json`).
  - The whole window changes at once: toolbar, sidebar, map, editor, diffs,
    Changes, the terminal and Help. Nothing keeps an old colour.
  - The agent keeps working, its terminal keeps its text and size, and the
    unsaved text, the composer's words and the map's place are still there.
  - Settings stays on Appearance. Switching to Noonlight and back works, and
    the theme is still there after a relaunch, from the first frame.
  - Remove goes back to Noonlight. A light theme's file, or one that isn't a
    theme, says so in red and changes nothing.
  - With New Task open, the theme can't be changed and Settings says why.
- [ ] **Controls where they are drawn (UI4):** the toolbar reads "Attention
  (2)" with two tasks waiting, and "Reconnect" (then "Reconnecting…") when
  the task service is lost. Clicking where an inactive tab's × would be
  selects the tab only once the pointer shows the ×; Tab never lands on a
  hidden × or the map header's hidden ⓘ. Click a system on the map, press
  Escape: the details hide (no beep); in Focus Map, Escape hides them and
  leaves Focus Map, and with no details showing it neither leaves Focus Map
  nor changes the panes; Escape in the Tasks search field never hides
  them. VoiceOver doesn't read a hidden × or ⓘ. Follow and Fit take clicks across their whole box. On
  an unseen finished task, hovering its row shows its amber dot beside
  Locate and Remove, not under Remove. The ⋯ menu and the Tasks list's +
  have tooltips.
- [ ] **A small window (UI6), at 1120 × 720:** a running task's
  terminal under 80 columns shows "N columns: agents draw for 80. Focus
  Details (⌘⇧Return) for a wider terminal." under it, gone in Focus
  Details or once the pane is wide enough. New Task with Systems open
  keeps its buttons on screen and scrolls its fields (short, it has no
  scroll bar and no empty space). Tasks, Projects and Explorer have one
  header style at one height, and Drafts shows a count like Running and
  Recent. A focus group's activity badge with several agents sits inside
  the group's top-right corner. A hub system's details list 50
  connections, paths or evidence items, then "Show all N".
- [ ] **A pan redraws the map only (UI7):** with several agents
  working, a two-finger pan and a pinch on the whole map stay smooth, the
  Tasks list and the inspector don't flicker or lag while you pan, and the
  camera you leave is the one Noon reopens with. Reset Layout right after
  a pan resets the map (the pan isn't written back).
- [ ] **A glide costs what is on screen (UI8):** Fit, a drill and Back
  glide smoothly on a large repository (cal.com); frame and group titles,
  file names and connection labels step out during the glide and are back
  the moment it ends; hovering systems and connections answers at once on
  a large systems map; selecting a file on the whole map outlines its
  tile at once.
- [ ] **Many agents (UI9):** a working agent's token has a halo (a mark)
  or soft ring (a tag) in its colour (no blurred glow) and its pulse, passing
  under its neighbours' tokens, with Reduce Motion on
  and off; in All projects, with an agent's hover card open, a relayout of
  another project (Refresh Map, or a project's whole map arriving) moves
  the token without closing the card or dropping a trail.
- [ ] **Agents' tokens at any zoom:** with three agents working (one
  waiting for an answer), zoom from half of Fit to the closest zoom, on the
  whole map and inside a system: a token never grows past a 22 pt tag or
  shrinks under its 16 pt mark; names show only where they are readable and
  never at a giant size; on a file's tile the mark sits on the tile's middle
  and stays there as you zoom, and on small tiles it doesn't take the
  neighbouring tiles' clicks (it may cover them); the waiting
  agent's mark carries an amber badge at every zoom; a working mark has a
  halo of its colour and a ring that leaves its edge every 1.5 s (November
  20: plainly unlike an idle mark at a glance, on its own lit tiles too),
  a selected one is circled; through a zoom glide a token keeps its
  size; clicking, resting on and dragging a mark or tag still open its task,
  show its card and pan the map. Say whether they look right
  (`scripts/render_screens.sh --only map-tokens` draws them off screen).
- [ ] **Agent attention, Subtle, Bold and Loud (November 20):** Settings →
  Notifications → Agent attention. Subtle looks as before. Bold: a working
  token's halo and ring are wider; when an agent finishes (or waits for you,
  or fails) its Tasks row is lit in its colour, outlined, until you open the
  task. Loud: a working token is a huge disc of its colour beating with its
  ring, other agents' tokens still drawn over it and clickable; a finished
  agent's row flashes in its colour until opened; with Reduce Motion both are
  still. Say at a glance which agent works and which is done, with three or
  four agents; whether Loud is loud enough or too much; and whether the
  names (Subtle, Bold, Loud) fit. `scripts/render_screens.sh --only
  attention-levels` draws the three side by side.
- [ ] **The map's reads under load (UI10):** with several tasks working
  on large workspaces, zoom into a few frames of the whole map and pan to
  neighbours (MZ8: file lines are a pointed or selected file's own; a failed
  read of them comes back by itself while the file is still pointed at).
- [ ] **Room between systems (UI11a):** on a large repository's whole
  map at fit (cal.com, excalidraw), systems and groups have visible gaps
  between them rather than reading as one block, and systems joined by a
  thick bundle sit near each other (above or below as well as beside).
  Refresh Map keeps them where they were.
- [ ] **Routed connections (UI11b):** on a large whole map at fit, the
  lines between systems run in the gaps between them, turning at right
  angles, never over another system's tiles; lines that go the same way
  merge into one; a selected system's lines light along their whole
  route. Right after a project's map is made, its lines may show
  straight for a moment, then take their routes.
  Zoomed in until file lines show (UI11c), a line between two systems'
  files runs from its tile to the system's edge, along the same route,
  then to the other tile; lines inside one system are as before.
- [ ] **Review leftovers (FB1):** hovering an unseen finished task's row
  shows its amber dot beside Locate and Remove without the row's right
  column growing, and the dot has its tooltip; the toolbar's Attention
  button keeps its width as the count goes from 9 to 10; View → Map
  Coverage opens the coverage popover from the keyboard; a hub system's
  "Show all" stays open while the map republishes; counts of one read
  "1 file", "1 connection", "1 item".
- [ ] **With a fresh data folder (no projects):**
  - the welcome shows three steps;
  - Rescan works;
  - Add Project… is enabled once connected.
- [ ] **The app icon** in the Dock and Finder; **About Noon** shows
  "Copyright © 2026 Snehith Nayak. Licensed under the Apache License 2.0."
- [ ] **Help menu:** Noon Help, What the Map Understands, Reveal Logs and
  Third-Party Notices each open. Third-Party Notices lists Sparkle.
- [ ] **Check for Updates…** (the Noon menu, right after About Noon):
  - in the private Debug build (Xcode Play) it is disabled and nothing checks;
  - in a Developer ID candidate with Noon's real signing key, once a newer
    signed release and its `appcast.xml` are published, it shows the new
    version and its notes; with none, "You're up to date";
  - with a task running, Install and Relaunch asks Keep Noon Running / Stop
    Tasks and Quit. Keep Noon Running leaves the task running and the old
    version open (the update installs at the next quit, which asks again);
    Stop Tasks and Quit installs, reopens the new version, and Resume
    continues the task;
  - a second launch doesn't ask permission to check (checks are on daily).
- [ ] **Tasks welcome:** with a project and no tasks, the text says a task's
  workspace is a fresh checkout without uncommitted edits or ignored files,
  and fits the sidebar at its default and narrowest widths.
- [ ] **The Agents list (November 20, pending):** the sidebar's tab reads
  "Agents N" and its search "Search agents"; each row has room around it: the
  name (up to two lines), what it is doing, then the agent and project on the
  left and its Git work on the right (+added −removed in green and red, files,
  ↑ commits ahead and ↓ behind its branch); pointing at the figures says them
  in a sentence. No text is cut at the default sidebar; at the narrowest the
  file count goes first, then the figures move under the agent. A line about
  another task's overlap wraps instead of being cut. "Noon told it N×" is gone
  from the row (its sentence is in the row's tooltip). Say if the row should be
  smaller, or a figure should go or come back.
- [ ] **One name for a task and its agent (November 19, pending):** no row,
  token, card, header, list or notification says "Agent N" or shows a number;
  the name is the title the agent gives its conversation (the instruction's
  first line until then); Rename… (row menu, actions menu, a token's menu,
  a click on the name in the task's header) changes it everywhere, and empty
  goes back; there is no Rename Agent…; the task's header shows the name
  once, its instructions in the tooltip; an agent you had renamed before
  keeps that name as its task's; a notification's title is "Agent needs
  approval" over the name and project; with two tasks on one project, the
  other agent is told about “<name>” (Claude Code), never "Agent 2".
- [ ] **Full screen beside the camera (November 19):** with Settings →
  Appearance → "Use the area beside the camera in full screen" on, on the
  built-in display, the green button, View → Enter Full Screen and ⌃⌘F
  each fill the whole display: the toolbar sits in the strip beside the
  notch, no button hidden behind it, no black bar. The menu bar and Dock
  appear when the pointer reaches them; the menu reads Exit Full Screen and
  each of the three brings the window back where it was. Moving the window
  to the external display, closing it, or quitting also ends it (the next
  launch opens at the window's own size). On the external display, and
  with the switch off, full screen is macOS's own (its own Space).

## Agents and starting tasks

- [ ] **The composer's agent menu** lists Claude Code and Codex. Send with
  each (installed: Claude Code 2.1.299, Codex 0.162.1).
- [ ] **Missing agent:** temporarily rename `claude`, then click Rescan. The
  problem line names it, and Rescan clears it once it's restored.
- [ ] **Composer keys:**
  - Return sends;
  - Shift-Return makes a new line;
  - Tab moves focus out of the box.
- [ ] **Text is kept:** type in the composer, switch the navigator to
  Projects and back. The text is still there.
- [ ] **More Options… → Run** starts the task and clears the composer.
- [ ] **Long instructions:** paste a multi-line brief or error log of a few
  KB and send it. The Tasks row, the task's header and Stop's alert show its
  first line; the agent receives all of it. Paste more than 32 KB: a plain
  message appears under the composer, Send stays off and the text is kept.
- [ ] **Attachments (AT3):** in the New Task box, press ⌘V with a screenshot
  copied, drop a file from Finder and a picture from a browser, and pick two
  files with the paperclip. Each shows as a chip with × over the text; the
  card's border lights up while something is dragged over it; a copied
  spreadsheet cell still pastes as text. More Options… shows the same chips,
  with Save Draft and Other Command… off. Send: the button shows progress, the
  text and chips clear when the task starts, and the agent can describe the
  picture. The task's status bar lists the files under its paperclip. Drop a
  folder: a plain message, and Send stays off until it is dismissed. Repeat
  with a large file on an SSH host, stop the upload with a click, and send
  again. With VoiceOver, each chip reads its name and size.
- [ ] **Files for a running task (AT4):** on a Claude Code and a Codex task's
  terminal, press ⌘V with a screenshot copied, then drop two files from
  Finder and a picture from a browser. A line at the terminal's foot says they
  are being added; each picture shows as an image in the agent's input, each
  other file as its path, and nothing is sent until you press Return. ⌘V with
  text copied pastes the text as before. Drop a folder: a plain message. While
  the agent asks for approval, a dropped file is saved and the message says
  why it wasn't pasted. Repeat on an SSH host. In Noon's own terminal on this
  Mac, a dropped file's path is typed, spaces escaped; on a host, a message
  says files can't be dropped there.
- [ ] **New Task:** Return and Run behave the same; the agent picker works.
- [ ] **Model and mode (PL5):** in New Task choose Model opus and Mode Plan
  first, run a Claude Code task: its terminal shows plan mode and the model.
  Start another task in the project: the same choices are remembered. Set
  Mode in the composer's agent menu. A Codex task with Ask before edits asks
  before its first edit. Choose a specific Codex model in the composer's agent
  menu and in New Task, and check the terminal shows the chosen model. Close
  and reopen New Task to check the project remembers it. Choose Other… in
  New Task to enter a model ID by hand and Agent’s default to clear it.
  Other options `--plugin-dir /x` is refused with a
  plain line. **Effort (EF1):** set Effort high in New Task and xhigh in the
  composer's agent menu: Claude Code's terminal shows that effort, and a
  Codex task's status line shows its reasoning level; Effort plus
  `--effort low` in Other options is refused with a plain line; Resume keeps
  the task's effort. The composer's agent button reads "Claude Code · opus ·
  high" for those choices and only the agent's name for defaults. **From the
  terminal:** in a running Claude Code task type `/model sonnet`, then
  `/effort max` and a prompt; when the reply ends the button reads
  "… · sonnet · max". In a Codex task, `/model` to another model and effort:
  the button follows after the next reply. A pick in the menu afterwards
  wins. Other Command… opens the launch sheet with the instructions.
  There's no "Target areas" picker.
- [ ] **Areas chosen for earlier tasks (#52, pending):** a task started with
  "Requested areas" still shows them behind the scope icon in its status bar,
  and one the map no longer has reads "not on the map now". New Task offers
  the map's systems.
- [ ] **Skills in the task box (SK3):** in a project with a committed
  `.claude/skills/<name>/SKILL.md`, type `/` in the composer with Claude Code:
  the project's and your own skills are listed above the field (the render:
  `build/SK3/screens/skill-suggestions.png`). Up/Down move, Return and Tab
  use one (`/name ` with a space), Escape closes the list (in New Task it
  doesn't close the sheet; a second Escape behaves as before), Undo takes a
  used suggestion back. `/tmp/x` and text pasted with `/` or `$` open no list;
  Return on a fully typed name sends. With Codex, `$` and a letter lists
  `.agents/skills`. VoiceOver announces the list and the chosen row. The task
  runs the skill.
- [ ] **Trust once per project (PL4):** in a project where you've never run
  Claude Code, start a Claude Code task: it asks once whether to trust the
  project; answer yes. A second task starts without asking. The same with
  Codex (which may also ask once to review Noon's hooks).
- [ ] **Setup for new tasks (PL3):** in a project with an ignored `.env` and a
  lock file, select the project, … → Setup for New Tasks…: it suggests `.env` ticked,
  `node_modules/` unticked and the install command. Save; start a task: its
  terminal says what was brought along, shows the command's output, then the
  agent starts; the row reads "Setting up" meanwhile. Make the command fail
  (`exit 1`): the task shows Run Again and Start the Agent Anyway, and each
  does what it says. Stop during a long command: nothing it started keeps
  running.
- [ ] **A start says what it waits for (PL1):** start a task on a large
  repository: its row and terminal read "Checking out", then "Starting Claude
  Code". Start four at once: the later ones read "Waiting for another task's
  workspace" until their turn. Save Performance Report…: its text lists
  "Task starts", each with its phases and "from Return: row …, terminal …".

## Working with a task

- [ ] **Text size:** ⌘= / ⌘+ and ⌘− with a terminal and a diff open.
  - The size is kept after a relaunch.
  - No stray cursor appears in an agent terminal.
- [ ] **Smoothness:** while a task runs, the window stays smooth while
  typing.
- [ ] **Stop Task…** asks first.
- [ ] **The window, edge to edge (PL18b):** a task's header shows its
  agent's colour only as a thin top edge (no wash under it); the details
  pane's blocks (a system's agents, its evidence and languages) are
  sections with a hairline, not cards, and a
  click anywhere on an agent's row there selects it.
  - System Settings → Accessibility → Display → **Increase Contrast** on,
    with Noon open: hairlines, secondary text and the selected row get
    visibly stronger at once (the renders only force it; the live switch is
    unchecked by agents). Off again restores them.
  - **Reduce Transparency** on: a token's name and its count, the agent badge,
    the map's header chips and the backed labels on the whole map are solid,
    the map no longer showing through them.
- [ ] **Removing tasks:** removing a finished, unmerged task asks first;
  removing a merged one doesn't.
- [ ] **Long output:** a long-running agent's terminal scrolls back through
  its output, up to 5,000 lines.
- [ ] **Smooth scrolling:** two-finger trackpad scrolling through a long
  terminal moves with your fingers (no row-by-row jumps), including momentum
  and fast flicks; text stays crisp and lines entering at the bottom draw
  fully. Clicking or selecting text after a partial scroll picks the line under
  the pointer. "Latest" and a mouse wheel still land on whole lines; full-screen
  apps (vim, less) scroll as before.

## Terminal, Tasks and composer

- [ ] **Resume after Noon closes:** with a Claude Code task and a Codex task
  running, quit Noon (or stop it in Xcode) and open it again:
  - each task's terminal is dimmed under a card, "… isn't running", that says it
    stopped when Noon closed, with a large **Resume Agent**; clicking, scrolling
    or selecting beside the card does nothing to the terminal;
  - its Changes tab keeps a bar with **Resume** above the changes, still usable;
  - a click reads "Resuming…", then the card goes; a running task has no card,
    also when switching between a running and an ended one;
  - Resume brings back the agent's conversation under a "Resumed" line, the
    cursor is in the terminal, typing works and the agent redraws when the
    panel is resized;
  - Task actions → Resume Agent does the same for a stopped task;
  - tasks that read "Launch failed" after an earlier version closed have the card
    too once this version opens, and Resume continues their conversations.
- [ ] **The terminal on SwiftTerm 1.21.0 (DP1),** on the Mac and, built again, on the
  iPhone: in Claude Code, Codex and a shell, output, colours, emoji and box drawing look
  as before; scrolling, selecting, copying and ⌘-click on a web link work. At a shell,
  Option-Left/Right move by a word, Page Up/Down scroll the history (with Shift too) and
  the number pad types digits. In vim or less, Page Up/Down and Shift with the arrows
  reach the program.
- [ ] **⌘-click a file an agent names (TL3):** in a Claude Code and a Codex task, hold
  ⌘ over a path the agent printed, and click:
  - a file of the task's, with a line (`src/a.ts:42`): its tab opens at that line;
  - a full path in the project's own folder, also under an ignored `build/`; one in
    `~/.claude`, which says "Outside your projects. Read-only." and can't be typed in;
  - a path with a space in it, and one the agent broke over two lines: ⌘ underlines
    all of it, and it opens;
  - a path that doesn't exist: a note at the terminal's foot says "No file at …" and
    goes after five seconds; a folder shows in the Explorer;
  - a click without ⌘ still goes to the agent or selects text; a web address still
    opens the browser;
  - in the terminal panel after `cd` to a subfolder, a path relative to it opens; on
    an SSH host, the host's file does.
- [ ] **Several agents at once:** run three or four Claude Code and Codex
  tasks on different projects. While they all stream output, type in each
  terminal: keystrokes appear at once, and the rest of the app stays smooth.
- [ ] **A new task says it is starting:** right after sending, the terminal
  shows "Setting up the workspace…" then "Starting Claude Code…" (or Codex)
  until the agent prints; clicks and typing pass through.
- [ ] **Background subagents:** ask a Claude Code task to start a subagent in the background and reply at once
  (for example "use a background agent to read the README, then tell me
  what it says; don't wait for it"):
  - after Claude's first reply the row still shows Working (breathing bar),
    with no amber dot, bell count or notification;
  - when the subagent ends and Claude reports, the task shows "Response
    finished" once, with one notification;
  - a background shell such as a dev server doesn't keep it Working (see the
    next item).
- [ ] **Commands left running:** ask a Claude Code task, then a Codex task,
  to start a slow command in the background and reply at once (for example
  "run `sleep 60` in the background and tell me when it's done"):
  - after the reply the row says "Running in background" with a breathing
    bar, and there is no amber dot, bell count or notification;
  - when the command ends the task shows "Response finished" once, with one
    notification (Claude first reports on the command);
  - a task whose agent starts an MCP server or other helper but leaves no
    command running shows "Response finished" as before;
  - with a dev server left running ("start the dev server in the
    background"), the first reply shows "Running in background"; after you
    send another prompt, its reply shows "Response finished" with a
    notification while the server keeps running.
- [ ] **Native macOS notifications (NT1):**
  - allow Noon notifications from Settings or the first new event; with Noon in
    the background, an agent finishing, needing input/approval or reporting an
    error produces one macOS alert with its agent and project names;
  - **Shorter alerts (NT2):** a banner reads "Agent needs approval" over one
    line, "<task title, about 60 characters at most> — <project>" (an error
    reads "hit an error"); no "Open the task terminal…" sentence, and a long
    instruction doesn't fill the banner;
  - a repeated poll produces no extra alert; starting another turn clears the
    old alert and finishing that turn produces a new one; Stop is silent;
  - clicking the alert opens the matching task's terminal even with Noon's
    window closed or Focus Map selected, without stopping another task;
  - deny permission: no repeated prompt, Settings explains how to allow it;
    category switches and sounds work, and enabling never replays old events;
  - reopen Noon: no old completion/error alerts are replayed. Test on macOS 14
    or 15 as well as the development Mac. Visual/hands-on acceptance pending.
- [ ] **Notifications clear when opened:**
  - when two agents finish, both show an amber dot in Tasks, the bell counts
    two and the Dock icon shows 2;
  - click the first task: its amber dot, its map mark and one count disappear at once;
  - an agent waiting for approval keeps "Needs approval" and its raised hand
    after it is opened, and stays in the bell's list until answered: with a number,
    Return or Esc in its terminal (PN3), at once, also while the approved command runs;
  - with Noon in the background, a finishing agent adds to the Dock badge.
- [ ] **Resizing is smooth:**
  - drag the divider between the map and the terminal slowly and quickly: no
    jitter, a "cols × rows" badge while dragging, and the terminal text
    reflows once when you stop;
  - Claude Code's screen redraws cleanly, without duplicated lines;
  - the same while resizing the window and the left divider;
  - double-click a divider to restore its width.
- [ ] **Dragging a divider moves only the panes (SP3, pending):**
  - drag each divider back and forth for about 5 s, quickly: the panes follow
    the pointer without stutter, and the toolbar and menus don't flicker;
  - with the map zoomed in on a system, drag the map's dividers: the map holds
    still (the edge nearest the divider is clipped or shows background), then
    lays out once when you stop, keeping what you were looking at;
  - start a zoom (open a system) and drag a divider at once: the zoom finishes;
  - release a drag outside the window: the width stays and is still there
    after relaunch;
  - click and drag each side divider with the mouse: it stays a plain hairline,
    during and after;
  - with Keyboard navigation on, Tab to a divider (it turns amber) and use
    Left/Right; double-click it, and with VoiceOver use its adjust actions: each
    changes the width as before;
  - Focus Map, Focus Details and Restore Workspace: panes switch at once, with
    no animation and no flash;
  - in the performance report, `body.ContentView` during the drag gesture is 0.
- [ ] **Rows that say what a task is (PL7, pending):**
  - sections Needs you, Working, Finished and Merged with counts; Merged is
    folded until clicked and opens while searching; a working task moving to
    Needs you (an approval) and back keeps its place within each section;
  - each row's first line is its name, with no number (the agent's colour is
    the row's left edge): a Claude Code task takes the title Claude gives its conversation within a
    few seconds, a Codex task about 5 s in; until then the instruction's first
    line; a long title wraps to two lines and ends in "…", the full title in
    the tooltip;
  - the second line: "Waiting for you", "Needs approval", what it last did
    while working, "Finished 4 min ago · 6 files" once ended (the time
    advances every 30 s);
  - **Rename…** from the row's context menu and the task's actions menu:
    the new name shows on the row, the map's agent card and the Attention
    list; an empty name goes back to the agent's title; search finds the
    renamed task by its new name and by its instruction;
  - a notification's line under its title starts with the task's title;
    Settings → Notifications → "Show task names" off leaves what happened
    and the project;
  - with VoiceOver, a row reads its name first, and Rename is among its
    actions.
- [ ] **The Tasks list redraws only what changed (SP4a, pending):**
  - with several tasks, two working: each row's status, activity line, Changes
    count, coordination line and the amber dot update as before; selecting a
    task highlights it at once; hover shows Locate and Remove; the context menu
    and VoiceOver's actions work;
  - Next Task / Previous Task (⌥⌘↓ / ⌥⌘↑) follow the list's order; the search
    field filters by prompt, project and agent name, "No matching tasks." when
    none match;
  - scroll a long list: rows scrolled into view show current counts within
    about 15 s (tasks off screen have their Changes read every 15 s; the
    selected one every 3 s);
  - in the performance report, idle with several tasks, `body.AgentTaskRow`
    grows by about the rows whose task changed, not every row per tick.
- [ ] **The window stops redrawing on every tick (SP4b, pending):**
  - with ten tasks (some working) everything still updates as before: the
    Tasks list's waiting tasks, the Explorer's Changes letters and listings,
    the Projects list's map status and systems, the selected task's Changes,
    Activity and Coordination, the map (tokens, tiles, status line), the
    inspectors (project, system, file), Go to File (⌘P), Back, Fit and
    Open Selected System in the menus, File → New Task enabled once a project
    exists, the Agents tab's running count;
  - the Rename dialog, Merge and its result, Workspace Cleanup, Remove
    All Noon Data and New Task (with its system picker) work as before;
  - in the performance report, the routine's idle minute with ten tasks:
    `body.ContentView` ≤ 2, `publish.AtlasStore.*` ≤ 70 (sub-models now count
    as `publish.<Model>`).
- [ ] **Switching tasks shows the terminal at once (SP5, pending):**
  - clicking between three working tasks shows each terminal's text with
    no blank or flashing frame, at the pane's size (also right after a
    divider drag or while resizing the window);
  - typing in a terminal, then switching with the keyboard, keeps typing in
    the newly shown terminal; the "N columns" hint follows the terminal;
  - a popover (Activity, Coordination) or a pending Discard…/Merge…
    confirmation never carries over to another task; Changes shows the
    task's last list and diff at once, then refreshes;
  - VoiceOver reads the shown task's terminal after a switch;
  - in the performance report, the routine's ten switches:
    `terminal.switch.drawn` ≤ 50 ms and `terminal.switch.blank_draws` 0.
- [ ] **Launch shows projects and tasks at once (SP6, pending):**
  - with ten tasks kept, two relaunches with recording on: the projects and
    tasks are on screen within about a second, and the selected task's
    terminal shows its earlier output within about 1.5 s; in the report,
    `launch.first_snapshot_ms` ≤ 1,000 and `launch.terminal_drawn_ms`
    ≤ 1,500;
  - with a slow `.zshrc` (add `sleep 4` for the test, then remove it): the
    window and tasks appear at once; New Task says "Noon is still looking
    for Claude Code…" for an agent not yet found, and an agent installed only
    on the profile's PATH appears a few seconds later without Rescan;
  - after Force Quit of the task service (Activity Monitor, `atlas-runtime`)
    and Reconnect, Noon opens as before (that start runs the full database
    check: `runtime.log`'s `started in` line says `"check":"full"`).
- [ ] **The pulses share one clock (SP7, pending):**
  - a working agent's dot, its token's outline and its Tasks row's bar pulse
    as before (same speed, size and fade), now in step with every other
    working agent; a task that starts working mid-pulse joins the beat;
  - with Reduce Motion on (System Settings → Accessibility → Display) the
    dot and outline are still rings and the bar steady, as before; an agent
    moving on the map still leaves a trail that goes after about a second;
  - an agent's trail shows, then fades over about a second, as before;
  - "working outside its workspace" on a row still ends on time (≤ 30 s);
  - with agents working, hide Noon behind another full window or minimize
    it: Activity Monitor's CPU for Noon drops to idle; in a performance
    report with no agent working, `pulse.clock.frames` stays 0.
- [ ] **The terminal panel:**
  - the header reads agent, status pill, task; Terminal and Changes (with its
    count) switch with clicks and ⌘1/⌘2;
  - the banner shows while an agent waits, and Show Changes shows on a
    stopped task with changes;
  - the header shows a bar and a fading wash in the agent's color;
  - the status bar's branch, eye, clock, folder and text-size controls work;
  - the terminal has no focus outline; scrolling up shows "Latest", which
    returns to the end;
  - the toolbar has no Find in Workspace bar (Edit → Find and ⌘F remain).
- [ ] **One agent list:**
  - rows read agent, task, activity (while working) or state, then project ·
    agent · files changed, with no first-message line and no shared-file
    notice;
  - each row has a 3 pt bar down its left edge in the agent's color (dashed
    for the hollow colors) and a faint wash; a working agent's bar breathes,
    and it never looks like the amber new-attention dot;
  - running rows keep their order as states change;
  - hover shows Locate and Remove; Locate opens the agent's project if
    needed and centers its token;
  - the Projects/Tasks control says "Tasks 2" while two agents run;
  - the map has no roster at the bottom left.
- [ ] **The composer:**
  - the field grows as you type several lines and scrolls after about eight;
    deleting back past a line break shrinks it by that line with no jump of
    the text or the Tasks list, and no empty line left behind for a moment
    (also with System Settings → Appearance → Show scroll bars: Always);
  - it is a card like the task rows (the panel fill, 13 pt text lined up with
    the chips); a long placeholder ends in "…" inside the box; the agent chip
    sits beside the project chip, and a long project name truncates at the
    narrowest sidebar instead of widening the row;
  - the project and agent chips open their menus; the send button is amber
    only when the task can start;
  - Return sends, Shift-Return adds a line, and IME composition never sends;
  - with no tasks, the three ideas fill the composer without starting
    anything.
- [ ] **Working pulse:**
  - a working agent's dot softly pulses on the map and in the task header, a
    map token also glows, and its bar in Tasks breathes; all stop when the
    agent finishes or waits;
  - with Reduce Motion on, a still ring shows instead.
- [ ] **Next and Previous Task:** ⌥⌘↓ and ⌥⌘↑ step through the Tasks list.

- [ ] **Side-panel dividers (pending):** drag and click both: no amber during or
  after. With Keyboard navigation on, Tab to one: amber, and Left/Right resize
  (clicking it first doesn't allow that). The terminal panel's divider still
  turns amber while dragged.
- [ ] **No menu bar icon (pending):** none in the menu bar. Close the window and
  click the Dock icon (it comes back), minimize it and click the Dock icon, and
  Window → Noon.
- [ ] **Projects shown or hidden (pending):** hide and show a project with its
  row's eye and from the toolbar's map menu: a hidden row is plainly faded, its
  eye struck through.
- [ ] **Settings, and words (pending):** open Noon → Settings… (four tabs) and
  look over the main window, sheets and messages for anything too terse or
  missing. With Settings open, ⌘+ and ⌘− move the code font size's stepper too.
- [ ] **Rows, sheets and tabs (PL18–PL20, pending):** flat tabs with a thin amber
  line under the current one; one row look in every list (height, selection,
  hover, monospaced counts); sheets with buttons at the bottom right and one
  amber primary per group. With Full Keyboard Access on, Tab reaches the sheets'
  buttons. Before and after pictures: `build/PL18/` and `build/PL19/` of the main
  checkout.
- [ ] **Typing in a local task (pending):** it feels instant.

## Changes and merging

- [ ] **Merges and updates told to running agents (PA1–PA3, PA7, pending):**
  with two tasks on one project, merge one while the other runs: the other's
  terminal shows, at its next step, "“…” was merged into main. It changed …"
  with the `git diff HEAD...main -- <file>` command, once. Update that task
  from 'main' ("Update from 'main'", whose help now says when it suits a
  task): its agent is told which files arrived, once. Where a forecast is
  clean, the words read "no text conflicts" (rows, popover, Changes' "Merges
  into 'main' with no text conflicts."), and nothing reads "merges cleanly".
- [ ] **Questions asked mid-operation are sheets (OG5, pending):** with an
  agent working on the map, remove a finished task (and a project with
  merged workspaces): "Remove this task?" (and the cleanup question) drop
  down from the window as a sheet; the tokens keep moving behind it while
  you read; its buttons, the checkbox and Escape work, Full Keyboard Access
  reaches them; `Logs/runtime.log` gains no "main thread stalled" line.
  Also Help → Save Diagnostics… failing, the crash report offer at launch,
  and Confirm Project Folder: each a sheet.
- [ ] **Merged in a terminal (OG1, pending):** with two tasks on one project,
  commit one and run `git merge --ff-only atlas/<its id>` in the project's
  folder: within a few seconds its row reads "Merged into main", the other
  task's terminal shows "“…” was merged into main. It changed …" at its next
  step, once, and a task set to start after it starts.
- [ ] **Your own commits on main (MG7, pending):** with a task running, commit
  something yourself in the project's folder (or pull): at its next step the
  task's terminal shows "main gained 1 commit", once, naming the files of its
  own that changed.
- [ ] **Running now in New Task (PA4, pending):** with tasks running in a
  project, open New Task and choose it: under Project, "Running now" lists up
  to three (name, agent, files changed, where it works; "and N more running");
  pick Systems a running task is changing and each is named in amber ("Runtime:
  “…” is changing it"), as is a most imported file a task is changing. Nothing
  shows with no task running, and a start is never refused.
- [ ] **Start a task after another is merged (PA5, pending):** in New Task,
  with a task running, choose Start: "After … is merged" and run: the task
  appears under "Waiting" ("Waiting for “…” to be merged", Start Now, Cancel).
  Merge the awaited task: the waiting one starts by itself on the merged
  result. Stop the awaited task unmerged instead: the row says so and waits;
  Start Now and Cancel work at any time.
- [ ] **Merge finished work first (PA6, pending):** let one task's agent finish
  (in review) while another task changes or imports a file it changed: the
  finished task's row reads "A running task changes or uses files this
  changed. Merge it first." (or "N running tasks …"), and its coordination
  popover leads with the same line in amber; it goes away once merged.

- [ ] **Feedback and crash reports (PL23, pending):** Help → Send Feedback…
  (what happened, an optional reply address, Attach diagnostics with Show What's
  in It) writes an email to snehithn5@gmail.com in Mail with the zip
  attached, and nothing is sent until you send it there; after Noon or its
  background service quits unexpectedly, the next opening offers Send… / Don't
  Send / Show Report; Help → Report an Issue opens the public tracker with the
  versions filled in.
- [ ] **The map survives an update (PL26, pending):** after an update whose
  extractor reads files differently, each project opens on its last map and
  tiles at once with "Updating for this version: N of M files" in its header,
  and changes over when the new index is whole; quitting part-way and reopening
  shows the old tiles again and the update goes on.
- [ ] **Names a user reads (PL24, pending):** a merge commit reads
  `Merge Noon task "<the task's name>" into main` with `Noon-Task:` and
  `Noon-Source:` lines; the Git panel shows a task's branch as the task's name;
  the task's menu says "This task's branch" (its real name on hover and Copy
  Branch Name); Claude Code's plugin list shows `noon`, and no new question.
- [ ] **Stop ends what the agent started (PL22, pending):** ask a real agent to
  start a dev server in the background; Stop Task… says it also ends one
  command; after Stop, nothing it started still runs (`ps`), and your own
  terminal `cd`'d into the workspace is untouched.
- [ ] **Your terminal font (PL21, pending):** Settings → Appearance lists the
  fixed-width fonts installed (System first), the size (10–24) and the line
  height (1.0–1.6) with a sample; a change reaches every terminal (open or
  hidden, its grid redrawn to fit), Changes, a raw diff, a file and the editor
  at once, and stays after reopening Noon; ⌘+ and ⌘− still change the size; a
  font removed from the Mac falls back to the system's, said under the picker.
- [ ] **The first session, guided (PL14, pending):** on a new install (a
  data folder with no project and no task), one callout at a time on the real
  controls: install an agent (each maker's page, Rescan), Add Project…, the
  map's boxes and tiles while it builds (Got It), start two tasks (two
  suggestions put in the task box), the first agent on the map or a row under
  Needs you, Changes then Commit and Merge… on the first finished task, a last
  card with Help. **Skip Guide** on every one; it never comes back unless Help →
  Show the Guide Again, which opens it where you are. A callout never covers
  what it points at nor takes a click outside itself; VoiceOver reads it.
- [ ] **Help in a window (PL15, pending):** Help → Noon Help (⌘?) opens a
  window on **Start here**, the sections on the left (Noon Help, The systems
  map, Third-party notices), ⌘F searches every page and marks what it found,
  links move between pages (and the web opens in the browser); "What the Map
  Understands" and "Third-Party Notices" open their pages; an error's **Learn
  More** (a disconnected task service, too many workspaces, a folder without
  Git) opens the section that explains it. VoiceOver reads the sections and the
  page.
- [ ] **Merged workspaces freed by themselves (WL3, pending):** merge a task and
  let its agent end: within a few minutes its workspace and branch are gone
  (`git worktree list`, `git branch`), the row stays with its history, and Workspace
  Cleanup lists it under "Freed automatically". Settings → Workspaces offers As soon
  as they're merged, 1, 3 or 7 days, and Never. Quit Noon with a merged task's agent
  running and reopen: it can still be resumed. A workspace with an unsaved file in
  Noon, uncommitted or unmerged work, or a running agent stays.
- [ ] **What an earlier version left half deleted (NL2, pending):** press Play with a
  workspace 0.6.0 left half deleted (Workspace Cleanup said the cleanup was
  interrupted): within a few minutes it is gone by itself, also with freeing set to
  Never, and is listed under "Freed automatically". One that holds your work stays,
  with the reason; Delete… takes it. No button says "Finish Interrupted Cleanup".
- [ ] **Pull requests (PL12, pending):** on a repository with a GitHub (or GitLab)
  remote: Push Branch… shows the command, commit and `noon/<slug>-<id>` name;
  Push; Open Pull Request opens the compare page in the browser with the branch;
  two more commits show Push 2 New Commits; after the pull request is merged on
  the host (merge, squash or rebase) and a fetch, the row says "Its changes are
  in origin/main"; a remote branch with other commits refuses the push with the
  reason; a host Noon doesn't know offers Copy Branch Name.
- [ ] **Merged on GitHub, seen by itself (pending):** have a task's agent push,
  open and merge a pull request (`gh pr merge --merge`) and press nothing: soon
  after its turn ends (at most five minutes) its row reads "In origin/main" and
  Changes offers Pull main…, with no Merge… button; after the pull it reads
  "Merged into main". Nothing asks for a password or a key's approval.
- [ ] **Update and Ask Agent to Resolve (PL11, pending):** a task behind
  `main` with no conflict: Update from 'main' makes one merge commit and Changes
  shows the branch even; with uncommitted files or the agent working it is off
  with the reason. A conflicting task: Ask Agent to Resolve… shows the message
  naming the branch and files, editable; Paste opens the Terminal tab and the
  text appears in the agent's input, not sent (Claude Code and Codex; an ended
  agent is resumed first); off while an approval is pending.
- [ ] **One step to merged (PL10, pending):** a finished task with uncommitted
  files: point at its row, click the merge button (1), Commit and Merge (2):
  committed with the task's title and merged, each step shown as it ran: two
  clicks, was about 14. With "Then stop the agent and free this workspace"
  ticked (remembered), the "editors and terminals are closed" tick makes it
  three, and a workspace holding files Git ignores is kept with them named. Also: the
  message edited; Keep the workspace; Push ticked with an upstream; a commit
  hook that refuses (nothing merged, the sheet says so); a conflict found after
  the commit (not merged); quitting Noon during the merge (on reopening, Changes
  says the run didn't finish and what to check). The Merge… button is absent
  while the agent works.
- [ ] **Changes lists files; a diff opens as a tab (GH2, pending; the user's
  request, November 20):** in a task's Changes (also with Focus Details), the
  list has no diff beside or below it. A click marks that file and it stays
  marked (also the last of a long list, and in a wide pane); a double-click,
  or right-click → Open Diff, opens its diff as a tab in the center (Focus
  Details gives the center back); double-clicking another opens a second tab;
  ⌘W closes one. `render_screens.sh --only diff-tab`.
- [ ] **A diff tab (PL8, PL9, GH2, pending):** old and new line numbers;
  syntax colours on a Swift, TypeScript or Rust file over the green and red;
  a changed line's changed words marked, and none on two different lines;
  "N unchanged lines" between far-apart changes, opening on a click; the
  file's bar folds it on a click; a new untracked file, a deleted file, a
  binary file and a mode change each said plainly. Unified | Split shows when
  the tab is 760 pt or wider: old lines left and new right, a changed line
  facing its new version, extra lines facing a blank; the choice is kept
  after quitting. While the agent edits the file the tab follows within a few
  seconds, also with another task selected. ⌥↓ ⌥↑ (Navigate → Next Change)
  move from change to change after clicking the diff; ⌥⇧↓ ⌥⇧↑ open the
  next and previous changed file in the same tab. Open File in
  the tab's bar works; a file no longer changed says so with Close
  Tab. The tabs aren't reopened after quitting (files are).

- [ ] **File viewer (FV2):** open a file from the Explorer or View File.
  - A text file shows line numbers that stay on their lines with Wrap Long
    Lines on and off (it is remembered after a relaunch); text selects and copies; ⌘F
    with the file focused opens the find bar above it, and ⌘F elsewhere still
    opens Find in Workspace…; the text size follows ⌘= / ⌘−.
  - While an agent edits the open file, it updates within about 3 seconds
    and keeps its scroll position.
  - A PNG shows scaled down to fit (never enlarged); a binary file says
    "Binary file · <size>" under its preview; a file over 2 MiB says only its
    first 2 MiB are shown; a link says where it points.
  - No menu or button anywhere offers another editor (ED2). Reveal in Finder,
    Copy Path, Reveal in Explorer and, for a changed file, Show Changes (opens
    its diff) work.
- [ ] **The editor's look (ED3, pending):** open a source file you know from VS Code.
  - Over it is its path, folder › folder › file: a folder shows itself in the Explorer.
    At the right: Show Changes for a changed file, Save while there is unsaved text, and
    ⋯ with Copy Path, Copy Relative Path, Reveal in Finder, Reveal in Explorer and Wrap
    Long Lines. A narrow window keeps the last folders and the name.
  - The code goes edge to edge with roomier lines; the numbers sit on the editor's own
    background, the caret's line is marked and its number is brighter.
  - Indent guides run through blank lines, the caret's block brighter; a bracket at the
    caret and its partner are boxed, not one inside a string or comment.
  - The active tab joins the editor under an amber line; a tab's menu has Copy Path,
    Reveal in Finder and Reveal in Explorer.
  - The status bar shows line and column, how much is selected, indentation, encoding,
    line endings and the language, and follows the caret without lag.
  - Notices (changed on disk, read-only, a failed save) are thin bars over the code.
- [ ] **JSON, Markdown, YAML and shell colours (ED6, pending):** open one of each, also
  `.zshrc`: keys, strings, comments and keywords are coloured, and a Markdown file's
  headings, bold, links and code; code in a fence stays plain. Their diffs too.
- [ ] **Coloured file icons (ED5, pending):** the Explorer, tabs, the path over a file, Go
  to File and Search show a small coloured mark by language (TS, JS, `{}`, `<>`, `#`, a
  Swift bird, `M↓`, `$`, a lock…), readable at that size; folders and links as before; the
  map's files stay plain.
- [ ] **Minimap and sticky scroll (ED4, pending):** open a file of a few hundred lines.
  - The minimap at the right shows it in small in its colours, the part on screen
    marked; a click goes there, dragging the marked part scrolls without stutter, and
    it follows typing within a moment. In a pane under 500 points it isn't there.
  - Scrolled into a function, its line and the blocks around you stay at the top with
    their numbers and colours; a click goes to that line; ↑ into them scrolls the
    caret's line clear of them; ⌘F's bar stays above them.
  - Each is switched off and on in the ⋯ menu and in Settings, for every open file.
  - A file near 2 MiB scrolls and takes typing as before.
- [ ] **Previews by Quick Look (ED2, pending):** open a video and a font from the
  Explorer: each shows in its tab as Finder's Space bar shows it, with its size, Reveal
  in Finder and Copy Path under it. A video plays, and stops when its tab or the window
  closes. With a PDF and a video open, removing their finished task isn't refused as in
  use by Noon. On an SSH host the tab says Noon can't show the file.
- [ ] **Markdown beside its page (PV1, pending):** open a README, and a plan an agent
  names in its terminal (⌘-click).
  - The source is on the left, the page on the right; scrolling either moves the other,
    without a jump. The switch above the file gives Source, Side by Side and Preview, and
    another Markdown file opens the same way.
  - Type in the source: the page follows after a moment, and typing stays smooth. Have an
    agent rewrite the file while you read half way down: you stay there.
  - Narrow the window: Source or Preview only. Widen it: side by side is back.
  - Click a link to another file, to a heading, and to a web page. Select across
    paragraphs and copy. ⌘F finds in the side you clicked.
  - Open a result of Find in Files in a Markdown file: the source shows at its line.
  - `render_screens.sh --only document-markdown,document-svg,document-picture`.
- [ ] **An SVG (PV1, pending):** its drawing follows what you type. No second Noon icon
  appears in the Dock, not even for a moment.
- [ ] **PDFs (PV2, pending;** no off-screen check sees the pages on a screen): the pages are
  sharp, scrolling and pinching are smooth, Fit Width and ⌘F work, text selects. Have an
  agent write the PDF again: the tab follows within about 3 seconds, on your page. Open
  one on an SSH host: it shows how much is read, and typing in a terminal there stays quick.
- [ ] **Pictures (PV3, pending):** a photo, one over 4 MiB and a GIF: each fits its tab,
  zooms by pinch and double-click around the pointer, and 100% shows it at its own size.
- [ ] **Changes' file menu (FV3, GH2):**
  - Right-clicking a changed file offers Open Diff, View File (a document tab at that
    file in the center, WB1), Reveal in Finder and Copy Path; a deleted file offers only
    Copy Path.
- [ ] **File links (FV3, WB1):** on the map, the agent card's "Also changed
  by …" file names are links: each opens that file of that task in a
  document tab. In a system's or connection's Evidence, Open File opens the
  project's file in a document tab.
- [ ] **Document tabs (WB1):** the center has a tab bar: Map first (no
  close button), then each opened file. Visual check pending.
  - View File, a hover card's file link and Open File each open a tab and
    show it; the selection and the details pane's tab stay as they were;
    from Focus Details the center comes back to show it.
  - The map behind a file tab keeps its place, zoom and open system when its
    tab is chosen again; the Tasks list stays live (agents' Working, the
    map tokens) while a file is shown; scrolling, clicking and the mouse's
    back button over a file never move the map. With a file tab active,
    the inspector's Open <system>, a Find result, a system row in the
    navigator, Locate on Map, a project's Show on Map (and its Map menu's
    Collapse/Expand on Map), a task's Show Project on Map, Focus Map and
    View → Back / Fit Map show the Map tab and act there. Choosing a project scope (the
    toolbar's picker, "All projects" or a project row in the navigator)
    keeps the file shown.
  - A file tab updates within about 3 seconds while an agent edits it, with
    the details pane hidden too; Show Changes on a changed task file shows
    its diff in the details.
  - ⌘W closes the active file tab (the most recently used one comes back);
    on the map ⌘W closes the window as before. ⇧⌘] / ⇧⌘[ and ⌃Tab /
    ⌃⇧Tab move between tabs; a middle click and the tab's menu (Close Tab,
    Close Other Tabs) close tabs. File → Save and Save All show but stay
    disabled; Close All (⌥⌘W) closes the window. ⌘[ is still the map's
    Back; ⇧⌘W still hides the details.
  - Drag a tab (#238, pending): it comes to the front and follows the pointer, the
    others slide to make room, and it lands where it is let go without a jump; it can't go
    over Map, and Map can't be dragged. With 20 tabs, dragged to the bar's edge it scrolls on.
    Split, a tab open in both editors moves only in the one dragged in. Quit and reopen: the
    same order. A click, the × and a middle click work as before.
  - ⌘F in a focused file opens its find bar; elsewhere Find in Workspace….
  - Two `index.ts` files show their folders (…/app, …/lib); the tooltip
    names the path and the task (agent) or project.
  - With 20 tabs open in a 1120 × 720 window the bar stays one
    row and scrolls; a 21st file closes the least recently used tab.
  - Quit and reopen: the same tabs and the active one come back; removing
    a task or project closes its tabs.
- [ ] **Explorer (WB2):** the sidebar's picker reads Projects | Tasks |
  Explorer (icons only in a 200 pt sidebar). Visual check pending.
  - With one project, or a project chosen in the toolbar's scope, the
    Explorer starts with "Project · <name>" open on its folder; with All
    projects and several projects, one closed section per project. Below
    it, "Task · <its name>" in the agent's color for each running task (closed
    until opened) and for the selected task (open), ended ones only while
    selected; a task whose workspace Workspace Cleanup removed never shows.
  - Folders open on click and with → / ←; ↑ / ↓ move the selection between
    rows (across sections) without opening anything; Return opens the file
    or toggles the folder. A file click opens its tab (WB1) and marks the
    row. Changed files show their `git status`
    letters in the Changes colors; the filter narrows the loaded names; each
    section's ⋯ has Show Ignored Files (ignored files dimmed), Refresh and
    Collapse All; right-click a row for Open, Reveal in Finder and Copy
    Path. A new file an agent writes appears within about 5 seconds, with
    the details pane hidden too.
  - It follows the file in front (#239, pending): with the Explorer showing, open a file from
    Go to File, Search or the map, and go between tabs: the section and folders open, one row in
    the whole list is highlighted, and the list moves only when the row was out of sight (a click
    in the list never moves it). On another sidebar tab nothing switches; back on the Explorer,
    the file in front shows. A folder you close stays closed until another file comes to the front.
  - Opening a seventh section says Noon shows up to six at once.
  - 200, 256 and 400 pt sidebars, a 720 pt tall window, many sections:
    nothing overflows the sidebar; the list scrolls; long names truncate.
  - Quit and reopen: the folders you opened come back (not the ones opened to
    show a file, but those above the file in front).
  - With many folders open in several sections, Changes and an open file
    still update every ~3 seconds; folders scrolled out of view update
    when they come back.
- [ ] **Reveal in Explorer (WB2):** right-click a changed file in Changes, a
  document tab, the button above a file, the icon beside a file in the agent
  hover card, and Reveal beside a map system's source: each switches the
  sidebar to the Explorer (bringing the sidebar back from Focus Map or ⌘0),
  opens the section, its folders, selects the file and scrolls to it. ⌘3
  (View → Reveal Task in Explorer) does it for the selected task's
  workspace at its root; Reveal in Explorer in the task's ⋯ menu and the
  project's context menu (and View → Browse Project Files) too. The task's
  details have only Terminal and Changes now.
- [ ] **Map → files and Go to File (WB3):** visual check pending.
  - Select a folder system on the map (a source group): its details show
    "Files (N)" under What it is, N as on its card; 200 rows (icon, name,
    dimmed folder) with "Load More" when it has more; the next page appears
    below. A leaf folder's details end at its files. A Worker or app's folder
    on a full map says the list includes files a system inside it owns.
  - Click a row: the file opens in a tab beside the map. Right-click: Open,
    Reveal in Explorer, Copy Path each work.
  - A 340 pt details pane with long file names: rows truncate in the middle,
    nothing overflows; scrolling a 2,000-file folder stays smooth.
  - Select another system and back: no list is read while nothing changes
    (no spinner every few seconds); with the runtime stopped the list says
    why in a sentence with Try Again.
  - ⌘P opens Go to File (File → Go to File…; nothing prints): with nothing
    typed it lists recently opened files; typing finds files in the selected
    task's workspace (else the focused or only project). ↑/↓ move, Return
    opens a tab, ⌘Return reveals in the Explorer, Esc closes. The menu at
    the top switches to another project or a running task. In a large
    repository typing stays smooth (one search at a time) and Changes keep
    updating while it searches.
  - Type quickly and press Return before the results change: the first
    match of what you typed opens (never a file from the earlier results);
    earlier results that no longer match disappear, the rest are dimmed.
  - With an older task service (no `files_find_v1` / `architecture_files_v1`)
    neither Go to File nor Files (N) shows.
- [ ] **Find in Files (FF1):** visual and hands-on check pending.
  - ⇧⌘F (Edit → Find in Files…) shows the sidebar's Search tab with the
    keyboard in its field; the magnifying-glass tab does the same.
  - Type a word: results appear by file as you pause, the matches marked in
    amber, each file's count beside it. Aa, ab and .* change the results;
    a broken pattern (`(`) says why in red.
  - Click a line: its file opens in a tab, scrolled to the line, the match
    selected and pointed at; switch tabs and back, it stays there.
  - The filter button: Files to include `*.md` and Files to exclude `docs`
    narrow the list. The line under the field switches between the project
    and a running task's workspace.
  - In a large repository (cal.com, Kubernetes): typing stays smooth, Changes
    keep updating while it searches, and a common word says it shows the
    first 2,000 results.
  - Clear (the ⊗) empties the list; Collapse all folds every file.
  - On an SSH host the search runs there; with an older host helper the tab
    says Search needs a newer Noon there.
- [ ] **An overloaded Mac (MG11):** with a task running and several builds at once
  (load over twice the cores for a minute), the status bar's right end says "Load … on
  … cores", and it goes a while after the builds end.
- [ ] **The terminal panel (T1):** visual and hands-on check pending.
  - The status bar along the window's bottom says Terminal; clicking it (or
    View → Terminal, ⌃`) shows the panel under the map and files, and again
    hides it. View → New Terminal (⌃⇧`) or **+** opens your login shell in the
    project's own folder (a selected task's project, else the focused one;
    never a task's workspace): your prompt, colours, aliases and PATH as in Terminal; the
    arrow beside **+** opens one elsewhere.
  - Run `npm run dev` (or any server): output streams, ⌃C stops it, the
    status bar counts running terminals. Typing stays instant.
  - Several tabs: switching keeps each one's output; × closes one and ends
    what ran in it (`ps` shows it gone); `exit` closes the tab; `exit 3`
    keeps it, saying how the shell ended.
  - Drag the line above the panel: it resizes, and the shell's size follows
    (`stty size`); quit and reopen Noon: the panel shows or hides as before at
    that height, with no terminal (they ended with Noon).
  - On an SSH host: a terminal opens there; drop the network and reconnect:
    it is still there with its output.
  - Map, tasks and Workspace Cleanup: no terminal shows as a task or an
    agent; a terminal open in a task's workspace keeps it from being freed.
- [ ] **Editing (ED1):** visual and hands-on check pending.
  - Open a file of a task whose agent is stopped (or a terminal-only task),
    type, undo and redo (⌘Z, ⇧⌘Z): the tab shows a dot, the window's close
    button too; Tab types a tab; no smart quotes; the gutter's numbers follow
    new lines. Typing in a 2 MiB file stays smooth.
  - ⌘S saves (File → Save; Save above the file): the dot goes, the text and
    cursor don't move or flicker. The change shows in the task's Changes,
    and the agent is not credited on the map (no token move, no Working).
    Open the file in Terminal (`xxd | head`): a CRLF file with a byte order
    mark kept both.
  - While the agent is working, ⌘S says "The agent is working; wait until
    it stops, or stop the task." and the text stays unsaved.
  - Edit the file in VS Code and save there while Noon's tab has no unsaved
    changes: Noon's tab follows within a few seconds. With unsaved changes
    in Noon: "Changed on disk" with Reload / Keep Mine, your text untouched;
    ⌘S then offers Reload / Overwrite; Overwrite writes your text; Reload
    asks first and shows the file.
  - Close a tab with unsaved changes (×, ⌘W): Save / Don't Save / Cancel each
    do what they say. Quit with unsaved changes: Save All / Cancel / Discard
    Changes, before the running-tasks question.
  - A file over 2 MiB, or with invalid UTF-8: read-only with a note. Changes' File preview can't be typed in.
  - Remove a task while one of its files has unsaved changes: the tab stays
    as "(deleted)", read-only; closing it asks Don't Save / Cancel.
  - Close → Save, then type before it finishes: the tab stays open and asks
    again. Reload, then type before the file arrives: your text stays.
  - With unsaved changes: Workspace Cleanup keeps that task's workspace
    with a sentence naming the files; Remove All Noon Data says to save or
    discard them first and its button is disabled.
- [ ] **Syntax colours (HL1):** visual and hands-on check pending.
  - Open a Swift, TypeScript, Python, Go, Rust, HTML or CSS file: keywords
    red, strings green, comments grey, numbers pink, functions yellow-green,
    types amber, the rest the usual text colour; all easy to read on the dark
    background. A file with a byte order mark or emoji and accented letters
    colours the right characters (not shifted). A Markdown or plain text file
    has no colours.
  - Type inside a keyword or a string: that piece shows plain, everything
    after it keeps its colour, and about half a second after you stop typing
    the line is coloured correctly again. Typing stays smooth, undo and the
    input method (Japanese, Chinese) still work.
  - Scroll quickly through a 400 KiB file: colours are there as lines appear,
    no stutter. A file over 512 KiB, or a 2 MiB one, opens without colours
    and without delay.
  - A minified file (for example `lodash.min.js`, one long line, or a bundle
    of many long lines): the long lines show plain, wrapped or not, and
    typing and scrolling sideways are as fast as in a plain file. Ordinary
    code lines, even a few hundred characters long, are coloured; a very
    dense long line (more than 40 coloured pieces with Wrap off, 120 with
    it) stays plain. Emoji, accented letters and Windows line endings in a
    long coloured line: the colours sit on the right characters after
    scrolling and typing.
  - Another program changes the open file (no unsaved text in Noon): the tab
    follows and is coloured again within a few seconds.
  - With several agents working, Changes keep updating while you type in a
    coloured file.
- [ ] **File cards (FC1):** visual and hands-on check pending.
  - Drill into a system down to a folder card with no parts (it says "N
    source files"): it now has a chevron and opens (double-click, chevron,
    Open in its menu, Open in its details, Return or View → Open Selected
    System). The zoom glides into the folder, whose box fills with one card
    per file: icon, name, sorted by name; non-source files dimmed. "Listing
    files…" shows briefly first.
  - A folder with more than 120 files: 120 cards (the first by name among
    the first 200 listed) and "and N more"; clicking it selects the folder,
    whose details list every file. Two files with the same name in
    different subfolders show their subfolder, dimmed, after the name.
  - A folder connected to other systems: its connections still end on those
    systems' cards and its port after opening (never cut, never across the
    file cards); some folders show those systems in a column beside the box.
  - Hover a file card: its outline lights; click it: its details show (name,
    path, "In <folder>", Open, Reveal in Explorer, Copy
    Path, Agents here). Double-click or Return opens the file in a tab beside
    the map; ⌘[ (or Back) on the map returns to the scene above.
  - Dragging over file cards pans the map; zooming and fitting stay smooth
    with 120 cards and several agents; long names truncate in the middle.
  - An agent reading or editing a file in the open folder: its token stands
    on that file's card (moves with a trail as it touches others); a file
    outside the folder leaves it on the folder (or beside the project).
  - Open a file's tab and come back: the cards are as you left them; with
    an older task service (no `architecture_files_v1`) such folders have no
    chevron.
- [ ] **Project Repository (FV3, GP4, WB2):** clicking a project's name in
  the navigator focuses the map on it, as before, and shows its Repository
  in the details (name, folder, Reveal in Explorer, Reveal in Finder; no
  Files tab); the row gets an outline. With nothing selected the details
  pane shows the scoped project's Repository (or the only project's); with
  All projects and several projects, no pane. Hide Details (⇧⌘W) hides it;
  clicking an empty spot of the map keeps it; selecting a task shows the
  task again.
- [ ] **Committing in a task (GP2):** in a disposable repository, run a
  task that edits two files and creates one, then let it finish its turn
  (or stop it). Changes shows a message field, Stage All, Skip hooks and
  Commit under the status lines.
  - While the agent is working (or the task is starting or stopping), only
    the muted line "The agent is working; ask it to commit, or wait until
    it stops." shows, and the rows' Stage/Discard are disabled.
  - Each unstaged or untracked row has a ⊕ button (Stage) and each staged
    row a ⊖ (Unstage); right-click offers the same and Discard….
    Discard… names the file and says untracked files are deleted permanently and
    tracked ones return to the last commit; Cancel changes nothing.
  - Commit stays disabled until something is staged and a message is
    typed; ⌘↩ in the field commits (the composer's ⌘↩ still starts a
    task).
    While a slow pre-commit hook runs (for example `sleep 20`), "Committing…
    (hooks are running)" shows, the buttons are disabled, and the rest of
    Noon (terminals, other tasks, the map) stays responsive.
  - Success shows "Committed <7 letters> · <first line> (<n> files)",
    clears the field, moves the files to the branch's commits and offers
    Merge… after its check. A failing hook shows its sentence and "Show
    Hook Output…", which opens the output in a popover with Copy All; Skip
    hooks then commits. With no `user.email` set, the sentence says which
    `git config` to run.
  - The controls fit a narrow inspector (about 340 pt) and a wide one
    without clipping; a long message grows the field to four lines. In a
    short window (720 pt tall) a long result scrolls inside its block
    (at most 200 pt) and the file list and preview stay visible.
  - Quitting (⌘Q, Noon → Quit Noon, or an update's Install and
    Relaunch) while a commit runs asks "A commit is running in …" with
    Wait / Quit Anyway; Wait keeps Noon open.
- [ ] **Repository pane (GP4):** visual check pending. Click a project's
  name in the navigator: the details open on its **Repository** tab (Files
  beside it); View → Project Repository (⇧⌘R) and Show Repository in the
  project's context menu open the same.
  - The header shows the branch (or "Detached at <7 letters>"), ⇡ahead
    ⇣behind in amber only when there's something to push or pull, "origin/main
    · Fetched 3 min ago", the working tree ("2 staged · 1 changed · 4
    untracked", amber with tracked changes; on one line when the pane is wide
    enough), and an equal-width bar of Fetch, Pull…, Push… (Publish… for a
    branch without an upstream). The one action the status calls for is
    amber: Pull when only behind, Push when only ahead. Each disabled button's tooltip says why (no upstream,
    detached, uncommitted changes for Pull, nothing to push, another
    operation running).
  - Below it, scrolling: Branches (the current one first, your other
    branches, then Tasks: a task's branch shows its agent's dot and name and a
    short `atlas/7dc8c1d9`). A removed task's branch isn't listed. No buttons show until
    you point at a row: Show Task selects the task and stays open, and Switch…
    is disabled with a tooltip for a branch checked out in a task's workspace
    or while the project has uncommitted changes. A row's context menu has the
    same actions plus Copy Branch Name and Copy Commit; with keyboard
    navigation on, Tab shows them too. Remotes (URLs without passwords),
    then History (GH1, below).
  - GH1 (the user's request, November 20): the header is a card; under it
    the counts (commits once counted, branches, tasks, remotes; symbols
    alone in a narrow pane). History lists every commit, grouped under
    "Commits on Today / Yesterday / Monday, November 17": an author's
    initials badge, subject, author and time, up to three ref pills (no
    `origin/HEAD`) and the short ID; scrolling to the end reads 100 older
    ones ("Reading older commits…") until "The first commit". Clicking a
    commit opens it as a tab: subject, body, author and time (hover: the
    date), parents (each opens its commit), the short ID with Copy,
    "Showing N changed files with X additions and Y deletions" and five
    boxes, Unified | Split, Collapse All, and each file's bar (status,
    path, a rename's old path, +/−, boxes) over its diff, read as it scrolls
    in. A merge's files are its first parent's diff. Right-click a commit:
    Open Commit, Copy Commit ID, Copy Message. A project on a host whose
    helper is older shows the 60 newest and copies a commit's ID on a click.
    `render_screens.sh --only repository,commit-tab`.
  - Pull… and Push… open a sheet with the exact command (`git push origin
    refs/heads/main:refs/heads/main`, `git fetch --prune origin && git merge
    --ff-only origin/main`, `git push --set-upstream origin <branch>`),
    "Pushes only main; never forced", and Cancel / Push. Switch… asks in
    an alert. With the sheet open, commit on the branch (or `git switch`
    another branch) in Terminal, then click Push: it is refused ("The
    branch has moved since you confirmed…" / "…another branch checked out
    than the one you confirmed…") and nothing is pushed.
  - While one runs: "Pushing…" with the command, Output… opens the live
    output, and Cancel stops it. While a pull's or switch's files are being
    updated: "Updating files… can't be cancelled" and no Cancel. After
    Noon restarts during an update: "Finishing after Noon restarted…".
  - The result stays under the header until dismissed: "Pulled 3 commits.",
    "Pushed main to origin/main.", "Switched to feature.", or the reason in
    plain words; files it names are listed one per line (the first five,
    then "Show All N Files…"). "Output…" opens Git's output; a result of one
    line keeps it on that line. In a 720 pt tall
    window a long failure scrolls inside its block and the history still
    scrolls below it; at the narrowest inspector width nothing is clipped.
  - The navigator's project row shows "⇡n ⇣m" after the name while the
    branch is ahead or behind (tooltip "n commits to push, m to pull").
  - After a Merge in a task's Changes into the project's branch, "Push
    main…" appears under the merge result and opens the same sheet; its
    progress and result show there, with Show Repository.
  - Quitting (⌘Q, Quit Noon, an update's Install and Relaunch) while a
    fetch, pull or push runs asks "A push is running in …" with Wait / Quit
    Anyway; while files are being updated it says Git finishes on its own.
  - **Hands-on with your real GitHub remote (the user's acceptance step):**
    in a scratch repository on GitHub, Fetch, Pull and Push from the pane
    over SSH (key in ssh-agent or the keychain) and over HTTPS (the
    keychain credential helper). A missing credential fails within seconds
    with the credentials sentence and never prompts; a push rejected
    because the remote moved says to pull first.
- [ ] **Git LFS files (LF1):** in a disposable repository with Git LFS
  installed and a few LFS files, start a task and `touch` an LFS file in its
  workspace (or run `git lfs pull` there): Changes doesn't list it. Edit one
  and it is listed. Commit a new LFS file in the task: it is listed and its
  diff is the pointer's.
- [ ] **Cleanup with Git LFS (LF2):** in that repository, merge a task
  that changed only ordinary files while its workspace holds the LFS files'
  content (Git LFS installed when the task started, or `git lfs pull` in
  it): its workspace goes by itself; the
  project still has the files' content (`git lfs ls-files`, the files
  open). A task whose LFS file was edited and not committed is kept as
  having uncommitted changes.
- [ ] **Git filter note:** with a configured `filter.<name>.clean` that isn't
  Git LFS and a matching `.gitattributes` line, change a filtered file in a
  task. Changes shows "This repository uses a Git filter such as Git LFS…"
  under the status lines; while the list has no such file, it doesn't.
- [ ] **It reads like `git status`:** "On branch atlas/…", then "Your branch
  is ahead of 'main' by N commits." (or up to date, behind, diverged), and
  the files under git's headings with `git status --short` codes: Changes to
  be committed, Changes not staged for commit, Untracked files, then
  "Ahead of 'main'".
- [ ] **Merged work goes away:** merge a task into main (in Noon or with
  `git merge` yourself). Within a few seconds the panel says "Your branch is
  up to date with 'main'." and "nothing to commit, working tree clean", the
  list and the Changes count empty, and the Tasks row drops "files changed".
  A later commit lists only that commit's files.
- [ ] **No refresh buttons:** edits, commits and a moved main show up by
  themselves; with the branch ahead, "Checking merge into 'main'…" turns into
  "Merges cleanly into 'main'." (with Merge…) or the conflicts, without
  clicking anything.
- [ ] **A narrow Changes tab** (the default inspector width) shows a
  scrollable file list above the preview.
- [ ] **Merge…:**
  - the sheet is titled `git merge atlas/…`; Return confirms;
  - "--no-verify (skip hooks)" works;
  - after a failed hook, Merge… comes back by itself;
  - the sheet looks right in Light appearance.

## The systems map

- [ ] **What the map shows (XP2):** with an SSH host saved and two projects
  on this Mac, one or more on the host:
  - tick two projects of this Mac and one of the host with the sidebar's
    eyes: the map shows exactly those three and the title reads "3
    projects"; the eye of the last one shown can't be clicked;
  - the toolbar menu's "All on HOST" shows the host's projects only and the
    host's name reads selected in the sidebar; "All on This Mac" the same
    for this Mac; the title names the computer;
  - clicking a project's name shows it alone and selects it; clicking an
    eye selects nothing;
  - a computer's … menu, "Add These Projects to the Map", adds them;
  - quit and reopen: the same ticks (a host's projects come back once it
    connects);
  - remove a shown project from Noon: the others stay shown.
- [ ] **A task in several projects (XP9):** start a task in A that also
  works in B (New Task, "Also works in"); one row ("also in B") and one
  token; the token moves to B's tiles without the amber flag; B's changed
  files light; Changes switches between A and B; merge B then A: both
  workspaces go by themselves; delete the task. The composer's chip shows the remembered
  projects and a click leaves them off for one task.
- [ ] **What a task with copies is told (XP10):** a Claude Code task in A
  that also works in B: the task's activity (its card's or Coordination
  popover's "Recently, Noon and the agent") shows the brief naming B's copy
  and B's own folder (the brief goes to the model, not the terminal); ask it
  to use its edit tool on a file in B's own folder by its full path: one
  note naming the copy, and none again for ten minutes; a second task in B
  edits a file, then the first reads that file in its copy: a note names
  the second task. The same with Codex (its notes reach the model, not the
  screen; the task's activity shows them).
- [ ] **A token in another project (XP5):** a Claude Code task in project A
  reads, then edits, a file of imported project B by its absolute path: the
  token crosses to B's tile with a trail and the row reads "in B's own
  folder, not a copy" in amber; with only A shown, B is added and the
  camera stays; hide B: the token waits beside A naming B; the same with
  Codex's `apply_patch` and with `cat`; a file in a folder Noon doesn't hold
  moves nothing.
- [ ] **Several projects packed (XP3):** four projects of two computers at
  Fit: two groups, the first title of each naming its computer, filling the window's
  shape, nothing overlapping; collapse one: it stays in its place as a
  header; open a system in one: the others move aside and agents' tokens
  ride along with their projects; a narrow and then a wide window, each
  followed by Fit: one column, then rows; quit and reopen: the same
  arrangement under the same camera.

- [ ] **One-system projects**:
  - paloma-data opens on its folders;
  - pixel-pane opens on `PixelPane/PixelPane`'s folders; Back shows its
    target and the repository's card;
  - tigermonkey opens on its overview (AM2): its package, a card for each
    loose folder, and the repository's card last with its root files and
    hidden folders;
  - folder cards say "N source files".
- [ ] **Loose folders and the repository's card (AM2):** on Noon's own map,
  `scripts` is a card beside the packages, and the last card, "atlas ·
  repository", holds `atlas.xcodeproj`, `docs`, "Project files", `.claude` and
  `.github`; opening it shows those five folders only, none of the packages
  repeated inside, and Back returns to the overview (MR1). No "architecture"
  card: `Runtime/src/architecture/dockerfile.rs` is not a Dockerfile (MR2).
  The `atlas` app card keeps its plain name and (since OG7) previews
  `Atlas/Models` and `Atlas/Views`; opening it shows those two folders and
  the four build steps, and an agent editing `Atlas/Views/*.swift` stands on
  the `atlas` card. `AtlasApp.swift`, `Info.plist`, the assets and
  `Resources/elk` are in an `Atlas` folder group beside it (AM3's rule for a
  folder holding synchronized folders).
- [ ] **Project title:** each project's name sits on its panel like a group
  title, with no dark box, agent dots or pencil counts. The ⓘ button shows
  beside it on hover, and always when the map is partial or failed. Zoomed in
  (0.75× or more) the title is inside the panel's top; zoomed out it sits just
  above the edge, with its status on the same row. Drags that start beside
  the title still pan the map.
- [ ] **All connections:** they show across the whole repository, with no
  All/Interactions/Dependencies tabs or context selector; dependency arrows
  read lighter. A default build/deployment context doesn't hide other
  systems.
- [ ] **Navigation:**
  - opening a system: double-click, the chevron, or Return after clicking
    the card. Nothing is typed or started in the composer.
  - going back: ⌘[, Back, breadcrumbs, and Back with nothing selected;
  - View → Open Selected System and Fit Map.
- [ ] **Zooming into a system:** a card shows its parts as small boxes
  (two per row; one alone fills the row), not a list; clicking a box shows
  its details. Opening a card (for example AtlasTerminal) zooms into it, and
  its outer box takes the card's place, then the view settles on the whole
  inside, in one continuous move. Do it from the card's chevron with nothing
  selected (the inspector opens as it zooms) and with the inspector hidden:
  the view never snaps back out before the inside appears, and the amber
  outline stays on the box it belongs to. Back and ⌘[ zoom out the same way,
  onto the card. Fit glides. Dragging or zooming during a move stops it at
  once, and with Reduce Motion on the view jumps instead.
- [ ] **Back inside a system:** a labeled Back button sits first in the
  project's title row, separate from the collapse chevron, and highlights
  under the pointer; its whole button takes the click. The mouse's side back
  button over the map goes back too. Breadcrumbs click anywhere on their name.
- [ ] **Hover:**
  - point at a card: its arrows turn amber and thicker, the cards at their
    other ends get an amber outline, and its other arrows fade. A card without
    arrows fades nothing. Moving off the card, panning or zooming clears it;
  - rest on an arrow (bare canvas, not under a token or the controls) for
    about a third of a second: a card shows its two ends, its label, its kind
    (proven in code, from configuration or a dependency), the connections it
    stands for and up to three evidence locations. It goes when the pointer
    leaves the arrow; clicking the arrow still opens the inspector;
  - rest on an agent's token: its card shows name, state, task, last activity
    and how long ago, files changed and files another agent also changed.
    Move onto the card and click Open Task or Show Changes; it stays while the
    pointer is on the token or card and goes shortly after leaving both. No
    system tooltip appears over the token. With two or more agents parked
    beside a project, move slowly from the top agent's token onto its card and
    click Show Changes: the card stays the top agent's;
  - a card's badge tooltip names the files two agents both changed.
- [ ] **Opened systems are rectangles:** open a system with many unconnected
  children, such as a structure-only repository's root package. Its cards form
  a grid, not one tall column. One with connections keeps clear arrows.
- [ ] **Agents on the map**:
  - start a Claude Code task and a Codex task: each goes by its task's name
    (no "Agent 1", "Agent 2"), with two different colors, in the navigator,
    the task header, the attention inbox and Find. Before any activity, each token waits
    beside its project (or on the system selected for the task);
  - ask each to read files in different packages with `cat`: within about a
    second, each token moves to the card holding its file, with a short
    trail, and shows the file's name; the card lights up in that agent's
    color and its eye count goes up;
  - ask one to read `README.md` and then a file in `docs/`: its token stands
    on the repository's card (the last card), not beside the project; open a
    package and its token waits beside the project, "outside this view";
  - ask two to four agents to read in one package: each keeps its own capsule
    in one row along the card's top edge, in agent-number order, never rising
    over the card above. Narrow capsules drop the file name, then the agent's
    name (its hover card and VoiceOver keep it), leaving the colored dot.
    Capsules resize when an agent joins or leaves;
  - a working token pulses, glows and has an outline growing from its edge;
    the pulse stays visible at a small window and zoomed out;
  - a token never covers a card's title or its Open chevron, and clicking it
    opens the task's terminal; dragging it pans the map;
  - in a new Codex task (trust Noon's hooks if Codex asks), its token pulses
    while working and moves as it reads and edits; changes appear within a few
    seconds;
  - a custom task running `/bin/sh` (AM5): type `echo x >> README.md` in its
    terminal. Within about a second its token moves to the repository's card
    with `README.md`, the card flashes, the Tasks row reads "Edited README.md in
    …" and the token glows and pulses with "Working"; a few seconds later it
    settles with a terminal mark and "Terminal open". Its Recent observations
    say "Edits are observed from the workspace; reads need hooks";
  - AG-R3: with that task idle, save a file into its workspace from your
    editor: neither its row nor its token shows Working. Then run
    `for i in 1 2 3 4 5; do echo $i >> README.md; echo tick; sleep 1; done`
    with Focus Details open (the map hidden): its row shows Working while the
    loop runs;
  - SK2b: in a large repository, start three tasks at once. The two behind
    the first say "Waiting its turn: another workspace, a merge or a cleanup
    is using the repository…" where their terminal will be, then start in
    turn; none fails. A task started alone never shows it. Stop one while it
    waits: it ends at once and its agent never starts;
  - AG-R4b: start a Claude Code task in a new project. While Claude asks
    whether you trust the folder, its row reads "Waiting for Claude"; the row's
    tooltip, the agent's card and the inspector's status say to see its
    terminal. A resumed Codex task reads "Waiting for Codex" until you send it
    a prompt;
  - in a Claude Code task, ask for an edit made with `sed -i`: its token moves
    to the file's card. A Codex task in terminal mode (hooks not trusted)
    moves on edits too and shows Working while it writes;
  - the Tasks list shows each agent's last activity and files changed, with
    Locate on hover;
  - rename an agent in the task header, then quit and reopen Noon: the name
    stays. Clear it: the title its agent gave the conversation returns.
    Remove the first task and start a new one: the new task takes its color;
  - both agents change one file: each Changes list says "Also changed by
    “<the other's name>”", the merge check names the other agent, and the card's badge
    shows two overlapping colors;
  - zoomed far out, tokens shrink to colored marks; an old read never lights
    up when the map first appears;
  - VoiceOver reads a token as the agent's name, state and last activity.
    Tokens are not in the Tab order; with the keyboard, open a task from the
    Tasks list.
- [ ] **Header at 1120 × 720 with both side panes open:** the project name,
  Back, breadcrumbs, activity and ⓘ stay readable without crowding.
- [ ] **Map controls:** Follow and Fit are the only buttons at the map's
  bottom right (no Outline, no zoom buttons or percentage); pinch, scroll and
  + / − zoom.
- [ ] **Follow:** with one working agent, Follow (amber while on) glides to
  it in the middle of the map, zoomed onto the system or whole-map frame it
  works in, and follows it to the next system without jitter while it reads
  file after file; with two or three agents in different systems, every
  token stays on screen; with no agent left on the map, it fits. Panning,
  pinching, Fit, Locate on Map, opening a system or Back turns Follow off;
  resizing a pane or switching project scope keeps following.
  With VoiceOver on, the header navigation and Map coverage button have
  clear spoken labels.
- [ ] **Inspector:**
  - "Open …" fits the opened view;
  - the expand and close buttons work, and so does Escape;
  - evidence and "Show source" work.
- [ ] **All Projects with three or more projects, zoomed out:** headers don't
  cover cards. A failing project still shows its Retry.
- [ ] **Navigator:** expanding a project lists its systems, and choosing one
  focuses it.
- [ ] **Noon's own launch arrow**:
  Noon's map shows `atlas → atlas-runtime` among all connections, and its
  inspector evidence walks the lookup, the tuple assignment, the `let`
  declaration and the `RuntimeClient(executable:)` call.
- [ ] **A data tool with Supabase**:
  paloma-data's overview shows its Python package, its image (packaging the
  package, labelled `/app/src`) and its Supabase project. Opening Supabase
  shows six functions beside Postgres, and the inspector lists Postgres's
  tables.
- [ ] **Automatic reading:** Map coverage (ⓘ) shows the reading limits and
  the last map's time and memory, with no checkbox. New and existing projects
  automatically use the larger budget. The ⓘ button remains available if a
  repository exceeds 250,000 files and has no map yet.
- [ ] **A site with a Worker**:
  tigermonkey's overview shows the site and its Worker
  (`tigermonkey-multiplayer`). The Worker's inside shows `GameRoom`, and the
  site's inside shows `index.html` as a web page.
- [ ] **Swift apps**: pixel-pane's
  overview shows its outside packages (Sentry, Sparkle, SwiftTerm,
  TelemetryDeck's SwiftSDK). Opening the app goes straight to its folders,
  with "uses" arrows between them. The ⓘ popover no longer has a
  compiler-evidence control.
- [ ] **Large repository:** if a map is partial, the "Partial map" line says
  why (files over 8 MiB, named, or past the 512 MiB read in all). Pan and zoom
  stay smooth, and Noon's CPU use is low at idle.
- [ ] **Noon itself** maps without "Partial map": its vendored layout bundle
  no longer counts. Since P0.4 its status line instead reads "Connections
  between files in Rust aren't mapped yet; the map shows their folders and
  packages. See Map coverage (ⓘ)." (Rust is a real share of its code), and
  the ⓘ button stays visible beside it.
- [ ] **Partial for a limit (P0.4):** a repository such as cal.com, whose web
  imports pass the analysis's limits, reads "Partial map: Some web imports
  aren't shown because the analysis reached its limits; Map coverage lists
  them." and Map coverage (ⓘ) lists those limits. A repository whose only cut
  files are data or vendored code (Kubernetes' JSON test data) doesn't read
  partial.
- [ ] **Over the file limit (P0.12):** a disposable repository with more than
  250,000 files (for example 260,000 empty files in `assets/` beside a few
  source folders) maps instead of saying it is too large: its folders and
  source code are on the map, and the line reads "Partial map: N of the
  repository's M files aren't on the map: it holds 250,000 files, build files
  and source code first." with that repository's counts. A card's file list
  shows the files on the map only.
- [ ] **Whole map (LM7b):** the grid button beside a project's name on the
  map shows the whole map:
  - Every system the overview shows, with the repository, is a group of
    frames. Each frame is a folder or package with the files under it,
    sized by how many it holds, titled with its name and "N files", with
    no repeated title.
  - A double-click on a frame or group glides the camera onto it, and the
    breadcrumbs show group › frame. Back returns one step at a time, then
    to all of it, and the project's name also returns to all of it.
  - A click selects the frame's folder or package in the inspector, and
    the camera stays where it is.
  - Fit (F) shows everything, also in All projects with a frame entered.
  - Changing the lens keeps the whole map, and the button returns to the
    systems map.
  - The map looks about as wide as tall, not a tall column.
  - Once the project is indexed, frames are sized by every file it has,
    packages and services included, not only its folders (LM8a).
  - After a commit or a change that remaps the project, the sizes follow
    within seconds of the new map.
  - Each file is a small tile inside its frame (LM8b). From afar a frame
    shows a faint fill where its files are. Closer, it shows a grid of
    squares that stays smooth while panning and zooming, even in a
    project of 100,000 files.
  - Zoomed in until tiles are about as big as this checkbox, a click
    selects that file (the inspector shows it) and a double-click opens
    it. The selected file has an outline.
  - Resting the pointer on a tile big enough to pick shows its file name,
    folder and size (LM8c).
  - Tiles of one folder sit together as a band, and neighbouring bands
    differ by a shade.
  - Zoomed in, folder names show where their bands start. Further in, file
    names appear in the tiles near the middle of the view, and still more
    as you pan or zoom in.
  - Zoomed in on a few frames, thin lines join files that import each
    other, a moment after the camera stops (LM8d). Likely imports are
    lighter and thinner (UI1: no longer dashed, which cost seconds a frame).
  - UI1: zooming slowly from fit into two connected systems (excalidraw:
    `packages/excalidraw` and `packages/common`) and back, the line between
    them gives way to the lines between their files only once both show
    them, and returns when either stops: at no zoom are the two systems
    left with neither. Systems at the edge of the view keep their line to
    the ones zoomed into. The header's note "+N weaker connections not
    drawn" stays readable when the counts are cut short. Panning and zooming
    with a file's lines drawn stays smooth.
  - MS9: on the whole map, a selected system's details show "Connections"
    (imports of and from other systems, likely ones counted); a selected
    file's show its imports and importers, each opening that file.
  - MS10: the palette button (whole map only) tints the frames by community
    and names the largest in the header (hover: size and most imported
    files); off again, the tint goes; the choice is remembered next launch.
  - MS8: adding a project (or a first launch) opens it on the whole map, not
    the cards; the grid button switches to the structure and back, and after
    choosing the structure the project opens on it next launch.
  - N2: a newly added large project (kubernetes in `build/SM17/repos`) says
    what the whole map is doing until its tiles arrive: "Indexing N of M
    files…" in the header (paused while its map is made) and "Indexing
    files…" inside the frames, then "Reading M files…", then the tiles with
    no flash between; an empty repository says "No files to show" with Show
    Structure. Help → Noon Help, "The systems map", describes the whole map.
  - MS7: a moment after the whole map opens, connected systems move next to
    each other once (excalidraw: `packages/excalidraw` beside the packages it
    imports most); editing a file and letting the map refresh moves nothing.
  - MS6: at fit, lines join the frames whose files import each other
    (excalidraw: dozens; this repository: Atlas, Core, the runtime), thicker
    for more, lighter when mostly likely, brighter for a selected frame; the
    header's line counts connections, likely ones and unresolved imports;
    zooming in, the file lines replace them pair by pair (UI1 below).
  - MS1: on this repository, zoomed into the `Atlas` and `Core` frames, most
    Swift files have lines (a view using a model of AtlasCore, a view
    calling another's type), nearly all lighter; Find a type's file and its
    users join it.
  - MS5: on `build/SM17/repos/kubernetes`, frames of `pkg/` and the staging
    modules (`k8s.io/api`, `k8s.io/apimachinery`) join, lighter.
  - MS4: on `build/SM17/repos/calcom`, the apps' frames join the packages
    they use (`@calcom/lib`, `@calcom/ui`), lighter.
  - MS3: zoomed into the `scripts` frame, the test scripts join the
    helpers they import (`test_runtime.py`, `measure_load.py`), lighter.
  - MS2: zoomed into the `atlas-runtime` frame, Rust files have lines: stronger
    from `main.rs` to the modules it declares, lighter for `use crate::…`.
  - Resting on a file, or selecting it, brightens its own lines. Zooming
    out removes them.
  - UI2: resting on a tile a task changed says "Changed by “<its name>”" (and
    "Deleted by…", "Selected", or both agents' names for a shared file);
    Map coverage (ⓘ) on the whole map lists "What the colours mean" with a
    swatch each. Archive a task that changed files: its marks go, and no
    tile is left amber that its hover doesn't explain. With the palette
    on, no community tint reads as amber or red.
  - While agents work, the files each one changed light up in its colour
    a few seconds after it writes, even when the whole project is in view
    (LM9a). A deleted file shows a dashed outline. A file reverted to its
    original content goes dark again.
  - Each agent's token stands on the tile of the file it last read or
    edited (LM9b), and moves to the next file it touches. While that touch
    is live (about 5 seconds), the tile glows in the agent's colour; the
    glow then stops without flickering, also with Reduce Motion on. A file
    the whole map doesn't show (an added one) leaves the token on its
    system's frame.
  - Zoomed in on a token on a tile (N3): only its dot takes clicks and
    shows its card; the tiles under the rest of its capsule keep their
    clicks and hovers. Two or three agents on one file each have their own
    dot. Moving from the dot onto the agent's card keeps the card open.
    The token's line reads where the file is ("Edited a.swift in App ›
    Views" in a frame that isn't one system's own).
- [ ] **Work outside the workspace (N10):** in a Claude Code task, ask it
  to read and edit a file in another worktree of the same repository (or
  the main checkout): within seconds its hover card shows "Working outside
  its workspace (1 edit, 1 read, now)" in amber and its row adds "working
  outside its workspace"; both go 10 minutes after the last such touch.
  Reading a file in an unrelated folder (`/etc/hosts`) shows nothing.
- [ ] **A new conversation (N11):** in a running Claude Code task, type
  `/clear`, then ask it to read README.md: the token moves to README.md's
  tile, the row reads Ready then Working, and the task's activity says
  "Claude started a new conversation". Quit Noon, reopen it and
  Resume the task: the cleared conversation continues (not the one before
  `/clear`), and its next read moves the token. The same in a Codex task
  with `/clear`.
- [ ] **Agents messaging each other (MG10):** ask one Claude Code task to message
  another by its name: the first row reads "Messaged “…”", the other "“…” messaged
  it", for ten minutes; pointing at a row says how many times. The text shows nowhere
  in Noon but the terminals.
- [ ] **What agents are told and can ask (AC2–AC4):** two tasks change
  one file in Play: in the second agent's terminal, Noon's brief at its
  start and a note when it reads the file the first changed ("Noon: “<its name>” (Codex)
  … modified <the file> just now"); asked "which other tasks work here?", an
  agent calls `noon_status` with no permission dialog and names the other
  task (a renamed one also by what you asked it, MG9); asked what the other task
  changed in the file, it calls `noon_file` with `diff` and shows it, uncommitted
  edits included (MG8). Noon → Settings… → General → "Let agents see other tasks" off: a new
  task has no noon tools and still gets the notes. The agent's card and the
  task's Coordination popover list "Recently, Noon and the agent" (the
  newest five: "Told the agent: …", "Asked Noon about session.rs"), and the
  pointing at the task's row says "Noon told this agent about other agents'
  work 3 times recently" (the row itself no longer shows the count).
- [ ] **Map progress and Cancel (P0.8):** while a large repository maps, the
  status line shows its step and elapsed time ("Reading files: 12,345 of
  250,000 · 0:42", then "Grouping folders and packages", "Mapping
  connections"), ticking each second; a second project added meanwhile says
  "Waiting for 1 other map to finish." **Cancel** stops it at once: the map
  shown stays ("Map update cancelled. Showing the previous map.", or
  "Mapping was cancelled." with **Map Again** for a first map, or "Mapping
  was cancelled. Showing folders and packages; connections weren't mapped."
  when cancelled during "Mapping connections"), neither saving files nor a
  task in the project ending starts a new map, and **Map Again** maps it.
- [ ] **A first map's connections fail (SF1):** on a large repository's
  first map, folders and packages appear while "Structure ready. Mapping
  supported connections…" shows; if mapping connections fails or takes too
  long, the line says "Mapping connections took too long. Showing folders and
  packages." (or "Couldn't map connections") with Retry; refreshing a project
  that has a map keeps that map shown until the new one is complete.

- [ ] **Save Diagnostics (P0.9):** Help → Troubleshooting → Save Diagnostics… explains what the
  zip holds, with "Include each project's map and full coverage" unticked;
  Save… asks where, then shows the zip in Finder. Opened, it holds exactly
  what its `manifest.json` lists: `logs/` (the log, its previous copy, any
  `stall-…txt`), and per project `job.json`, `runs.json` and
  `coverage.json` (codes and counts only; with the box ticked, full notes
  and a `map-….json`); no file names your home folder (`~` instead).

### The map at any zoom (MZ0–MZ12)

Open this repository and cal.com in Play; Fit, then zoom in step by step to a
file's name and back out. The renders in `build/MZ12/renders/` show what
each step should look like.

- [ ] **Far (MZ5, MZ9):** zoomed out to the stop (half of Fit), small systems
  are plain blocks, darker the more files they hold, each with its name on a
  chip when it fits; nothing is outlined in a box smaller than 12 pt; every
  agent is a 12 pt dot in its colour on the block it works in, four side by
  side at most, then "+N".
- [ ] **Systems and frames (MZ3–MZ5a):** at Fit the map fills most of the
  pane; a system holding one frame is one box with one name; there is room
  between systems, between frames and inside systems; frames are as big as
  their files.
- [ ] **Tiles and names (MZ6):** closer in, folders' names appear on their
  tiles, then files' names; no name lies over another or over tiles
  without its own backing; cut names end in "…" (a file's in the middle);
  names stay while the camera glides (Fit, Back, double-click).
- [ ] **Lines (MZ1, MZ2, MZ7):** lines between systems never blink when
  files change or a summary arrives; each joins the boxes as drawn (systems
  far out, frames closer in) and never crosses one; lines are clearly
  visible, likely ones in a second colour; rest on a line for its card;
  pointing at a system lights its lines.
- [ ] **A file's own lines (MZ8):** rest on a tile: its lines appear at once,
  amber to what it imports, blue from what imports it, along the ways
  between systems; select a file and hover another, then move away: the
  selected file's lines come back at once; no other file lines are drawn.
- [ ] **Agents (MZ9):** with two or three tasks running, zoom out and in: a
  dot at 12 pt far out, a capsule closer in; during Fit or Back the dots
  stay 12 pt; rest on a dot for the agent's card; click opens the task.
- [ ] **A task's new files (EM1):** in a disposable repository with one
  empty commit, start a task that creates a few files in new folders and
  commits them, without merging: the map's line reads "The project’s folder
  has no files yet. Showing N files its tasks added."; the files appear as
  tiles outlined in the agent's colour, its token on the one it touched
  last; rest on one: "Added by …" and "not in the project’s folder yet".
  Then, in a project with files, a task adding a file to an existing folder
  and to a new one: both appear, set apart from the filled tiles of files
  it changed. Merge the task: the outlines give way to ordinary tiles.
- [ ] **Zoom (MZ10):** pinch or scroll out stops at half of Fit; in goes until
  a file's tile is large; quit and reopen with the map zoomed far in: it
  comes back as it was.
- [ ] **Structure (MZ11):** the grid button's Structure, zoomed out: cards
  show only their names at a readable size, then plain blocks; arrows stay
  visible; selecting, double-clicking and the menu still work. With
  VoiceOver at Fit, a card read as its name or a block still offers Open and
  its parts as actions.

- [ ] **Agents' files on the map (AL1, pending):** with an agent working, its
  token's tile shows that file's lines; pointing at another file brings that one
  forward; Settings → Map turns it off.

## Keyboard shortcuts (KB) — manual acceptance pending

- [ ] **The menus' keys (KB0):** every shortcut the menus show does what it
  did before. **⌘B** shows and hides the sidebar, and the menu names it; ⌘0
  still does the same. ⌃Tab, ⌃⇧Tab, ⇧⌘] and ⇧⌘[ switch tabs, and ⌘+ makes
  the text bigger, also with Settings in front. ⌘F finds in the file you are
  typing in, and in the workspace anywhere else.
- [ ] **A terminal keeps its keys (KB0):** in a task's terminal and in your
  own, ⌃C, ⌃G, ⌃K, the ⌥ keys and F1–F12 reach the shell or the agent; ⌃\`,
  ⌃⇧\`, ⌃Tab and ⌃⇧Tab are Noon's.
- [ ] **Another keyboard layout (KB0):** with a layout of yours that isn't
  US, the shortcuts work with the letters printed on the keys, and ⇧⌘] ⇧⌘[
  switch tabs with the keys at the US brackets' place.
- [ ] **Editing lines (KB1):** in a scratch file, each key under Help →
  Editing files → Shortcuts does what it says, and one ⌘Z undoes it and puts
  the cursor back. ⌘C on a line with nothing selected, then ⌘V on another
  line, puts the whole line above that one.
- [ ] **Two-key shortcuts (KB1):** after ⌘K the status bar says that Noon is
  waiting for the next key; ⌘C then comments the line. Esc, a click or five
  seconds end the wait, and a wrong second key is named in the status bar and
  types nothing.
- [ ] **Tab moves focus (KB1):** after ⌃⇧M the status bar says so and Tab
  leaves the text; ⌃⇧M again and Tab types a tab.
- [ ] **⌥Z (KB1)** wraps and unwraps the file, and the toolbar's or the
  menu's Wrap follows.
- [ ] **The find bar (KB2):** in a scratch file, ⌘F on a word opens the bar
  with it and marks every match, the selected one outlined; Return, ⇧Return,
  ⌘G and ⇧⌘G go round; "2 of 5" is right; the three switches light up and
  change what is found, by mouse and by ⌥⌘C, ⌥⌘W and ⌥⌘R; a wrong regular
  expression says so in red. Esc goes back to the text. The bar stays open
  when you switch tabs and searches the file shown. The text isn't hidden
  under it at the top of the file.
- [ ] **Replacing (KB2):** ⌥⌘F shows the second row, Tab goes between the two
  fields, Replace goes match by match, All replaces the rest, and one ⌘Z
  undoes each. A read-only file has no second row.
- [ ] **The Search tab's switches (KB2):** with the keyboard in its field,
  ⌥⌘C, ⌥⌘W, ⌥⌘R and ⇧⌘J work and the results follow; elsewhere those keys do
  nothing.
- [ ] **The command palette (KB3):** ⇧⌘P and F1 open it over the window; typing
  narrows it, ↑ ↓ and Return choose, Esc closes. A chosen file command
  (Toggle Line Comment) acts in the file you were in, with its cursor where it
  was; the next time it is first. On the map it lists no file commands.
- [ ] **Keyboard Shortcuts (KB3):** ⌘K ⌘S and Help → Keyboard Shortcuts open
  one window; "cmd k z" finds Zen Mode; rows that do nothing say why.
- [ ] **Going around (KB3):** ⌃G and a number go to the line, in the middle of
  the view, with the cursor there. After going to a few far places in two
  files, ⌃- goes back through them and ⌃⇧- forward, and typing goes into the
  text each time. ⇧⌘T brings back a closed tab in its place, at its line.
- [ ] **Zen Mode (KB3):** ⌘K Z leaves only the tabs and the file; the terminal
  panel comes back afterwards. Esc Esc ends it from the text, not from a
  terminal opened meanwhile (⌃\`), where Esc is the shell's.
- [ ] **New File and Save As (KB3):** in a scratch project, File → New File…
  makes one beside the open file, with the folder already typed; a name that
  is taken and a missing folder are refused in words. Save As with unsaved
  text: the tab shows the new file, the old one on disk is unchanged.
- [ ] **⇧⌘E, ⌃⇧G, ⌘K P, ⌘K R and ⌘K M (KB3)** do what Help → Editing files says.
- [ ] **Several cursors (KB5):** in a scratch file, ⌥-click in three places and
  type: the text comes at each, all marks blink, and one ⌘Z takes back what you
  typed. ⌘D three times on a word, type, Esc. ⌥⌘↓ down a column, then End, ⌥←
  and ⇧→ move all of them. ⌥⇧-drag selects a box. ⌥E then e types é at each.
  ⌘C and ⌘V of three selections puts one at each cursor.
- [ ] **⌥⌘↑ and ⌥⌘↓ outside a file (KB5)** still go to the other tasks.
- [ ] **Folding (KB6):** in a source file, move the pointer over the line numbers:
  arrows show on lines with something under them. Click one: the lines go, "⋯"
  comes after the line, the numbers skip. ↓, → and ⇧↓ step over it; clicking
  "⋯" opens it. ⌘K ⌘0 folds everything and the line at the top stays where it
  was; ⌘K ⌘J opens it. ⌘F for a word in folded lines opens them at the match.
  Fold, switch tabs and back: still folded. Edit above a fold and ⌘Z.
- [ ] **Go to Definition (KB4):** in a TypeScript or Swift project, F12 on a
  call goes to its definition with the name selected, in the middle of the
  view, and ⌃- comes back. On a variable or parameter it goes to the line that
  declares it. A method two types have shows a list. On a word nothing defines,
  the status bar says so. In a task's workspace it finds what the agent just
  wrote.
- [ ] **Peek Definition (KB4):** ⌥F12 shows the definition, coloured, in a
  bubble at the name; ← → go through several, Return opens it, Esc or a click
  elsewhere closes it and typing goes on in the file.
- [ ] **Find References (KB4):** ⇧F12 fills the Search tab with the word's
  places; the keyboard stays in the file.
- [ ] **Symbols (KB4):** ⇧⌘O lists the file's, with the one you are in selected;
  ⌘T finds one in the project as you type, and Return pressed at once opens the
  first. Both are in the File menu.
- [ ] **The split editor (KB7):** ⌘\ on a file shows it twice; scroll one, type in
  the other: the first shows the text and stays where it was, and ⌘Z in either
  takes it back. Click in each: the bright line over its tab follows, and ⌘F, ⌘W
  and F12 act there. Drag the line between them, double-click it. ⌥⌘0 stacks
  them. ⌘K ⌘← ⌘K ⌘→, ⌃⌘← ⌃⌘→, ⌘K ← ⌘K → and ⌘K F12 do what Help → Browsing
  files says.
- [ ] **Previews and the split editor (KB7, PV1):** in a README, ⇧⌘V goes between
  the source and its page, ⌘K V shows both. With the README in two editors, each
  page follows the source beside it, and scrolling one pair leaves the other where
  it is. A PDF in two editors keeps a page in each.
- [ ] **The map beside a file (KB7):** with a file split off, the map goes on
  drawing while you type beside it; a click on the map, then a letter, types
  nothing into the file. Dragging the line between them is smooth. Quit and open
  Noon: the editors come back as they were.
- [ ] **A terminal's keys (KB3):** in your own terminal ⌘K leaves only the
  prompt's line, with what you had typed; ⌘↑ ⌘↓ ⌘Home ⌘End scroll, in a
  task's terminal too, where ⌘K does nothing.

## Workspace Cleanup

- [ ] **The foot (NL6, pending):** with nothing to decide, the sidebar has no foot. A
  removed task that holds work, or one that ended a day ago with unmerged work, makes it
  say "1 finished task needs your decision · <size>"; it opens Workspace Cleanup.
- [ ] **The list (NL6, pending):** it opens at once, checking nothing. "Needs your
  decision" comes first, largest first, each with its project, what it holds and its
  size; "Other finished tasks" says why each is still there. Removed tasks have a badge.
  Running tasks aren't listed.
- [ ] **Show, Keep, Delete… (NL6, pending):** Show opens the task. Keep moves it down
  with a "Kept" badge, and the foot no longer counts it, until something in it changes.
  Delete… names the commits and files that aren't anywhere else, and Return cancels; then
  the row, folder, branch and worktree are gone.
- [ ] **Delete All (NL6, pending):** one question names the tasks; afterwards the
  window says how much was deleted, and what couldn't be, with the reason.
- [ ] **A removed task's work (NL5, pending):** a task that was removed by an earlier
  version and holds work is in the list after the first Play, also after a restart.
- [ ] **Removing a task (WL4):** a merged one asks once (Remove); one with commits or
  uncommitted files says how many and that they're nowhere else, Return cancels and
  Delete deletes. Afterwards nothing of it is left: no row, folder, branch or worktree.
  Do it for a running task, one with "Also works in" copies, one whose folder you
  deleted in Finder, and with a terminal open in its workspace (refused, named).
- [ ] **Removing a project (NL5, pending):** with finished tasks that hold no work it
  asks once, saying how many go with it, ignored files included, and they go. If one holds work, a second question says how much:
  Remove and Keep Work leaves it in Workspace Cleanup, Remove and Delete Work deletes it,
  Cancel changes nothing. While tasks are checked a plain sheet shows a spinner and Skip;
  a skipped one's work is kept, and it says so before anything goes. Afterwards its `.git` has no `atlas-iso` or
  `atlas-operation.lock` once no workspace is left.
- [ ] **Stray files (NL8, pending):** what agents left beside their workspaces
  (`target`, `pa0-at-commit`, `suite-at-commit.log` in Noon's `workspaces` folder on
  this Mac) is gone within the hour once no task runs.
- [ ] **Remove All Noon Data…** (Noon menu): with a running task it says so and
  changes nothing. Tasks that hold work are listed, and the button works only once
  "Delete that work too" is ticked. The confirmation names what stays. With
  Open at Login enabled in the private build, verify the login item turns off,
  the local data is gone, and Noon quits. Project checkouts and remote host
  files stay. Use disposable projects and a private data folder.

- [ ] **Feedback attachments** (Help → Send Feedback): reveal a diagnostics
  preview, open it from Finder, then close the sheet and check that its preview
  folder is gone. With a disposable report, verify a composed Mail draft has
  the expected attachment after Noon's sheet closes. Discard the draft.

## Resilience

- [ ] **Reconnect:** quit the private app's `atlas-runtime` in Activity
  Monitor, then click Reconnect. Tasks, the map and history come back.
- [ ] **Reveal Logs:** after running and stopping a task, Help → Troubleshooting → Reveal
  Logs selects `runtime.log` in Finder. It has stamped lines for the
  runtime starting, the task starting and stopping, and Noon connecting,
  and none of the task's instructions or output.
- [ ] **Missing folder:** rename a disposable project's folder. The header
  and navigator say Noon can't find it, with no Retry.
- [ ] **Hidden window:** close or minimize the window during a task, then
  reopen it. Changes are current within a few seconds.
- [ ] **Adding bad folders:** a file chosen by typing its path in the panel
  (or a folder removed while the panel was open), then a disk's root (a USB
  stick or a disk image in `/Volumes`). Each gets a plain message saying to
  choose the folder that holds your code, and nothing is written.

## Performance routine (SP0)

About ten minutes, on the **Noon (Release)** scheme (DEVELOPMENT.md,
"Measuring speed"), before and after each speed ticket. Nothing here is a
pass or fail by eye: the saved report fills the bars table.

- [ ] **Set up:** pick **Noon (Release)** and press Play. In a disposable
  repository, start ten Shell tasks by hand (five of them running something
  that prints now and then, such as `while sleep 2; do date; done`).
- [ ] **Start:** Help → Troubleshooting → Record Performance (a check mark shows).
- [ ] **Type:** in one task's terminal, type about 200 characters at your
  own pace (a shell prompt that echoes).
- [ ] **Switch:** click between five tasks in the Tasks list, ten times.
- [ ] **Drag:** drag each pane divider back and forth for about 5 s.
- [ ] **Focus:** Focus Map, Focus Details, and back.
- [ ] **Zoom:** zoom the map in and out (pinch or scroll).
- [ ] **Idle:** don't touch anything for 60 s.
- [ ] **Save:** Help → Troubleshooting → Save Performance Report… into a folder; copy both
  `perf-*.json` and `perf-*.txt` into `build/SP/reports/` of the main
  checkout.
- [ ] **Relaunch twice:** with recording still on, quit Noon (Stop Tasks and
  Quit is fine: the tasks stay listed) and press Play again, twice. Each quit writes a report into
  `Logs/` (Help → Troubleshooting → Reveal Logs, the newest five kept); copy those `perf-*`
  files too. Recording turns itself off after the second relaunch's quit
  (no check mark on the next launch). Switch the scheme back to **atlas**.
- [ ] **Twenty agents (SP7 only):** twenty Shell tasks running
  `while sleep 1; do echo; done`, recording on, 60 s idle, Save.

## Older macOS (14 and 15)

Noon runs on macOS 14 or later, but has only been used on 27. These run on
the second Mac (Setup). On 14 and 15 the toolbar is flat rather than glass,
and on 14 a pane divider shows no resize cursor; both are expected.

- [ ] **Launch:** Noon opens to the Tasks welcome with no "runtime failed",
  and `runtime.log` (Help → Troubleshooting → Reveal Logs) has no stall line from launch.
- [ ] **Window and toolbar:** the toolbar is the sidebar's colour with no
  clipped titles; New Task is amber with dark text, in an inactive window
  too; the window shrinks to its 760 × 600 minimum cleanly.
- [ ] **The compact title row and the smallest window (PL18c):** the title
  bar and toolbar are one compact row (traffic lights, sidebar button,
  project scope, Attention, Layout, ⋯, New Task) with nothing clipped at
  760 pt. With a task's details open, narrowing the window below about
  850 pt closes the sidebar by itself and widening brings it back; your
  sidebar choice and widths are unchanged afterwards. In the narrow window
  ⌘B or ⌘0 (or the sidebar button, or Layout → Show Project Navigator) shows the
  sidebar by hiding the details; pressed again it hides the sidebar. The
  menu says Show/Hide to match what is on screen. From Focus Map or Focus
  Details one press shows it. All Tasks…, Reveal Task in Explorer and the
  guide's steps show the sidebar there too; choosing a task in it then
  opens its details and the sidebar steps aside again (a task started
  there shows its terminal once you choose it). New Task with
  Systems open and Workspace Cleanup fit inside the smallest window.
- [ ] **Panes:** the sidebar and inspector dividers drag; on 15 the pointer
  becomes a resize cursor over them.
- [ ] **Keyboard:** ⌘N, ⌘P (Go to File), arrow keys in the Explorer, and
  Return/Escape in sheets work as on 27.
- [ ] **Terminal:** in a task's terminal, typing, smooth trackpad scrolling
  and the caret behave as on 27; in a TUI with the mouse on (`htop`, or
  `vim` with `:set mouse=a`), clicks land where you click and the pointer
  isn't reported outside the terminal.
- [ ] **Map:** a project's overview lays out; opening a card, Back and Fit
  glide; hover cards appear; with Reduce Motion on, they jump instead.
- [ ] **Files:** open a file tab, edit, save with ⌘S; syntax colours appear.
- [ ] **Git:** a commit from Changes, a Fetch from the Repository pane, and a
  merge from a task work; Workspace Cleanup opens. Note `git --version`:
  Sonoma's Command Line Tools ship an older Git (2.39) than any tested so far.
  In a project with Git LFS (or another clean filter) configured, Merge's
  check answers (merges, or says the change uses filtered content) rather
  than failing (OS2: Git 2.39 has no `check-attr --source`), also when the
  project is a sparse checkout (`git sparse-checkout set --cone <folder>`)
  and the filtered file sits in a folder outside it with its own
  `.gitattributes`: the check still says filtered content.
- [ ] **Agents:** Claude Code or Codex starts in a task and shows Working.
- [ ] **Updates:** once a release that supports macOS 14 is published, Check
  for Updates… on this Mac finds it or says Noon is up to date.


## Noon for iPhone — manual acceptance pending

- [ ] Tap **Support** on the pairing screen. Pair with a disposable Mac setup,
  then open **Support** from the task list’s menu. Both links open the Noon
  support page in the browser. Returning to Noon leaves the pairing and task
  list available.

- [ ] With the iPhone offline and unpaired, tap **Try a Demo**. Open a sample
  task, type into its terminal, and check both screens say Demo. Tap
  **Leave Demo** and verify the app returns to pairing without a notification
  prompt. Open a real pairing link while the demo is visible and check that it
  closes the demo and asks before pairing.

Build the phone app after `scripts/build-noon-link-xcframework.sh`
(PHONE.md, "The iPhone app").

- [ ] With Remote Login off and no Tailscale, Settings → iPhone pairs: Pair
  iPhone… reads "Getting ready…", then shows a code. Scanning it with the
  iPhone's Camera app opens Noon, which asks first and then pairs, and the
  sheet says the phone is paired. Scanning it in Noon's own scanner pairs too.
- [ ] The scanner (PH22), on an iPhone in portrait and landscape: Scan Code asks for
  the camera once; another QR code says it isn't Noon's and scanning goes on; Noon's
  pairs. With Camera off for Noon in Settings, it says so and Open Settings goes there.
  Native iPad layouts and split-screen scanning are outside the first App Store release.
- [ ] With the phone paired, scan a code from another Mac, then close that
  Mac's sheet before the phone connects (or scan an old code): the phone says
  it couldn't pair and that it's still paired with the first Mac, and is
  connected to it again. While it's trying, "Go Back to …" does the same
  (PH17).
- [ ] Settings → iPhone → Reaching this Mac reads "Reachable from anywhere"
  and names two relays below (PH23; one paired before it: after ten minutes with
  no phone connected). With the Mac's Wi-Fi blocked from the internet it reads
  "Not reachable from other networks" within a minute.
- [ ] Close a code's sheet without scanning, then scan the code: the phone is
  refused, and no phone is added.
- [ ] On the Mac's Wi-Fi, the task list matches the Agents list and updates
  within a second or two (start a task, let one finish, answer one).
- [ ] Open a running Claude Code task: its screen redraws at the phone's width,
  typing reaches the agent, and esc, ctrl-C and the arrows work from the bar
  above the keyboard. Answer an approval from the phone.
- [ ] Opening a task on the iPhone (PH26): a long Claude Code task from the list, from a
  notification with the app closed, and from one with another task open: a plain
  background (a spinner if it takes a moment), then the task's screen once, at its end and
  at the phone's width, with no scrolling or resizing seen. Leave the app with the task
  open, use the task on the Mac, and come back: the last picture stays until the new one
  is there. The same for a Codex task, one that's working, and on cellular. Raise and hide the
  keyboard: the screen settles once.
- [ ] Scrolling: in a long Claude Code task (full screen), drag and flick up and
  down, also while it works: its history follows the finger, slows down after a
  flick, stops at a touch, and no text gets selected. The same in a Codex task,
  where new output doesn't pull the screen back while you read. Also in a task
  that has run for hours before you open it.
- [ ] Hiding the keyboard: tap the terminal, then the keyboard key at the right of
  the bar: the keyboard goes and the terminal takes the room. A tap brings it back.
- [ ] The terminal tells the truth (PH18): with a task open on the phone, turn on
  Airplane Mode: within half a minute a bar says why it isn't live, the screen
  dims, and a key only buzzes. Type a letter just before turning it on: a second
  bar says the typing may not have arrived. Turn it off: live again by itself,
  nothing typed twice. Stop the task on the Mac, then Resume it: the phone's
  screen is live again without going back.
- [ ] A slow network (PH19): on cellular with little signal (or Settings →
  Developer → Network Link Conditioner, "3G"), open a busy task: typing shows
  within a second while it prints. Lose the network for a few seconds: the same
  screen goes on, without the history being drawn again.
- [ ] Another network (PH20): with a task open, walk out of Wi-Fi onto cellular and
  back, and turn Airplane Mode on and off: within 5 s of a network being there,
  typing works, on the same screen.
- [ ] Remove the phone in Settings while a task is open on it: the bar says it was
  removed, the list offers Pair Again, and it opens the pairing screen (PH18).
- [ ] One task open on both (PH15; the user says it works, December 22): opening it on the phone, the Mac shows
  "Open on <phone>" in the terminal's place, with "Use on This Mac" (PH25). Click it, or
  press a key (not sent to the agent): the terminal fills its pane again, and the phone shows the Mac's screen whole,
  small, with "Use iPhone Size". Type on the phone: its own size again. Leave
  the task on the phone: the Mac's size.
- [ ] With a terminal and keyboard open, enter the app switcher in both orientations.
  The preview hides the whole screen, even with both Privacy Mode switches off.
- [ ] In the task list’s … → Privacy Mode, turn on Require Face ID. Leave and
  reopen Noon, then try a cold launch and a notification tap. Cancel unlock each
  time. No terminal, task name, pairing prompt or keyboard input is available.
  Retry, including with a passcode. The right task opens, with its agent still
  running. Check Control Center alone doesn’t trigger another prompt. While the
  Mac controls the terminal size, leave and reopen Noon. Unlocking alone keeps
  the Mac’s size and any warning about unconfirmed typing.
- [ ] With a named live card and previous alerts, turn on Hide names. The old
  alerts disappear. Check the Lock Screen, expanded and compact Dynamic Island,
  and VoiceOver with one agent waiting and then two. Only counts and activity
  appear, including “2 agents need your attention”. Turn Live card off and check
  an ordinary alert gives a generic message and opens the right task after
  unlock. Relaunch to check both settings persist, then turn Hide names off.
- [ ] The live card follows what you do on the Mac (PN3): with the phone locked, one agent
  works: its title, "Agent working" and the Mac's name, no number (one working and one
  finished: the same, the finished one below). Start a second agent on the Mac with the
  phone still locked (PN5): "2 agents working" within seconds of it working. Stop it: the first's title again. The first
  asks: its title, "Needs a response" and the Mac's name, on red. A second asks: "2 agents
  need a response" and both titles. Answer one on the Mac: within a few seconds, without a
  sound, the other's title. Answer that: the red goes, "2 agents working". Approve a long
  command: the red goes when you approve, not when it ends. A tap opens the task that needs you.
- [ ] One live card, no second notification (PN2): press Turn On above the tasks and
  allow. Lock the phone and leave Noon on the Mac. An agent asking lights the screen,
  sounds and shows one large red card. An agent finishing and one failing do the same, naming the task. No separate
  notification comes with it. A tap opens the task. In the Dynamic Island it opens
  large, then shows a red mark, and from two how many need you. While you use Noon on the Mac
  nothing sounds, and a reply you opened there never does.
- [ ] The card's life (PN1): with the app closed, it appears about 20 seconds after an
  agent starts, or at once when one needs you; it says "All agents are done", and goes
  about 10 minutes later. Its rows open their tasks.
- [ ] Without a card (PN2): swipe it away with Noon closed, or turn Live card off in Notifications: an
  agent that needs you gives one ordinary notification naming the task, and a tap opens
  it. The swiped card doesn't return for that work. With Alerts off and Live card on, the
  card changes without a sound.
- [ ] Notifications after unpairing: none arrive.
- [ ] Cellular with Wi-Fi off on the phone, nothing else installed: it
  connects (its status line reads "Live"), opens a terminal and types.
- [ ] Wi-Fi to cellular mid-session (PH13): with a terminal open on the
  phone, walk out of the Wi-Fi's range or turn Wi-Fi off. Within about 30
  s it reads "Live" again (on its own, or after a reconnect that redraws
  the terminal on a clean screen), and typing still reaches the agent.
  Back on Wi-Fi, it stays live.
- [ ] An office, hotel or guest network (one that blocks most outgoing
  traffic but HTTPS, or a captive portal once signed in): the phone
  connects through the relay. Say which network and what it read.
- [ ] Change… to your own relay with the phone connected: it follows
  and stays paired. With a relay set up from `deploy/relay/` (its README),
  enter `https://<name>/?token=<token>`: the row shows only the name
  and says the Mac is reachable; on cellular the phone connects through it. Change
  back with the phone closed, then open it: it connects without pairing again (PH23).
- [ ] Change… to a relay that doesn't exist, with the phone connected: Settings reads
  "Reachable through the old relay" and the phone goes on working, on cellular too. Put
  the address right: the phone follows (PH23).
- [ ] Quit Noon on the Mac with the phone connected: within a few seconds
  the phone says "Noon was closed on <Mac> at <time>", and keeps saying it
  while it retries. Reopen Noon: it reconnects.
- [ ] Choose Apple menu → Sleep with the phone connected: the phone says
  "<Mac> went to sleep at <time>". Wake the Mac: it reconnects. Sleep it
  again for only a few seconds: the phone stays connected, and quitting
  Noon afterwards reads "Noon was closed…", not the old sleep.
- [ ] Pull the Mac's network (Wi-Fi off, cable out) with the phone on
  cellular: the phone says "<Mac> isn't answering…". Turn on Airplane Mode
  on the phone: it says "This iPhone isn't connected to the internet."
- [ ] Keep this Mac awake while it's plugged in (on by default): on power,
  with an iPhone paired, leave the Mac alone past its sleep time: the
  display sleeps, the Mac doesn't, and the phone still connects (`pmset -g
  assertions` lists Noon's). Unplug it: the setting's note says it's on
  battery, and the assertion is gone. Turn the setting off: the Mac sleeps
  as usual.
- [ ] Open Noon when you log in (PH21): after pairing, tick it (Noon in Play's build
  asks macOS for that build); it's listed in System Settings → General → Login Items.
  Restart the Mac and log in: Noon opens and the phone connects with nothing pressed.
  Turn it off in System Settings: Noon's Settings show it off.
- [ ] Noon out of sight (PH21): on battery, with a phone connected, hide Noon behind a
  full-screen app for ten minutes: the phone stays connected and its list current.
- [ ] Copy Connection Details (PH24), after losing and finding the network once: from
  the task list's menu, and unpaired from the pairing screen, it reads "Copied"; pasted
  into Notes it lists what happened with times, and no task's or Mac's name and nothing
  you typed. Force-quit Noon and open it: the earlier events are still there.
- [ ] Remove the phone in Settings: it's disconnected and can't connect again
  until it pairs again.
- [ ] SSH leftovers: with a `noon-iphone:` line in `~/.ssh/authorized_keys`
  from a Noon before PH8 (back the file up first), start Noon: the line is
  gone, nothing else in the file changed, and Settings → iPhone doesn't list
  that phone.

## Hosts over SSH — manual acceptance pending

- [ ] Connect with a passphrase-protected key and a new host's fingerprint question;
  verify the raw prompts, keyboard entry, Cancel and the connection status.
- [ ] Try a wrong host name and a computer without Git; verify the explanation and
  per-computer agent checks, with no Mac installer offered for the remote computer.
- [ ] Add a repository with the folder browser and an entered path; check host
  sections/dots, task host labels and navigation between local and remote tasks.
- [ ] Run a task with each supported agent; check Changes, Merge, Files, repository
  actions and the map, retaining local sessions while working on another computer.
- [ ] Open local and remote folders in Terminal. Remote Finder/editor actions stay
  hidden, including menus and shortcuts; Copy Path includes the host alias.
- [ ] Disconnect/reconnect, quit/reopen, and explicitly stop the helper; check that
  only the confirmed local or remote tasks stop.
- [ ] Remove Host with projects or running tasks (refused), then with neither.
  Verify deleting `~/.noon` is selected by default. Disconnect and confirm
  deletion is disabled until reconnecting. Turn off deletion and check that
  **Forget Host and Keep Files** leaves `~/.noon` intact.

- [ ] While a host prints output, interrupt its connection for 40 s; check amber
  Reconnecting text, retained task state, visible refused input, caught-up terminal,
  Changes and map after recovery.
- [ ] Disconnect a disposable host with a draft in the task box. Repeat in New Task.
  Both name the host and explain why Start is disabled. Reconnect and check the
  message clears and the draft stays. If an agent executable disappears after
  scanning, its start error names the agent and path, and Rescan is available.
- [ ] Sleep/wake and quit/reopen; all saved computers reconnect, an authentication
  prompt can be opened, and explicit Disconnect stays disconnected through wake.
- [ ] Connect from two Macs; the displaced one says Connected elsewhere, waits,
  and only takes over after Reconnect. No task notification repeats on reconnect.
- [ ] Kill the helper or reboot a test host; Interrupted includes its recovery text
  and Resume preserves the workspace. A changed key is refused with SSH's warning.
- [ ] Let an empty disconnected helper reach its idle timeout; the next connection
  restores projects/history. Remove Host counts active tasks; Stop Helper names
  the host and number in its confirmation.

- [ ] With a task and a Noon terminal running on an older helper on a disposable
  host, check the host row and both terminals explain the slower typing and name
  the work counts. Check Update Now names the host, task and shell. Cancel and
  verify both keep running. Confirm and check that the shell closes, the helper
  reconnects and the task resumes in its existing workspace. Check a local
  terminal and another host are unaffected. A newer helper asks for Update Noon.
- [ ] On a disposable SSH host, open and resume a task with a long terminal
  history. Check that its latest screen appears first. Scroll up at the start
  of the retained scrollback to load earlier output, then use Latest and check
  the terminal continues displaying new output and accepting input.
- [ ] On a disposable SSH host, leave a busy task's terminal hidden long enough
  to accumulate output, then reopen it and resize the pane. Check recent output
  appears during catch-up. Scroll up and check the terminal shows its retained
  history, then use Latest and check input works once catch-up ends.
- [ ] For the SSH typing checkpoint, type in a task terminal and a terminal-panel
  shell on your own SSH host while agents are working. Record the keystroke
  timings beside the disposable-host report from [#190](https://github.com/snehith01001110/noon/issues/190).
- [ ] First connection to a clean Linux host from an installed/extracted app:
  install completes, supported agents run, and update/removal words are clear.
- [ ] **A subfolder added over SSH (pending):** Add Project over SSH and choose a
  folder inside a repository: once the sheet closes, "Project added" names the
  repository.

Automated backend/CLI probes do not mark these visual or hands-on checks passed.

## Launch walk-through (PL28) — pending

A stranger's first hour on the candidate build, about ninety minutes; every
finding becomes a ticket.

- [ ] A new macOS account on macOS 27: download from the site and open it, with no
  Command Line Tools and no agents; follow the guide's install buttons.
- [ ] The guide on a real project: trust once, the setup suggestion, two tasks,
  the tokens, an agent waiting, a notification.
- [ ] Read a change, then Commit and Merge in two clicks; the workspace is freed.
- [ ] Push Branch and Open Pull Request on a test repository.
- [ ] Stop a task that started a dev server: nothing is left running.
- [ ] Send Feedback, and the offer after a forced quit.
- [ ] Install an older release and update to the candidate through Check for
  Updates: history kept, and the map shown while it updates.
- [ ] A Debian 12 host: add it, run a task, clean up.
- [ ] The window beside PL0's pictures (`scripts/render_screens.sh`).
