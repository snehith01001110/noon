# L05.C2 — Chat sidebar and map usability

Explicit October 11 follow-up, superseding C1's removal restriction. Broader launch campaign/A22 remain paused. User explicitly prohibits UI testing and takes manual acceptance. No app launch, UI automation, production interruption, or remote push is authorized here.

Standing user-declared GPT-6.1 Sol / High override applies; parent model/effort not independently established. Independent source review required before local integration, using a fresh no-history reviewer configured Sol / High. Parent owns edits.

## Requested behavior

- Removed chats disappear; no Removed collection or restore actions in the application UI.
- Only preparing/running/stopping tasks block project removal. Inactive chats/drafts do not. Preserve source files, ISO workspaces, session identities and baselines.
- Compact chat-style Running/Recent lists; bottom task composer with explicit project, Claude launch using the existing provider path, Cmd-Return, and Options for other providers/target areas. Clear submitted text only after successful launch.
- Full padded project/area/chat row hit regions and larger icon controls.
- Trackpad pan and pinch work over map cards via a window/visible-canvas-scoped event monitor, removed when detached. Sidebar, other windows and sheets retain their events.
- File-area drag takes priority over button selection and uses the canvas coordinate space for correct zoom-scaled movement.
- Removing projects compacts whole remaining groups without disturbing relative area placement. Arrange → Tidy projects repairs existing gaps; Arrange file areas remains explicit.

## Implementation boundaries

`project.remove` checks active tasks in a database transaction. Unreferenced projects retain existing hard-unregister behavior. Projects with history/drafts receive a metadata visibility marker; their sessions become removed from presentation and lose attention flags. Snapshot omits those projects/drafts, retaining archived session records for ownership/history. New launches/draft saves reject removed projects. Explicitly adding the source again clears the marker and retains identity; removed chats remain removed. No schema migration, source/workspace deletion, session stop, or process restart happens when a project is removed.

Workspace state clears a removed chat selection without filtering the runtime session collection. Project packing includes unloaded saved positions and occurs only on removal or explicit Tidy. Source removal/menu/filter behavior from C1 remains except where superseded above.

## Verification and handoff

Evidence: `build/L05C2Evidence/`. Signed private Debug build and Core suite pass (122 discovered, five optional integration fixtures skipped without environment). Targeted runtime protocol checks in disposable repositories cover live blockers, inactive removal, retained files/output, persistence/re-add identity, draft visibility/launch guard and unreferenced graph-cache identity. First targeted run stopped its fixture while still preparing and expected only stopped/exited; corrected fixture waits for running before stopping, original failure retained. Final repaired source `277949b`: signed private Debug/signature PASS; Core122/122 with embedded current runtime and hash-verified previous capability runtime PASS, no skips; focused runtime protocol5/5 PASS. Independent fresh reviewer `/root/l05c2_review` passed `7f6c288` plus `277949b`, closing the single project-row padding finding. Report: `build/L05C2ReviewEvidence/review.md`; bound build evidence: `build/L05C2Evidence/verification.json`. The earlier C1 full suite separately completed exit0 at cb7; it does not certify C2. No broad C2 regression or UI acceptance is claimed.

No UI testing performed for C2. User manual checklist: remove finished chat; remove project with only finished/removed chats; start task from bottom composer; click blank portions of navigator rows; pan across cards and pinch; drag an area at multiple zoom levels; remove a middle project and inspect spacing; use Arrange → Tidy projects for an existing gap. Xcode Play must use `atlas.xcodeproj`, `atlas` scheme, My Mac and current checked-out source. Existing running app is left untouched.


## Delivery

Reviewed source is integrated into local `main`; completed task branch can be removed after fast-forward. Worktable and log are updated. Xcode Play builds this source (atlas → My Mac, project-local build/XcodePlay derived data); user stops the existing run and presses Cmd-R. Production was neither launched nor stopped. build/Current remains separate accepted A21; paused A22 and evidence worktrees remain preserved.
