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
  - workspace report kinds ("Verified", "Needs reconciling", "From an older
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

One light fresh review of `ebaff0e` found 2 majors, repaired at the stack's
tip.

1. **The generic timeout rules gave place-specific advice in every pane:**
   - the Git reader's "Git inspection timed out" (changes, diffs, merge
     checks, cleanup) said "The project map took too long…";
   - "Repository inspection … timed out" (also map evidence and merge checks)
     said "Reading this task’s changes… Atlas will show them when it can".

   - **Now:** both read neutrally: "Reading the repository took too long. Try
     again…" and "…is taking longer than expected. Try again in
     a moment…".
   - "not a git repository" is matched only in its add-a-folder form ("… (or
     any of the parent directories)"), so a broken task workspace doesn't
     suggest `git init`.
2. **"Ready" labelled `materialized`,** which the runtime means as
   reconciliation required (its action is Reconcile).
   - **Now:** materialized reads "Needs reconciling", and retained (all
     identities agree) reads "Verified".

**Also:** the map's status line for a lost connection is a short sentence
that fits its two lines ("Couldn’t refresh the map: Atlas lost its connection
to its task service. Showing the last map.").

**Tests:** the runtime's real strings are tested.

**After:** Core 223; the private Debug build succeeds.

**Confirmation:** **PASS**.

Its two wording notes were applied afterwards:
- "Try again" (no button is named, since it differs by pane);
- "…Atlas lost its connection to its task service…".

**Integrated:** merge `MERGE_UI_AUDIT`.
