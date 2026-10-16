# UI acceptance checklist

These are the visual checks that agents can't run here (screenshots and app
automation are denied). They are gathered from the UI1–UI21 and SM17
handoffs, grouped by flow. Each item links back to the handoff with the
details. A pass is about 20–30 minutes. Report anything that looks wrong;
agents fix it and run the code checks, and you recheck.

**Setup:**
- **App:** a private Debug build. In Xcode, run **atlas → My Mac**; it builds
  this checkout into `build/XcodePlay`.
- **Disposable repositories:**
  - `build/ReleaseAcceptance/claude-demo` and `codex-demo`, for tasks and
    merges;
  - `build/R1ManualFixtures/atlas-cleanup-demo`, for cleanup.
- **Large repository:** cal.com or another one with many thousands of files,
  for the large-repository checks.

## First run and identity — [UI10](UI10_FIRST_RUN_HANDOFF.md), [UI5](UI5_IDENTITY_HANDOFF.md)

- [ ] **With a fresh data folder (no projects):**
  - the welcome shows three steps;
  - Rescan works;
  - Add Project… is enabled once connected.
- [ ] **The app icon** in the Dock and Finder; **About Atlas**.
- [ ] **Help menu:** Atlas Help, What the Map Understands and Third-Party
  Notices each open.

## Agents and starting tasks — [UI2/UI3](UI2_UI3_TOOLS_AND_START_HANDOFF.md), [UI20](UI20_COMPOSER_HANDOFF.md), [UI15](UI15_KEYBOARD_HANDOFF.md)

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
- [ ] **New Task:** Return and Run behave the same; the agent picker works.

## Working with a task — [UI11](UI11_WORKFLOW_HANDOFF.md), [UI6](UI6_KEYBOARD_HANDOFF.md), [UI19](UI19_OFF_MAIN_HANDOFF.md), [UI17](UI17_IDLE_CHURN_HANDOFF.md)

- [ ] **Text size:** ⌘= / ⌘+ and ⌘− with a terminal and a diff open.
  - The size is kept after a relaunch.
  - No stray cursor appears in an agent terminal.
- [ ] **Smoothness:** while a task runs, the window stays smooth while
  typing.
- [ ] **Stop Task…** asks first.
- [ ] **Removing tasks:** removing a finished, unmerged task asks first;
  removing a merged one doesn't.
- [ ] **Long output:** a long-running agent's terminal scrolls back through
  its output, up to 5,000 lines.

## Terminal, Tasks and composer — [handoff](TERMINAL_PANEL_HANDOFF.md)

- [ ] **Resume after Atlas closes:** with a Claude Code task and a Codex task
  running, quit Atlas (or stop it in Xcode) and open it again:
  - each task shows "… stopped when Atlas closed" with **Resume**;
  - Resume brings back the agent's conversation under a "Resumed" line, the
    cursor is in the terminal, typing works and the agent redraws when the
    panel is resized;
  - Task actions → Resume Agent does the same for a stopped task.
- [ ] **Background subagents ([plan](BACKGROUND_SUBAGENT_PLAN.md)):** ask a
  Claude Code task to start a subagent in the background and reply at once
  (for example "use a background agent to read the README, then tell me
  what it says; don't wait for it"):
  - after Claude's first reply the row still shows Working (breathing bar),
    with no amber dot, bell count or notification;
  - when the subagent ends and Claude reports, the task shows "Response
    finished" once, with one notification;
  - a background shell such as a dev server doesn't keep it Working.
- [ ] **Notifications clear when opened:**
  - when two agents finish, both show an amber dot in Tasks, the bell counts
    two and the Dock icon shows 2;
  - click Agent 1: its amber dot, its map mark and one count disappear at once;
  - an agent waiting for approval keeps "Needs approval" and its raised hand
    after it is opened, and stays in the bell's list until answered;
  - with Atlas in the background, a finishing agent adds to the Dock badge.
- [ ] **Resizing is smooth:**
  - drag the divider between the map and the terminal slowly and quickly: no
    jitter, a "cols × rows" badge while dragging, and the terminal text
    reflows once when you stop;
  - Claude Code's screen redraws cleanly, without duplicated lines;
  - the same while resizing the window and the left divider;
  - double-click a divider to restore its width.
- [ ] **The terminal panel:**
  - the header reads agent, status pill, task; Terminal and Changes (with its
    count) switch with clicks and ⌘1/⌘2;
  - the banner shows while an agent waits, and Show Changes shows on a
    stopped task with changes;
  - the status bar's branch, eye, clock, folder and text-size controls work;
  - typing focus shows a thin blue ring; scrolling up shows "Latest", which
    returns to the end.
- [ ] **One agent list:**
  - rows read agent, task, activity (while working) or state, then project ·
    agent · files changed;
  - running rows keep their order as states change;
  - hover shows Locate and Remove; Locate opens the agent's project if
    needed and centers its token;
  - the Projects/Tasks control says "Tasks 2" while two agents run;
  - the map has no roster at the bottom left.
- [ ] **The composer:**
  - the field grows as you type several lines and scrolls after about eight;
  - the project and agent chips open their menus; the send button is blue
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

## Changes and merging — [git panel](GIT_PANEL_HANDOFF.md), [UI11](UI11_WORKFLOW_HANDOFF.md), [UI15](UI15_KEYBOARD_HANDOFF.md), [UI17](UI17_IDLE_CHURN_HANDOFF.md), [UI12](UI12_POLISH_HANDOFF.md)

- [ ] **It reads like `git status`:** "On branch atlas/…", then "Your branch
  is ahead of 'main' by N commits." (or up to date, behind, diverged), and
  the files under git's headings with `git status --short` codes: Changes to
  be committed, Changes not staged for commit, Untracked files, then
  "Ahead of 'main'".
- [ ] **Merged work goes away:** merge a task into main (in Atlas or with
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

## The systems map — [UI13](UI13_MAP_POLISH_HANDOFF.md), [UI15](UI15_KEYBOARD_HANDOFF.md), [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [UI8](UI8_NAVIGATOR_HANDOFF.md), [SM17](SM17_MEASUREMENTS_HANDOFF.md)

- [ ] **One-system projects** ([SM19](SM19_OPENING_VIEW_HANDOFF.md)):
  - paloma-data opens on its folders;
  - pixel-pane opens on `PixelPane/PixelPane`'s folders;
  - tigermonkey opens on the repository's inside, with its package beside
    the folders;
  - Back shows the one card, and folder cards say "N source files".
- [ ] **Simplified map header:** all connections show across the whole
  repository. No All/Interactions/Dependencies tabs or context selector appear;
  dependency arrows still read lighter. A default build/deployment context
  must not hide other systems.
- [ ] **Navigation:**
  - opening a system: double-click, the chevron, or Return after clicking
    the card. Nothing is typed or started in the composer.
  - going back: ⌘[, Back, breadcrumbs, and Back with nothing selected;
  - View → Open Selected System and Fit Map.
- [ ] **Opened systems are rectangles:** open a system with many unconnected
  children, such as a structure-only repository's root package. Its cards form
  a grid, not one tall column. One with connections keeps clear arrows.
  ([UI21](UI21_FOCUS_GRID_HANDOFF.md))
- [ ] **Agents on the map** ([UI22/UI23](UI22_UI23_AGENT_ACTIVITY_HANDOFF.md),
  [parallel agents](AGENT_PRESENCE_HANDOFF.md)):
  - start a Claude Code task and a Codex task: they become "Agent 1" and
    "Agent 2", with two different colors, in the navigator, the task header,
    the attention inbox and Find. Before any activity, each token waits
    beside its project (or on the system selected for the task);
  - ask each to read files in different packages with `cat`: within about a
    second, each token moves to the card holding its file, with a short
    trail, and shows the file's name; the card lights up in that agent's
    color and its eye count goes up;
  - ask both to read in one package: the latest shows its name, the other a
    numbered disc; with four or more, the strip ends in "+N";
  - a token never covers a card's title or its Open chevron, and clicking it
    opens the task's terminal; dragging it pans the map;
  - Codex edits a file: its token moves to that file's card (changes appear
    within a few seconds);
  - the Tasks list shows each agent's last activity, files changed and
    overlaps, with Locate on hover (the map's bottom-left roster was merged
    into it, [terminal panel](TERMINAL_PANEL_HANDOFF.md));
  - rename an agent in the task header, then quit and reopen Atlas: the name
    stays. Clear it: "Agent N" returns. Remove Agent 1's task and start a new
    one: the new task is Agent 1;
  - both agents change one file: each Changes list says "Also changed by
    Agent N", the merge check names the other agent, and the card's badge
    shows two overlapping colors;
  - zoomed far out, tokens shrink to colored marks; an old read never lights
    up when the map first appears;
  - VoiceOver reads a token as the agent's name, state and last activity.
    Tokens are not in the Tab order; with the keyboard, open a task from the
    Tasks list.
- [ ] **Header at 1120 × 720 with both side panes open:** the project name,
  Back, breadcrumbs, activity and ⓘ stay readable without crowding.
- [ ] **Outline, with VoiceOver on:**
  - arrowing through it, including into an expanded system, leaves the map
    and the list in place;
  - Return opens the selected system;
  - the header navigation and Map coverage button have clear spoken labels.
- [ ] **Inspector:**
  - "Open …" fits the opened view;
  - the expand and close buttons work, and so does Escape;
  - evidence and "Show source" work.
- [ ] **All Projects with three or more projects, zoomed out:** headers don't
  cover cards. A failing project still shows its Retry.
- [ ] **Navigator:** expanding a project lists its systems, and choosing one
  focuses it.
- [ ] **Atlas's own launch arrow** ([SM26](SM26_LAUNCH_CHAIN_HANDOFF.md)):
  Atlas's map shows `atlas → atlas-runtime` among all connections, and its
  inspector evidence walks the lookup, the tuple assignment, the `let`
  declaration and the `RuntimeClient(executable:)` call.
- [ ] **A data tool with Supabase** ([SM25](SM25_DOCKER_SUPABASE_HANDOFF.md)):
  paloma-data's overview shows its Python package, its image (packaging the
  package, labelled `/app/src`) and its Supabase project. Opening Supabase
  shows six functions beside Postgres, and the inspector lists Postgres's
  tables.
- [ ] **Automatic reading:** Map coverage (ⓘ) shows the reading limits and
  the last map's time and memory, with no checkbox. New and existing projects
  automatically use the larger budget. The ⓘ button remains available if a
  repository exceeds 250,000 files and has no map yet.
- [ ] **A site with a Worker** ([SM24](SM24_WEB_DEPTH_HANDOFF.md)):
  tigermonkey's overview shows the site and its Worker
  (`tigermonkey-multiplayer`). The Worker's inside shows `GameRoom`, and the
  site's inside shows `index.html` as a web page.
- [ ] **Swift apps** ([SM23](SM23_SWIFT_REFERENCES_HANDOFF.md)): pixel-pane's
  overview shows its outside packages (Sentry, Sparkle, SwiftTerm,
  TelemetryDeck's SwiftSDK). Opening the app goes straight to its folders,
  with "uses" arrows between them. The ⓘ popover no longer has a
  compiler-evidence control.
- [ ] **Large repository:** the "Partial map" line shows, and says why (files
  over 1 MiB, named, or past the 25 MiB in all). Pan and zoom stay smooth, and
  Atlas's CPU use is low at idle. ([SM21](SM21_PARTIAL_MAP_HANDOFF.md))
- [ ] **Atlas itself** maps without "Partial map": its vendored layout bundle
  no longer counts. ([SM21](SM21_PARTIAL_MAP_HANDOFF.md))

## Workspace Cleanup — [CL plan](CLEANUP_PLAN.md), [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [R1](R1_CLEANUP_HANDOFF.md)

- [ ] **At a glance:** the window opens with one number ("32.5 GB can be
  freed") and one **Free …** button that works without ticking anything first.
  No intro paragraph.
- [ ] **The list:** "Can be freed" (largest first, with sizes) and "Kept"
  (each row says why: unmerged commits, uncommitted changes…). Running tasks
  aren't listed; a line below says how many are still running. Removed tasks
  aren't listed.
- [ ] **Details:** a selected workspace starts with one sentence saying why it
  can be freed or is kept, then its size and the ignored files removed with it.
  The folder path, the branch it was checked against and "Check against
  another branch" are under Details.
- [ ] **Free:** the confirmation names the size and build output, and its
  Delete Workspaces button stays disabled until "Editors and terminals using
  these folders are closed" is ticked. Afterwards the window reports the space
  freed; in the project, `git worktree list` and `git branch` no longer show
  those tasks. Kept ones keep their files.
- [ ] **… menu:** Check Older Tasks… asks once, then they are checked; Delete
  History of N Cleaned Tasks… removes them after confirmation.
- [ ] **After a merge:** with the task stopped, the Changes tab's merge result
  shows "Free This Workspace…"; it opens the window on that task.
- [ ] **Removing a task** whose work is merged offers "Also delete its
  workspace (size)"; unticked, the workspace stays.
- [ ] **Removing a project** with merged finished tasks offers "Clean Up and
  Remove"; afterwards its `.git` has no `atlas-iso` or `atlas-operation.lock`
  once no workspace is left.
- [ ] **Remove All Atlas Data…** (Atlas menu): with a running or kept task it
  lists them and changes nothing; otherwise it removes everything and quits.
  Try it only with disposable projects and a private data folder.

## Resilience — [UI7](UI7_RECONNECT_HANDOFF.md), [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [UI19](UI19_OFF_MAIN_HANDOFF.md), [UI12](UI12_POLISH_HANDOFF.md)

- [ ] **Reconnect:** quit the private app's `atlas-runtime` in Activity
  Monitor, then click Reconnect. Tasks, the map and history come back.
- [ ] **Missing folder:** rename a disposable project's folder. The header
  and navigator say Atlas can't find it, with no Retry.
- [ ] **Hidden window:** close or minimize the window during a task, then
  reopen it. Changes are current within a few seconds.
- [ ] **Adding bad folders:** a non-Git folder, then an empty repository.
  Each gets a plain message.
