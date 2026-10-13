# SM09 — Agent overlay on the redesigned map — October 13, 2026

Result: running and finished sessions show on the systems map.
- Each drawn system gets a badge: its changed files (from path ownership), the
  reads and edits observed where activity exists, and whether a task requested it
  as context.
- Session cards sit in a lane beside the projects, at the height of the system that
  owns their task's requested context (the project when none), with a leader line.
- Files the current scene doesn't draw count on the project header.
- Badges and cards are drawn over the scene and never change its geometry.

Ticket: [execution plan §SM09](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**`Core/Sources/AtlasCore/ArchitectureOverlay.swift` (new, pure):**
- **`ArchitectureOverlaySession`:** a session's changed, read and edited files as
  raw path bytes, decoded from review and activity file IDs (unsafe IDs
  rejected); its requested-context area keys (`dir:<suffix>`, from a legacy area
  ID without the project); and its attention flag.
- **`ArchitectureOverlay.build`:** attributes each file to the drawn node (card,
  port or focus group) of its owner, or of the owner's nearest drawn ancestor.
  - **Ownership:** the publication's `ArchitectureOwnershipIndex`, which matches
    `owner(of:)`. No membership paging.
  - **Project counts:** a file owned only by the repository, or by an entity
    outside the scene, counts on the project (`outside`).
  - **Counts:** distinct files per node and kind, sessions in ID order, and
    attention.
  - **Anchors:** a session anchors to the drawn node of the first requested area
    that resolves through `legacy_area_key`. It shows `requestedBy` on that node.
  - **Determinism:** independent of session order.
- **`ArchitectureAgentLane.place`:** cards at their anchor's height, pushed down
  only to avoid overlap, in a lane right of every project.

**App:**
- **`ArchitectureMapController`:** keeps an ownership index per publication and
  builds `overlay(projectID:sessions:)` for the current scene.
- **`WorkspaceCanvasView`:**
  - Builds each project's overlay sessions: changes from `SessionReviewModel`,
    reads and edits from the retained activity observations (only those that
    belong to the session), and requested scope from the session.
  - Cards and focus groups show `ArchitectureAgentBadge`: changed files,
    reads/edits, a requested-context mark, and amber for attention.
  - Session cards are one per project and anchor, placed by
    `ArchitectureAgentLane` with a leader line to the anchor. The world bounds
    include them, so fitting frames them too.
- **`ArchitectureMapHeader`:** shows the project's out-of-view activity.
- The Attention inbox and the dock are unchanged.

## Checks

| Check | Result |
| --- | --- |
| New Core tests (`ArchitectureOverlayTests.swift`, 3) | Pass |
| Full Core `swift test` | 199 passed |
| `scripts/test_architecture_map.sh` (extended with the overlay) | PASS |
| Private Debug build (`build/SM08/DerivedData`) | `BUILD SUCCEEDED`; codesign OK. Not launched |

The Core tests cover, on the real Atlas structure publication:
- **Overview:** one changed file under `Core/Sources/AtlasCore` from two sessions
  badges the AtlasCore package card, counted once, with both sessions, the read,
  and attention. A docs change counts on the project.
- **Focus:** inside the package's focus scene, the same change badges the
  AtlasCore target card.
- **Order:** reversing the sessions gives an identical result.
- **Requested context:** a source-group area anchors the session to the AtlasCore
  card and marks `requestedBy`. Unknown keys are skipped, and no context means the
  project.
- **File IDs:** unsafe ones are refused.
- **Lane:** cards don't overlap, the earliest anchor keeps its height, and a far
  anchor isn't pushed.

Sessions: the overlay only reads review snapshots, retained observations and
session records. It touches no session, provider, permission or scope state, and
the existing session, coordinator and recovery suites are unchanged.

## Deviation

The plan says to replace membership-page attribution. The map now uses ownership
lookups only. The legacy `WorkspaceAttribution`, with its membership paging, still
feeds three things until SM13 removes the legacy area views:
- the sidebar's "workspace-only changes" indicator;
- `LiveChangesView`'s potential-overlap warning;
- the legacy area inspector.

## Limits

- Observed reads and edits count only retained observations, as before.
- An agent card groups the sessions sharing one anchor (a menu when there are
  several).
- User acceptance of the overlay is pending, with SM08's map acceptance.
