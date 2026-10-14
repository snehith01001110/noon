# UI4 — words people understand: handoff

**Result:** the app speaks one vocabulary and gives plain guidance instead of
developer language.

## Vocabulary

- **A task is the unit:** the Tasks tab, the Tasks list, Search tasks, "Start
  a new task", Open Task, Remove Task, and Stop and Remove Task…, plus the
  "Task Terminal" and "Task Changes" menu items, task details and the task's
  workspace and branch.
- **An agent is Claude Code or Codex.**
- **"Chat" is gone,** since task creation already said "task" in five places.
  The user has said "chat" in their own requests, so this is easy to reverse
  if they prefer it.
- **macOS title case** for menu items and buttons: Add Project…, New Task,
  New Task…, Save Draft, Check Merge, Check Again.

## Developer language replaced

| Was | Now |
| --- | --- |
| "The bundled Atlas runtime is missing. Rebuild Atlas using Xcode." | "Atlas is missing a part it needs to run tasks. Reinstall Atlas from the download." |
| "This runtime can’t build systems maps / Update Atlas to map your projects." | "This copy of Atlas can’t map projects / Reinstall Atlas from the download…" |
| "…unavailable with this runtime", "This runtime does not support workspace cleanup", "…the architecture map" | "This copy of Atlas can’t …. Reinstall Atlas from the download." |
| "Runtime unavailable" | "Atlas isn’t connected to its task service. Reopen Atlas to reconnect." |
| "The runtime is not connected" / "isn’t connected" | "Atlas isn’t connected to its task service yet." |
| "Connecting to the runtime…" | "Connecting…" |
| "Native layout" | "Basic layout", with help text "Atlas couldn’t arrange this view in time…" |
| Coverage "Full map, generation N" | "Full map · N items, M connections" |
| Coverage "web_imports · partial · 0 declared" | "JavaScript and TypeScript imports · partial · 0 found" |
| `state.rawValue.capitalized` in cleanup | the session's status label |
| "Review and trust the Atlas hooks in /hooks" | "In its terminal, type /hooks to review and trust Atlas’s hooks…" |
| "Atlas · Local runtime" (menu-bar extra) | "Atlas" |
| The runtime's "open it in Agents" | "open it from the Tasks list" |

## Plain explanations

`AtlasIssue` moved to AtlasCore (`UserText.swift`) so it can be tested. It
also explains UI1's new states:
- busy ("…taking longer than expected", or a refused repeat);
- hung (the watchdog);
- "Runtime is disconnected".

`ArchitectureCoverageText` names the analyzers and coverage statuses.

## Checks

- Core 220, including `UserTextTests`.
- `test_runtime.py` and `test_task_scope.py`, with their message
  expectations updated.
- The private Debug build succeeds.

## User checks (pending)

The new wording throughout: the Tasks tab, menus, the coverage popover and
"Basic layout".

## Review

One light fresh review of `ab1ae59` found 1 major, repaired with its minor
findings (the commit after UI7 on this stack).

- **The major:** the busy explanation ("It will finish this when it catches
  up") also covered requests that were refused and never sent ("Too many
  pending runtime requests"), and launches, which can still fail.
  - **Now:** it applies only to a sent request the runtime will still apply,
    and to a repeated poll.
  - A refused request says "didn’t accept this request. Wait a moment, then
    try again".
  - The launch message is shown as is.
- **Minor findings, also fixed:**
  - "…isn’t connected to its task service yet" now says Atlas is still
    connecting, not that it lost the connection.
  - The basic-layout help covers every fallback cause.
  - Coverage `supported` reads "no gaps found", and `structure` reads
    "Folders".
  - The remaining visible "session" wording is gone: the quit alert ("Keep
    your tasks running?", "Stop Tasks and Quit"), the menu-bar count, Find,
    overlap labels, the task actions label, the terminal's accessibility
    label ("Task terminal"), and history wording. So is "chat" in the user
    guide.
  - Title case for the remaining menu items: Refresh Maps, Show Tasks, Show
    on Map, Show Project on Map, Reveal Workspace in Finder, Confirm Project
    Folder…, Add Project…, New Task in This Area….
  - The Codex hooks hint ends "…so Atlas can start observing".
  - `MAP_SUPPORT_MATRIX.md` says "Basic layout".

**After:** Core 222 (the tests now pin both the refusal and the launch
cases); Terminal 25; the private Debug build succeeds.

**Confirmation:** **PASS**. Its two leftovers were fixed in UI10's commit: Add Project while disconnected points to Reconnect, and "Show Tasks" is title-cased.

**Integrated:** merge `MERGE_UI_STACK`.
