# UI14 — Atlas Help: handoff

From the fresh end-to-end UI audit (finding 7, and the menu-bar note).

- **Atlas Help (⌘?)** opens a new user-only guide, `docs/ATLAS_HELP.md`,
  instead of the release draft, which had "unnotarized", "pending acceptance"
  and "no address has been invented" notes. The guide covers:
  - what you need: Apple Silicon and macOS 27, Git from the Command Line
    Tools, a signed-in agent, and Rescan;
  - getting started;
  - working with tasks: the tabs, the inbox, text size, Stop Task;
  - reviewing and merging, including committing first, for running and for
    stopped tasks;
  - removing tasks and projects;
  - workspace cleanup;
  - the systems map;
  - Reconnect, Copy Details, and closing versus quitting;
  - data and privacy (unchanged in substance);
  - upgrading and reporting a problem.
- **The bundle** carries `ATLAS_HELP.md`, `MAP_GUIDE.md` and
  `THIRD_PARTY_NOTICES.md`. `RELEASE_USER_GUIDE.md` stays in the repository
  as the release notes and install draft. `RELEASE_PACKAGING.md` is updated.
- **The menu-bar extra:** Add Project… and Workspace Cleanup… open and
  activate the Atlas window first, so the folder panel and any error have a
  place to appear.

**Still the user's:** a public support contact. The guide says to tell the
person who gave you Atlas, matching the friends-first rollout.

## Checks

A clean private Debug build. The bundle holds exactly `ATLAS_HELP.md`,
`AppIcon.icns`, `Assets.car`, `MAP_GUIDE.md`, the SwiftTerm bundle,
`THIRD_PARTY_NOTICES.md` and `elk`.

## Review

One light fresh review checked every factual statement against the source.
The code changes are sound, and the bundle and menu-bar changes are
verified. It found four inaccurate statements, all corrected with its
wording:

1. **The Codex version limit was missing.** It now says Codex 0.160.0 or
   0.162.0, and that other versions run only as a plain terminal from a
   draft.
2. **Skip hooks skips only** pre-merge-commit and commit-msg; the others
   still run.
3. **Cleanup's conditions and steps:** no untracked or ignored files (such as
   build output or `node_modules`); enter the merged branch, then Check
   Eligibility, confirm editors are closed, and confirm.
4. **"Nothing reaches your project until you merge"** became: a task's
   changes reach your branch only when merged; a workspace isn't a sandbox.

**Minor, also fixed:** removal asks "unless the task has been merged from
Atlas".

**Confirmation:** **PASS**. Every new statement matches the source.

**Integrated:** merge `MERGE_UI_AUDIT`.
