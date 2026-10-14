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
    runtime's 15 refusal reasons, the ready state and the unavailable case to
    a sentence with its next step:
    - commit and merge, or delete or discard;
    - merge first, or enter the branch you merged into;
    - commit what you want to keep from untracked folders, then delete the
      rest;
    - delete link-containing dependency folders such as `node_modules` or
      `.venv`;
    - wait for a Git operation;
    - or, where Atlas can't check safely, `git worktree unlock` then
      `git worktree remove`, never with `--force`.
  - The unavailable case covers workspaces too large to check (over 20,000
    entries) and a `master` repository checked against `main`.
  - The runtime's text stays under **Technical details**.
- **The cleanup list:**
  - each row shows the project, agent and status, plus "Removed" for tasks
    removed from the task list;
  - VoiceOver announces the selected row;
  - selecting a task Atlas merged prefills the branch it merged into. A
    prefilled branch goes back to "main" for a task that was never merged.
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
  - below 0.4× with several projects, informational status notes are hidden,
    since there is no room for them. Failures with Retry, a missing folder
    and "Partial map" always show.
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

One light fresh review of `9f62ce5` found 3 majors, all repaired.

1. **Dependency and build folders got the wrong advice, and untracked folders
   were called build output.** The runtime refuses links and hard links first
   (`filesystem_uncertain`: node_modules' `.bin`, `.venv`, Cargo's `target`,
   SwiftPM's `.build`). It gives up past 20,000 entries (the unavailable
   case), and an untracked folder can be the agent's uncommitted work.
   - **Now:** `untracked_content` says to commit and merge what you want to
     keep, then delete the rest. `filesystem_uncertain` names those folders.
     The unavailable text explains the size limit.
2. **`git worktree remove` fails on Atlas's own retention lock,** and Git's
   error then suggests `remove -f -f`, which skips its check for modified and
   untracked files.
   - **Now:** the manual step is `git worktree unlock` then
     `git worktree remove`, never with `--force`. A test guards this.
3. **Below 0.4× the header hid failures, Retry and "Partial map,"** and
   All Projects usually fits around that zoom.
   - **Now:** those always show; only informational notes are hidden.

**Its minors, also fixed:**
- the 15th reason, `branch_uncertain`;
- `operation_busy` is any Atlas merge;
- `workspace_dirty` also covers a single untracked or ignored file (`.env`,
  `.DS_Store`);
- "Merge its work first", which works for removed tasks too;
- the branch prefill resets, and prefers the current text when Atlas merged
  into it.

**After:** Core 225; the private Debug build succeeds.

**Confirmation round 1** (`34cc6b0`): M2, M3 and the minors are fixed. One
case of M1 remained. The runtime refuses any symbolic link before its index
checks, including links the project tracks itself. So FastAPI's and
ripgrep's workspaces would be told to delete dependency folders, which can
never help.
- **Now:** `filesystem_uncertain` also says that if the project itself
  tracks symbolic links, Atlas can't clean up its workspaces, and gives the
  safe manual step.
- **Known limit, recorded:** Workspace Cleanup refuses every workspace of a
  project with tracked symbolic links (4 of them in the FastAPI template,
  1 in ripgrep). That is the runtime's conservative R1 rule; this change
  doesn't touch it.

**Confirmation round 2** (`493952b`): **PASS**. Its wording nit was applied
("…can’t clean up this workspace.").

**Integrated:** merge `MERGE_UI15_16`.
