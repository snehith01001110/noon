# UI16 — Workspace Cleanup wording, long titles and edge states

The second UI audit (October 14) also found one major and five minors in
cleanup, long titles and edge states. All are fixed here. The commit is
stacked on UI15.

## Result

- **Workspace Cleanup explains its check in plain words** (major).
  - **Before:** it showed the runtime's text. An eligible workspace read
    "…This advisory preview does not authorize removal." above an enabled
    Delete button, and refusals gave no next step.
  - **Now:** `WorkspaceCleanupText.explanation` (AtlasCore) maps each of the
    runtime's 14 refusal reasons, the ready state and the unavailable case to
    a sentence with its next step:
    - commit and merge, or discard;
    - merge first, or enter the branch you merged into;
    - delete untracked files such as `node_modules`;
    - wait for a Git operation;
    - or, where Atlas can't check safely, remove the workspace yourself with
      `git worktree remove`.
  - The unavailable case (for example, a `master` repository checked against
    `main`) suggests checking the branch name.
  - The runtime's text stays under **Technical details**.
- **The cleanup list:**
  - each row shows the project, agent and status, plus "Removed" for tasks
    removed from the task list;
  - VoiceOver announces the selected row;
  - selecting a task Atlas merged prefills the branch it merged into, instead
    of always "main".
- **Long titles:** a task's title is its full instructions. These are now
  limited to 3 lines, with the full text in a tooltip:
  - the Run Task sheet;
  - the workspace-recovery confirmation, which previously forced its full
    height;
  - the cleanup details.

  VoiceOver labels for task rows read at most the first 200 characters.
- **A moved or deleted project folder:** the map header and the navigator
  say "Atlas can’t find this project’s folder at … Move it back, or remove
  the project and add it from its new location.", with no Retry. Retry
  previously failed again and again with "The analysis stopped unexpectedly"
  (`ArchitectureMapStatus.folderMissing`).
- **The task actions menu** (Acknowledge, Interrupt, Stop Task…, Remove Task…)
  is disabled while the task service is busy or disconnected. Choosing them
  used to do nothing silently.
- **All Projects at low zoom:**
  - each project's header now sits just above its scene, in the gap between
    projects, instead of over the first row of cards;
  - below 0.4× with several projects, the status line is hidden, since there
    is no room for it. The navigator still shows the status of projects
    without a map.
- **The `IntegrationPreflight` retroactive-conformance warning** is fixed
  (`@retroactive`).

## Checks

- Core 225, including the new cleanup-explanation and missing-folder tests.
- `scripts/test_architecture_map.sh`: PASS.
- The private Debug build succeeds, with no warnings from Atlas's own code.

## User-owned checks (pending)

- **Cleanup:**
  - an eligible, an unmerged and a `node_modules` workspace each read
    sensibly;
  - Technical details expands;
  - the rows show the project.
- **Missing folder:** rename a disposable project folder. The header and
  navigator say so, with no Retry.
- **All Projects:** with three or more projects zoomed out, the headers don't
  cover cards.

## Review

REVIEW_PENDING
