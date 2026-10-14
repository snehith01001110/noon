# UI13 — map polish: handoff

From the fresh end-to-end UI audit (findings 4, 9, 10 and 11).

- **The retired inspector is no longer reachable from the navigator:** the
  "Workspace-only changes" link opened the legacy area inspector, with its old
  graph vocabulary. The map header already counts a task's files outside the
  view ("Outside this view"), and each task's Changes tab lists them.
- **The header fits:** the context menu truncates its name (a Compose context
  can be named like "compose.yml + compose.override.yml") to 170 pt, and the
  breadcrumbs keep priority. The project name and the ⓘ button stay visible
  at the minimum window size.
- **The camera follows navigation:**
  - changing the lens refits, as changing the context already did;
  - the inspector's "Open …" refits through the canvas.
- **Back with nothing selected:** in All Projects, Back (⌘[ and View → Back)
  falls back to the one project that can go back, matching the header's Back
  chevron.
- **The map inspector** has the same expand and close buttons as the task
  inspector, and Escape closes it. Unlike the task inspector, it has no
  terminal that needs Escape.

## Checks

The private Debug build succeeds.

## User checks (pending)

- The header at 1120 × 720 with both side panes open.
- The lens switch and "Open …" from the inspector.
- Back with nothing selected.
- The inspector's close button and Escape.

## Review

REVIEW_PENDING
