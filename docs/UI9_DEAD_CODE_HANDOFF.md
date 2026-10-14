# UI9 — remove dead UI code: handoff

**Result:** views and demo state that nothing displays are gone, so their
stale copy cannot come back:
- the "merging remain planned" build plan;
- "⌘⇧A opens this list";
- a fake "payments" demo with invented agents.

**Removed:**
- `Atlas/Views/WorkspaceViews.swift` (`AgentsView`, `ChangesView`,
  `BuildPlanView`), with its project-file entries;
- the unreferenced `LiveSessionsView` and `LiveChangesView` structs;
- in `GlobalAgentDock.swift`, the `GlobalAgentDock` view, its rows, task
  search and previews. `GlobalAgentDockItem` stays, since the app uses it;
- in the store, `AtlasSection` and `section` (written, never read),
  `AgentState`, `AgentSession`, `CodeArea`, `demoSessions`, the demo
  `areas`, `selectedAgentID`, `selectAgent` and the demo `sessions` and
  `selectedAgent`.

`AtlasProject.demo` stays: it is the "no project selected" value
throughout.

**Checks:** the private Debug build succeeds, with no new warnings in the
touched files; `plutil -lint` passes. There is no behavior change, because
every removed symbol was unreferenced, or written and never read.

## Review

One very light fresh review: **PASS**. Every removed symbol was unreferenced, or written and never read. Its nits were applied: the doc comment on `SessionChangesContent` is restored, and the now-unused preview initializer is removed.

**Integrated:** merge `MERGE_UI_STACK`.
