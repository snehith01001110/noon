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

## Review

One light fresh review of `40d40b3` found three majors, all repaired. It
confirmed:
- the area-key mapping (it matches the Rust legacy parts and `TaskScope`);
- deduplicated, order-independent counts;
- lane placement and leader-line coordinates;
- read-only safety.

1. **Nested packages got the wrong card, or the header.**
   - Cause: the SM06.0/SM06.1 runtime `reparent_groups` only moved groups that
     the repository contained. A package's own root folder nested under a covering
     directory group kept that group as its container. That affected
     `packages/element` under `packages` (49 excalidraw groups), and
     `Runtime/vendor/iso-code` under `Runtime/vendor`.
   - Effect: changes inside such packages went to the header or to the outer
     package's card, and their requested areas didn't anchor.
   - Repair: `reparent_groups` now moves every source group under the deepest
     package that covers it, whenever that package is deeper than the group's
     current container. Packages are looked up through an index of package roots
     by path prefix, which stays linear.
   - The package focus scenes now contain their own folders too.
   - Tests:
     - Rust `nested_package_roots_move_under_their_package`.
     - Swift `nestedPackagesReceiveTheirOwnFiles`: the excalidraw element file
       and area, plus the Atlas vendored iso-code and SwiftTerm files.
   - The four structure fixtures were regenerated from the repaired runtime.
2. **Untracked new files were dropped.** Review IDs of untracked files carry an
   `untracked:` prefix, which is now stripped (test
   `untrackedReviewFileIDsAreFiles`).
3. **Overlay cost grew with entities × distinct owners.** Each ancestor walk
   rebuilt the whole scene scope. The overlay now builds the scope once per build.
   The reviewer measured the same work dropping from 12–748 ms to 0.4–4.4 ms.

After the repairs:
- Rust 209; clippy clean. Oracles: 17 pass, 1 skipped.
- Core 201.
- Cross-process check: 392 identical files. The controller test passes.
- The Debug build succeeds, and codesign is OK.

**Confirmation** (`b3badaf`): **PASS, no majors.**
- The excalidraw, Atlas-vendor and untracked probes all attribute correctly.
- Release timings now run 0.5–4.5 ms.
- The reviewer checked that the generalized reparenting keeps coverage, one
  container per group and no cycles. The regenerated fixtures validate and have
  no package-skipping containment chains.

The reviewer also noted, without asking for a repair, that port nodes don't draw
their badge. It stays a limit.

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
- Port nodes in focus scenes don't draw their badge.
- **Folder groups under targets:** source groups are reparented under packages
  but not under SwiftPM or Cargo targets (`component`).
  - Effect: in a package's focus, a file in a subfolder of a target's directory
    lands on the folder card beside the target card. For example,
    `Sources/SwiftTerm/Apple/` lands on the "SwiftTerm" folder, not the
    "SwiftTerm" target. The overview is right.
  - Follow-up: reparent groups under the deepest covering component too.
- User acceptance of the overlay is pending, with SM08's map acceptance.
