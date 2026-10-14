# UI18 — legacy area graphs only on demand

The third audit (October 14) found two majors in leftover background work
that only legacy views use.
- **Graph polling:** every project's `project.graph` was read every 5 s,
  with no backoff. On cal.com and Kubernetes the read fails after 1.5–3.4 s
  and repeats all day, using about 35% of a core. It also occupies the two
  inspection slots that diffs, Changes and Check Merge need.
- **Membership pages and rebuilds:** the graph's file pages (up to 24 MiB),
  attributions and activity targets were rebuilt about 7 times a second.
  Only the unreachable legacy graph inspector reads them.

## Result

- **On demand** (`InspectionCoordinator(…, legacyGraphsOnDemand: true)`, the
  app's mode): no legacy graph is read unless a view asks for it, and its
  file pages, attributions and activity targets are never read or built.
  - **Who asks:**
    - New Task, while its fallback **Target areas** picker shows (when the
      project's systems map isn't loaded);
    - a task's **Requested areas** popover, while it is open.
  - **How:** each holds the demand with `holdGraph(projectID:)` in a
    `.task`, released when the view goes away.
  - **Refresh rate:** a demanded graph refreshes every 30 s, and every 300 s
    after a failure.
  - **Refresh Map** no longer reads a graph nothing shows.
- **Potential overlaps** (Check Merge's "also changed by another task")
  come from the tasks' change lists alone
  (`WorkspaceAttribution.overlaps`, `overlappingFileCounts`). They are the
  same count as before, without a graph.
- **The Requested areas popover** marks an area "unavailable in current map"
  only once the current graph has loaded. Before, a missing graph marked
  every area.
- **The earlier mode** (every project, every 5 s) remains the default for the
  coordinator harness, which still exercises the legacy machinery unchanged.

## Checks

- **The coordinator harness:** all 51 cases pass, including the new
  on-demand case. It checks that:
  - no graph or page is read until asked;
  - overlaps are counted without a graph;
  - Refresh Map reads nothing unrequested;
  - a demanded graph is read for that project only;
  - a released demand stops the reads.
- The session-inspector, graph-shell and layout-workspace harnesses pass.
- Core 226; the private Debug build succeeds.

## User-owned checks (pending)

- With a large repository (many thousands of files) added, diffs and Check
  Merge respond without multi-second waits, and Atlas's CPU use is low at
  idle.
- New Task's Target areas (only when a project's map isn't loaded) still
  lists areas.

## Review

One light fresh review of `1f94254`: **PASS**, with no blockers or majors.
- `GraphInspector` is confirmed unreachable.
- No reachable view loses data.
- The overlap count is equivalent to the old one.
- Breaking `releaseGraph` makes the new harness case fail.

**Its optional note, applied at the stack's tip:** a held demand restarted
the legacy file pages, attributions and activity targets, which no reachable
view reads. On demand, only the graph itself is now read; those run only in
the earlier mode. The harness checks that no file pages are read on demand.

**Integrated:** merge `MERGE_UI17_19`.
