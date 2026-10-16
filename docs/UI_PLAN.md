# Atlas UI — overview and improvement plan

October 14, 2026. The user asked for "a proper UI plan and overview" once the
map work was complete, and then for "the entire UI for the application [to be]
as good as it can be". Agents implement and verify each change in code, tests
and builds. Screenshots and app automation are denied in this environment, so
**visual acceptance stays with the user**. Every item below is pending their
look unless they record otherwise.

## Overview: what the app is today

**One window**:
- forced dark appearance;
- minimum 1120 × 720, default 1360 × 850;
- unified toolbar;
- a menu-bar extra;
- keeps running after its window closes.

Quitting with running agents asks whether to keep Atlas running or stop them.

```
┌──────────── toolbar: ☰ · scope picker · Find · status · Attention · Layout · … · New task ────────────┐
│ Navigator (256)        │ Systems map canvas                         │ Inspector (440)                  │
│  [Projects | Agents]   │  header: back · breadcrumbs · lens · ⓘ     │  map selection: what it is,      │
│  projects + areas      │  cards, ports, edges, agent tokens         │  contains, connects, evidence    │
│  or chats (Running,    │  outline panel (300) · zoom/fit            │  or a session: Terminal | Changes│
│  Recent, Drafts)       │                                            │  (diff, merge check, merge)      │
│  quick composer        │                                            │                                  │
└────────────────────────┴────────────────────────────────────────────┴──────────────────────────────────┘
```

| Flow | Path today |
| --- | --- |
| Add a project | ⌘O, the toolbar, the navigator's +, or the empty state → folder panel |
| Start a task | The quick composer, which is **Claude only**. The New Task sheet runs Claude, but **saves a draft** for any other agent; that draft is launched from the Drafts list in a second sheet. |
| Work with an agent | Select it → the Terminal tab (⌘1). The attention inbox jumps there too. |
| Review and merge | The Changes tab (⌘2) → Check merge → Merge… → confirmation |
| Stop, remove | The actions menu (stop has no confirmation); ✕ or the context menu removes a chat |
| Clean a workspace | File → Workspace Cleanup… (also in the menu-bar extra) |
| Navigate the map | Click, double-click or Return to enter; ⌘[ to go back; drag to pan; + / − / F; the outline; Find (⌘F) |

## What needs work

1. **Starting work is uneven.**
   - The composer and the sheet are hardwired to Claude: Return runs Claude
     but saves a draft for Codex.
   - The sheet offers an "Other terminal agent" choice that isn't a real agent.
   - Missing Git, Claude or Codex is discovered once, at connection, with no
     Rescan. Git is never checked before use.
   - A slow launch used to stop every agent. This is fixed (UI1).
2. **A dead runtime is a dead end.** "Disconnected" offers no way to
   reconnect except restarting the app.
3. **Developer language reaches users**, for example:
   - "Rebuild Atlas using Xcode", "Update Atlas to map your projects";
   - "…unavailable with this runtime";
   - "Map revision", "generation N", "Opaque file identity";
   - raw state names, and a hooks path written as `/hooks`.
4. **Inconsistent words and casing.**
   - The same thing is called an Agent, a Chat, a Task or a Session.
   - Menus mix "Add Project…" and "Add project…".
5. **Two map models side by side.** The navigator lists *legacy areas* under
   each project, while the canvas and Find use the *systems map*. The legacy
   inspector tells users to "choose another from Search", which can't find
   areas.
6. **Keyboard and readability gaps.**
   - Fixed sizes: 13 pt terminal, 9–12 pt labels, with no text-size control.
   - ⌘[ and F work only when the canvas has focus, and ⌘[ isn't in a menu.
   - Escape doesn't close the session inspector.
   - ⌘F and ⌘P do the same thing.
   - The launch, cleanup and merge sheets don't use the app's theme.
   - Some colors bypass the theme tokens.
7. **Identity and help.**
   - No app icon.
   - No About credits or license notices.
   - No Help entry point, and every internal handoff is copied into the app.
8. **Dead code** (`AgentsView`, `ChangesView`, `BuildPlanView`,
   `GlobalAgentDock`, demo state) carries stale copy, such as "merging remain
   planned".
9. **Small defects.**
   - Three "Open workspace" controls in one inspector.
   - A selection kind that renders nothing.
   - Raw `state.rawValue.capitalized` labels.

## Plan

One bounded change at a time, each with tests where the logic allows (logic
moves into AtlasCore so it can be tested), a private Debug build, one light
fresh review, then a merge. The order puts release blockers and first-use
friction first.

| # | Change | Result | Status |
| --- | --- | --- | --- |
| UI1 | **Launch containment** | A slow launch times out locally, refuses a duplicate and never stops other agents. | **Done**, `b9f6fc9` ([handoff](R2_LAUNCH_TIMEOUT_HANDOFF.md)). Every ordinary request now times out locally; a 120 s watchdog catches a hung runtime. |
| UI2 | **Tools check and Rescan** | The runtime reports Git (Command Line Tools) and each agent on request. New Task and the launch sheet show what's missing, with install or login guidance and a Rescan button, before anything is created. | Implemented ([handoff](UI2_UI3_TOOLS_AND_START_HANDOFF.md)); **Done**, `572bb21` |
| UI3 | **One way to start a task** | The composer and sheet get a real agent picker (Claude Code, Codex; missing ones shown disabled). The last choice is remembered, and Return and Run mean the same thing for both. Codex launches directly in its supported mode. "Other terminal agent" moves to the advanced launch sheet only. | Implemented with UI2; **Done**, `572bb21` |
| UI4 | **Words people understand** | Every developer-only string is replaced with plain guidance. One vocabulary: a *task* is the unit, an *agent* is Claude Code or Codex. macOS title case in menus. State labels are mapped, not raw. | Implemented ([handoff](UI4_COPY_HANDOFF.md)); **Done**, `572bb21` |
| UI5 | **Identity, help and notices** (**Done**, `69cedd5`, [handoff](UI5_IDENTITY_HANDOFF.md)) | An app icon. About credits with the third-party notices (SwiftTerm, ELK, the Rust crates, the catalog). A Help menu opening the bundled user guide and support route. Only the curated user docs are bundled. | Planned |
| UI6 | **Keyboard, readability and consistency** | Terminal text size (bigger, smaller, reset) that persists. ⌘[ Back and map Fit as menu commands that work from anywhere. Escape closes inspectors. One Find shortcut. Every sheet themed. All colors from tokens. No duplicate controls. | Implemented ([handoff](UI6_KEYBOARD_HANDOFF.md)); **Done**, `572bb21` |
| UI7 | **Reconnect** | When the runtime stops, the status shows a Reconnect action that starts it again and restores the session list, without touching workspaces. | Implemented ([handoff](UI7_RECONNECT_HANDOFF.md)); **Done**, `572bb21` |
| UI8 | **One map model in the navigator** | A project's rows in the navigator list its top systems from the systems map (selecting one focuses it on the canvas). The legacy area list and its inspector copy go. | Implemented ([handoff](UI8_NAVIGATOR_HANDOFF.md)); **Done**, `572bb21` |
| UI9 | **Remove dead UI code** | Unreferenced views and demo state are deleted, so stale copy cannot come back. | Implemented ([handoff](UI9_DEAD_CODE_HANDOFF.md)); **Done**, `572bb21` |
| UI10 | **First run** | With no projects, the main area shows three steps: add a project, check tools (from UI2), start a task. | Implemented ([handoff](UI10_FIRST_RUN_HANDOFF.md)); **Done**, `572bb21` |

### Audit round (October 14)

A fresh end-to-end UI audit found 15 remaining defects. They were fixed in
four reviewed changes, all integrated at `9e99e27`:

| # | Change | Handoff |
| --- | --- | --- |
| UI11 | Task safety: confirm before removing unmerged or stopping tasks; commit guidance for running and stopped tasks; the composer clears after More Options…; honest Custom executable | [UI11](UI11_WORKFLOW_HANDOFF.md) |
| UI12 | Themed confirmations; plain first-run, timeout and pane errors; readable kind and state names; consistent casing | [UI12](UI12_POLISH_HANDOFF.md) |
| UI13 | No retired inspector link; a header that fits narrow canvases, with accessible compact lens icons; refits after lens and inspector navigation; Back with nothing selected; map inspector close controls | [UI13](UI13_MAP_POLISH_HANDOFF.md) |
| UI14 | A user-only Atlas Help, checked line by line against the code; the menu-bar actions open the window first | [UI14](UI14_HELP_HANDOFF.md) |

A second audit, on keyboard and VoiceOver use, edge states and dead code,
found 10 more defects (4 major). They were fixed in two reviewed changes,
integrated at `d4b4289`:

| # | Change | Handoff |
| --- | --- | --- |
| UI15 | Keyboard and VoiceOver: the map outline no longer changes the map while you move through it, and Return opens; a click on the map takes the keyboard; View → Open Selected System; Tab leaves the instructions box; Return confirms a merge | [UI15](UI15_KEYBOARD_HANDOFF.md) |
| UI16 | Workspace Cleanup explains each result with a safe next step (never forcing), and its list shows projects; long titles limited; a missing project folder is named; busy task menus disabled; All Projects headers sit above their scenes | [UI16](UI16_CLEANUP_STATES_HANDOFF.md) |

A third audit measured responsiveness at realistic scale (15 projects, 300
tasks, a 2,000-file change set) and found 10 problems, 5 of them major. The
majors and most minors were fixed in three reviewed changes, integrated at
`8c9c47c`:

| # | Change | Handoff |
| --- | --- | --- |
| UI17 | No idle redraws: the refresh, activity, changes and diff reads publish only real changes; a lazy file list in a narrow Changes tab | [UI17](UI17_IDLE_CHURN_HANDOFF.md) |
| UI18 | Legacy area graphs only on demand (no 5 s graph polling of every project, no file pages or attribution rebuilds); overlaps from change lists | [UI18](UI18_LEGACY_POLLING_HANDOFF.md) |
| UI19 | Polled replies and terminal output decoded off the main actor; background reads paused while no window shows; 5,000-line scrollback | [UI19](UI19_OFF_MAIN_HANDOFF.md) |

| UI20 | The composer is its own view with observed text: typing redraws only it, and its draft survives the Tasks list being hidden (audit #10), integrated at `92e0fad` | [UI20](UI20_COMPOSER_HANDOFF.md) |
| UI21 | Opened systems lay out unconnected cards as a grid, not one tall column (user report, October 14): ELK layout profile 2 | [UI21](UI21_FOCUS_GRID_HANDOFF.md) |

**For the user:** [UI_ACCEPTANCE_CHECKLIST.md](UI_ACCEPTANCE_CHECKLIST.md)
gathers every pending visual check from UI1–UI21 and SM17 into one pass of
about 20–30 minutes.

**Known limit:** Workspace Cleanup refuses every workspace of a project that
tracks symbolic links, such as the FastAPI template and ripgrep. That is the
runtime's conservative R1 rule.

**Not planned for v1:** a light theme, Dynamic Type across the whole app
beyond the terminal and diff text-size controls, a settings window, and
telemetry.

## What the user should look at

After each change, the user's checklist in [WORKTABLE.md](WORKTABLE.md) gains
the visible part. The essentials:
- start a task with each agent from the composer;
- the tools check, with Claude temporarily renamed;
- the text-size commands;
- the icon in the Dock;
- About and Help;
- Reconnect, after quitting the runtime from Activity Monitor;
- the navigator's systems;
- the first-run screen in a fresh data folder.
