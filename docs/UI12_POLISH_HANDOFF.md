# UI12 — themes, errors and names: handoff

From the fresh end-to-end UI audit (findings 3, 5, 6, 12 and 15).

- **Themed sheets:** the Merge confirmation and the workspace-recovery
  confirmation now use `atlasSheet()`. In Light appearance they came up light,
  with low-contrast explanatory text.
- **First-run Git errors read plainly:**
  - "not a git repository" becomes "That folder isn’t a Git repository.
    Choose a folder that is one (with at least one commit), or run “git init”
    there and commit once."
  - "needs an initial Git commit" becomes "…no commits yet. Commit once…".
- **Errors inside panes** now go through `AtlasIssue`:
  - Changes, its load errors and the merge check;
  - merge failures;
  - map evidence;
  - workspace cleanup;
  - the map's status (`unavailable` / `readFailed`).

  A slow repository read reads "Reading this task’s changes is taking longer
  than expected…", and the client's disconnected message says "Click
  Reconnect" instead of "Restart Atlas".
- **Raw enum names replaced:**
  - workspace report kinds ("Ready", "Kept as it was", "From an older
    Atlas"…);
  - context kinds in the map's context menu ("Docker Compose", "Kustomize",
    "Swift package"…);
  - unlabelled edges' titles (the map's own edge text);
  - the outline's kind detail: the entity kind labels, so "Folder" is
    consistent.
- **Casing:** Copy Path, Expand on Map, Collapse on Map, Refresh Map, Remove
  Draft, Copy Details, Create Workspace and Launch, Check Eligibility, Find in
  Workspace. The map-timeout advice names "Refresh Map from the project’s
  menu".

## Checks

- Core 223, including `firstRunAndPaneErrorsReadPlainly`.
- The private Debug build succeeds.

## User checks (pending)

- The Merge confirmation in Light appearance.
- Adding a non-Git folder, then an empty repository.
- The map's context menu.

## Review

REVIEW_PENDING
