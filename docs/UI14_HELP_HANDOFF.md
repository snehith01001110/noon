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

REVIEW_PENDING
