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

## Changes and merging — [UI11](UI11_WORKFLOW_HANDOFF.md), [UI15](UI15_KEYBOARD_HANDOFF.md), [UI17](UI17_IDLE_CHURN_HANDOFF.md), [UI12](UI12_POLISH_HANDOFF.md)

- [ ] **A narrow Changes tab** (the default inspector width) shows a
  scrollable file list above the preview.
- [ ] **Uncommitted work:** Check Merge shows the commit guidance, with
  separate wording for running and stopped tasks.
- [ ] **Merge…:**
  - Return confirms;
  - a stopped task's sheet says "The task keeps its workspace";
  - the sheet looks right in Light appearance.

## The systems map — [UI13](UI13_MAP_POLISH_HANDOFF.md), [UI15](UI15_KEYBOARD_HANDOFF.md), [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [UI8](UI8_NAVIGATOR_HANDOFF.md), [SM17](SM17_MEASUREMENTS_HANDOFF.md)

- [ ] **One-system projects** ([SM19](SM19_OPENING_VIEW_HANDOFF.md)):
  - paloma-data opens on its folders;
  - pixel-pane opens on `PixelPane/PixelPane`'s folders;
  - tigermonkey opens on the repository's inside, with its package beside
    the folders;
  - Back shows the one card, and folder cards say "N source files".
- [ ] **All, Interactions, Dependencies** ([SM20](SM20_CONNECTIONS_VIEW_HANDOFF.md)):
  - the map opens on All with both kinds of arrows, and the counts match what
    is drawn;
  - dependency arrows read lighter;
  - choosing an empty filter says so;
  - in a narrow header the control is a small menu.
- [ ] **Navigation:**
  - opening a system: double-click, the chevron, or Return after clicking
    the card. Nothing is typed or started in the composer.
  - going back: ⌘[, Back, breadcrumbs, and Back with nothing selected;
  - View → Open Selected System and Fit Map.
- [ ] **Opened systems are rectangles:** open a system with many unconnected
  children, such as a structure-only repository's root package. Its cards form
  a grid, not one tall column. One with connections keeps clear arrows.
  ([UI21](UI21_FOCUS_GRID_HANDOFF.md))
- [ ] **Agents on the map** ([UI22/UI23](UI22_UI23_AGENT_ACTIVITY_HANDOFF.md)):
  - two running tasks with no selected systems show two cards in the lane,
    oldest on top, each with its own line; clicking one opens its terminal;
  - with a few agents in one project, the cards and lines stay readable and
    Fit frames them;
  - ask Claude Code and Codex to read a few files: the system holding each
    file lights up briefly within about a second of the command finishing,
    and its eye count goes up. The agent card says "Read N";
  - an old read never lights up when the map first appears or a card scrolls
    into view.
- [ ] **Header at 1120 × 720 with both side panes open:** the project name,
  context menu and ⓘ stay visible, and the connections control is a small
  menu (below 570 pt).
- [ ] **Outline, with VoiceOver on:**
  - arrowing through it, including into an expanded system, leaves the map
    and the list in place;
  - Return opens the selected system;
  - the compact connections menu reads "Connections: All connections" (or
    the chosen filter with its count), and its items carry the counts.
- [ ] **Inspector:**
  - "Open …" fits the opened view;
  - the expand and close buttons work, and so does Escape;
  - evidence and "Show source" work.
- [ ] **All Projects with three or more projects, zoomed out:** headers don't
  cover cards. A failing project still shows its Retry.
- [ ] **Navigator:** expanding a project lists its systems, and choosing one
  focuses it.
- [ ] **Atlas's own launch arrow** ([SM26](SM26_LAUNCH_CHAIN_HANDOFF.md)):
  Atlas's map shows `atlas → atlas-runtime` under Interactions again, and its
  inspector evidence walks the lookup, the tuple assignment, the `let`
  declaration and the `RuntimeClient(executable:)` call.
- [ ] **A data tool with Supabase** ([SM25](SM25_DOCKER_SUPABASE_HANDOFF.md)):
  paloma-data's overview shows its Python package, its image (packaging the
  package, labelled `/app/src`) and its Supabase project. Opening Supabase
  shows six functions beside Postgres, and the inspector lists Postgres's
  tables.
- [ ] **Read everything** ([SM27](SM27_LIMITS_HANDOFF.md)): Map coverage (ⓘ)
  shows the checkbox, what it changes, and the last map's time and memory.
  Turning it on maps the project again. The choice is kept after quitting
  Atlas, and after removing and re-adding the folder. A repository with more
  than 50,000 files says how to turn it on, and its ⓘ button shows even
  without a map.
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

## Workspace Cleanup — [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [R1](R1_CLEANUP_HANDOFF.md)

- [ ] **The list:** rows show the project, agent and status, plus "Removed"
  for tasks removed from the task list.
- [ ] **Explanations** read sensibly for:
  - an eligible workspace;
  - an unmerged one;
  - one with `node_modules` or build output.

  Technical details expands.
- [ ] **Deleting:** an eligible disposable workspace is deleted after
  confirmation. Refused ones keep their files.

## Resilience — [UI7](UI7_RECONNECT_HANDOFF.md), [UI16](UI16_CLEANUP_STATES_HANDOFF.md), [UI19](UI19_OFF_MAIN_HANDOFF.md), [UI12](UI12_POLISH_HANDOFF.md)

- [ ] **Reconnect:** quit the private app's `atlas-runtime` in Activity
  Monitor, then click Reconnect. Tasks, the map and history come back.
- [ ] **Missing folder:** rename a disposable project's folder. The header
  and navigator say Atlas can't find it, with no Retry.
- [ ] **Hidden window:** close or minimize the window during a task, then
  reopen it. Changes are current within a few seconds.
- [ ] **Adding bad folders:** a non-Git folder, then an empty repository.
  Each gets a plain message.
