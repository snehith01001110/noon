# L05.C1 — Project navigator context menu

Explicit user request: revise the project-folder right-click menu to offer useful, familiar actions and explain removal restrictions. This is a bounded UI follow-up to L05. The broader campaign and paused A22 remain paused.

Model: `[model:gpt-6.1-sol] [effort:high]`, standing user-declared campaign override; active parent model/effort not established by session metadata. Fresh independent no-history reviewer required before integration.

## Contract

- Lead with New task…, Show tasks and Show on map, targeting the clicked project.
- Reveal in Finder selects the source folder; Copy path copies its literal path.
- Group Edit areas…, Collapse/Expand on map and Refresh map in a Map submenu.
- Remove from Atlas… opens a confirmation for unreferenced projects or an explanation for draft/session blockers. Stopped/removed history remains protected by the existing runtime foreign keys. No hide-project feature, destructive workspace cleanup or runtime changes.
- Show tasks filters drafts/live/history/removed by exact project identity, exposes the project filter and offers Show tasks from all projects. Global session ownership, terminals and attention remain intact. New task in the scoped Agents list uses that project. Existing Show Tasks keyboard command clears the project filter.
- Drafts can be removed through their context menu, making the draft-only removal explanation actionable. The draft operation is existing metadata removal.
- Build/play must use the reviewed change after integration; never interrupt or relaunch the running production app.

## Implementation

`Atlas/Views/ContentView.swift`: grouped menu, targeted actions, per-project task-list filter, removal alert/confirmation, draft menu.
`Core/Sources/AtlasCore/WorkspaceState.swift`: pure exact-identity task query and removal explanation.
`Core/Tests/AtlasCoreTests/WorkspaceStateTests.swift`: behavioral identity/removed-history coverage and removal restrictions across session states.

## Acceptance and evidence

Evidence: `build/L05C1Evidence/`; review: `build/L05C1ReviewEvidence/`.

Required: targeted Core/model/layout checks; full candidate regression with verified migration archives; separate signed private Debug build and embedded runtime checks; isolated native menu/target/blocked+unblocked removal, same-name project scoping, draft removal, collapse/refresh, task-sheet target, keyboard/clear-filter and session continuity; fresh independent source/evidence review. Record actual statuses below. Compilation or screenshots alone do not close this contract.

Status: implementation complete, gates in progress. No integration/Current promotion or application launch yet. A22 remains on its own branch.

User steering: stop UI testing; user will test manually. Own isolated test app63218 was SIGTERM-stopped; no production app action. No further automated UI actions authorized. Native checks are partial, not accepted: revised menu AX, blocked-removal alert, same-name A/B scoped task lists, and actual own Shell heartbeat started. Private cb7 build/strict signature and stable Core121/121 plus layout/graph checks pass; fresh source/model review PASS under build/L05C1ReviewEvidence (independently121 no skips plus fixture/race checks). Original overlapping embedded runtime checks failed and remain retained; stable sequential checks passed, first failures are not acceptance evidence. Full original regression session81684 still runs; source/automated acceptance and final review binding remain before local integration. Manual checks: menu grouping and New task target, Show tasks/clear filter, Finder/copy path, Map submenu, blocked and unreferenced removal confirmation, draft-only removal, normal session continuity.


## Superseded by explicit C2 request

The user subsequently requested inactive projects be removable and removed chats disappear, plus the chat composer/click/trackpad/drag/packing improvements. [L05.C2](L05C2_HANDOFF.md) supersedes the original removal restriction and Removed-list contract above. C1 full regression completed exit0 (`build/L05C1Evidence/baseline-exit.txt`) at its original cb7 freeze. C1 and reviewed C2 source are locally integrated together; UI acceptance belongs to the user. No further UI testing is authorized.
