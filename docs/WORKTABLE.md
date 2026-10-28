# Atlas worktable

The resume point: release scope, current state, what's next and what waits on
the user. [AGENTS.md](../AGENTS.md) has the working rules. Keep this file
short. Finished work goes in a commit message, not here; `git log` is the
history. Older handoffs, reviews and logs were removed on October 16, 2026
(`fe706e8`); read them with `git show fe706e8^:docs/<file>`.

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. |
| Hardware / OS | Apple Silicon only; macOS 27.0 or later (tested 27.0.1). Future macOS versions are maintained as they ship, never claimed in advance. Intel and older macOS are deferred. |
| Providers | Claude Code and Codex are supported. Gemini CLI and OpenCode stay experimental terminal options. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. |
| Distribution | Signed, notarized direct download. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. |
| Prompts and transcripts | Atlas never reads them, so a task row shows no generated title or last message. |

## State (October 27, 2026)

Local `main` contains:
- **The systems map:** SM00–SM27 done (SM15.2, file-level Rust/Swift imports,
  deferred). [Support matrix](MAP_SUPPORT_MATRIX.md).
- **UI work:** UI1–UI23 and the October 15–16 changes: numbered, colored
  agents with map tokens (one capsule per agent on a shared system), one Tasks
  list, the terminal panel and composer, notifications that clear when
  opened, git-status-style Changes, the simplified project header, the
  one-button Workspace Cleanup window, Resume after Atlas closes, background
  subagents keeping a Claude task Working, Codex hooks rechecked at launch,
  and runtime output batching so terminals stay responsive with several
  agents.
- **Cleanup:** full-trace cleanup (CL0–CL7), including Remove All Atlas Data.
- **iso-code from the ISO repository (IS1–IS3, IS5):** Atlas pins ISO commit
  `f93cdd1` (branch `owned-worktrees-0.2.0`, tag `v0.2.0`, pushed October 16
  at the user's request) with default features off; the vendored copy is
  gone. ISO 296 tests; Atlas Rust 368 + 1 locked and offline; ten
  ISO-touching suites; Debug build; fresh review PASS (`build/IS2/`). About 13
  ISO error messages were reworded (for example "Owned worktree branch
  already exists…"); nothing in Atlas matches them.
- **Worktree limit points to Workspace Cleanup:** iso-code allows 20
  worktrees per project (every worktree but the main checkout counts). A task
  that hits it now says so plainly, with an Open Workspace Cleanup button;
  the help explains it. Runtime 60, Core 267, review PASS
  (`build/WorkspaceLimit/`).
- **Cleanup confirmations' checkbox:** the "editors and terminals are
  closed" checkbox didn't draw, so Delete Workspaces could never be enabled.
  It is now the alert's built-in checkbox; removing a merged task offers
  Remove Only / Remove and Delete Workspace. Debug build; review PASS with an
  off-screen layout probe (`build/CleanupAlert/`). Visual check pending.
- **Narrow Tasks sidebar:** the composer's fixed-size chips made the sidebar
  wider than its frame, so agent names were clipped. The agent chip now drops
  its name, then the project name truncates; the row fits from 154 pt (the
  200 pt minimum sidebar leaves 180). With a long project name the agent
  chip is icon-only even at the default width. Probe and Debug build pass;
  review PASS (`build/NarrowSidebar/`). Visual check pending.
- **Smooth terminal scrolling:** trackpad scrolling moves the scrollback by
  points instead of whole rows (vendored SwiftTerm, recorded in
  `provenance/atlas.patch`), and SwiftTerm is built with `-O` even in Debug
  (full redraw 8.6 ms → 2.5 ms). Terminal 36/36, vendor check, Debug build;
  review found the bottom gap fill covering the incoming row, fixed, PASS
  (`build/SmoothScroll/`). Pushed to `origin/main` (`015a23a`) at the
  user's request. Visual check pending.
- **Zooming into a system on the map:** opening a card zooms into it and
  its outer box takes the card's place, then the view glides to fit; Back
  and ⌘[ reverse it; Fit glides; Reduce Motion jumps. Cards draw their parts
  as small boxes instead of a list. Core 269, Debug build; review found a
  stuck zoom on Back before the inside arrived, fixed, PASS
  (`build/ZoomDrill/`). Visual check pending.
- **More on hover on the map:** pointing at a system lights its connections
  and outlines their other ends (others fade); resting on a connection shows
  a card with its ends, kind, members and evidence; resting on an agent's
  token shows its card (state, task, last activity, changes, files shared
  with another agent) with Open Task and Show Changes; a badge's tooltip
  names shared files. Core 273, map harness, Debug build, off-screen
  hit-test probe 7/7; review found parked tokens taking an agent's card,
  fixed, PASS (`build/MapHover/`). Visual check pending.
- **Smoother zoom into a system, easier Back:** opening a card from its
  chevron with nothing selected showed the inspector mid-zoom, which jumped
  the camera and fitted the old scene before the inside appeared. A resize
  during the zoom now re-aims it; the fit carries on at the zoom's speed;
  card outlines stop thickening past 100 %. Back is a labeled 28 pt button
  first in the title row, breadcrumbs click on their whole height, and the
  mouse's side back button goes back. Easing probe, Debug build, review
  PASS (`build/SmoothZoomBack/`). Visual check pending.

**Documentation audit (October 16):** corrected stale ISO vendoring and test
coverage wording, the ISO plan, RC1 status, map controls/reading limits/Tasks
list, and cleanup acceptance instructions. Local Markdown links and
`git diff --check` pass (exit 0). Documentation only; no build or runtime
checks rerun. Manual acceptance remains pending. Documentation commit
`1596edf` was pushed to `origin/main` at the user's request; no release was
published.

**Release candidate 1** (`f6f189f`, `build/RC1`) passed its backend regression
and an independent release review, but it predates most of the work above,
including runtime changes. A new candidate must be built from current `main`.

**Sprint AM (started October 27 in a Linux cloud session): AM3 and AM4 are
on `origin/main`, fast-forwarded from `claude/am-sprint` on October 28 at the
user's request, before the Mac checks below ran.** Two agents working on Atlas's own repository showed their
tokens parked "outside this view": loose folders aren't overview cards,
classic Xcode targets owned no folders, and shell, Codex and terminal-only
edits never moved a token. [AM_SPRINT.md](AM_SPRINT.md) holds the tickets and
the decisions taken with the user. Landed:
- `7a1d624` the runtime builds on Linux (a `/proc` variant of `merge.rs`'s
  process start time; macOS code unchanged).
- **AM3** (`47a9305`, repaired in `9c60de5`, `dfca926`, `84f0f41`): classic Xcode application and
  library targets own the top-level folders only they compile from, so
  `Atlas/` sits inside the `atlas` card. Test bundles claim none (their
  folders stay folder groups); a compiled file that can't be located
  withholds the project's folders. ios-oss: targets owning folders 0 → 2;
  wikipedia-ios 1 → 4. Fresh review found two majors and a missing test,
  then an uncharged walk in the repair; all fixed, review CONFIRMED.
- **AM4** (`1e9225d`, `4b19d5e`): a workspace watcher in each supervisor
  turns any program's writes into `workspace_watch` edits for every provider
  (250 ms window, 16 per second, repository ignore rules, gaps reported).
  Rust and Swift validators ship together. Fresh review PASS; its two minor
  notes fixed.
- Checks run on Linux only (`build/AM3/`, `build/AM4/`, local to that
  container): Rust 389 + 1, oracles 27 passed / 2 skipped, the new
  `test_workspace_watch.py` and the affected Python suites. Linux uses
  inotify, not FSEvents.

## Next

1. **Sprint AM, agents on the map for any repository:** the user's
   immediate priority. Next, on the Mac: pull `origin/main` into local
   `main` (the Mac's `main` may be behind), then run Core `swift test` (AM4's Swift validator, presentation and test were
   never compiled), `scripts/test_architecture_projection.sh`, a private
   Debug build, and the app with the new runtime under `ATLAS_TEST_DATA_DIR`
   (a Shell task's write shows a "Workspace edited a file" row); regenerate
   Core's `atlas.full.json`/`atlas.structure.json` from the `atlas`
   (atlas-snapshot) oracle dump so AM2 sees `Atlas` under the target; fix
   anything that fails, then update the Play folder. Then
   AM1 (corpus and metric; its baseline must be measured on `76c8a55`,
   before AM3), AM2, AM5, AM6, in that order. Model: Claude Opus 5.5 / high,
   or GPT-6.1 Sol / High in a Codex session.
2. **Final candidate (R4–R5):** freeze current `main`; run the full backend
   regression (`scripts/verify.sh`) and the migration checks; build the Release app and ZIP per
   [packaging](RELEASE_PACKAGING.md); one independent release review.
3. **Developer ID signing and notarization:** needs the user at the Mac
   (Keychain) and the name of their `notarytool` Keychain profile. Ask at
   this step; never ask for passwords.
4. **User acceptance** on that exact artifact (see below).
5. **Publish (R6)** only on an explicit instruction from the user.

Independent work while waiting: the follow-ups below. (IS4, publishing
iso-code to crates.io, is optional and the user's to run.)

## Waiting on the user

- **Sprint AM on `main`:** AM3/AM4 landed without the Mac checks listed in
  **Next** (Swift never compiled, no Debug build). One AM3 choice to confirm: classic test bundles
  claim no folders (their folders stay folder groups, so they keep a card
  after AM2); the alternative is to give test components cards of their own.

- **UI acceptance:** everything in the [checklist](UI_ACCEPTANCE_CHECKLIST.md),
  including real Claude Code and Codex tasks, several agents typing at once,
  Resume, Workspace Cleanup and the map.
- **Install and upgrade** of the final artifact, keeping project and task
  history.
- **Notarization profile name**, and being at the Mac for Developer ID
  signing.
- **Publication** instruction.
- **ISO repository:** merge `owned-worktrees-0.2.0` into ISO's `main` (merge
  commit or fast-forward, not squash) so the commit Atlas pins stays
  reachable if the branch is ever deleted.
- **Support contact:** Atlas Help says to report problems to whoever gave you
  Atlas. A public address is needed before a wider release.
- **Two tigermonkey workspaces hold real work** (`2d8221f5`: an unmerged
  commit; `2ea34982`: uncommitted edits). They stay until the user decides.
- **Leftover test data on this Mac:** about 80 preference files and 17
  Application Support folders from earlier private builds
  (`dev.thenoonlight.atlas.<fixture>`). Deleting them is the user's call.

## Known limits and follow-ups

Not release blockers unless the user says otherwise.

- **Codex background subagents** don't keep a task Working: its Stop event
  lists no background work. Using SubagentStart/SubagentStop changes Atlas's
  hook definitions (one more trust prompt) and needs checks of real payloads.
- **Output batching:** a runtime killed outright can lose up to 40 ms of a
  task's output.
- **Resume:** a supervisor that fails after starting marks the task `failed`,
  which can't be resumed. Codex resumes the newest Codex conversation in that
  workspace. A late "lost" message from an old supervisor isn't tagged by
  generation. An ended task's old output reflows at a new width; only a
  resumed agent redraws.
- **Map hover:** a connection's card stays where the pointer was when it
  appeared; a card under the canvas controls still lights up; leaving an
  agent's card onto a token it covered may hide it until the token is
  entered again; hovering doesn't work with the keyboard (selection shows
  the same connections).
- **Map zoom:** cards and edges of the new scene appear at once (no fade),
  and an inside that takes over 3 s to lay out jumps to fit when it arrives.
  Breadcrumb jumps glide to fit without the box handoff.
  Resizing the canvas continuously during a zoom (dragging a divider)
  restarts it from rest, and a Back fit that pans far can start its pan fast.
- **Workspace Cleanup:** "Free This Workspace…" still shows after that
  workspace was cleaned; an always-visible "N GB can be freed" notice needs
  background previews. A workspace folder deleted outside Atlas can't be
  cleaned and blocks Remove All Atlas Data.
- **Agent capsules:** names truncate between about 56 and 85 pt; the approval
  and error glyphs hide below 56 pt (the Tasks list still shows attention).
- **Starting notice:** a slow runtime can briefly show "Starting…" over an
  already-running task whose first output page hasn't arrived.
- **Flaky tests (pre-existing):** `test_workspace_cleanup_preview.py`
  `test_significant_source_path_whitespace…` (previews take 6–12.5 s against
  a 12 s client limit); Terminal
  `controlsRacingAnObservedExitReconcileWithoutGlobalErrors`.
- **Shell-read attribution:** two rare gaps, listed in the provider
  contract's "Known gaps".
- **Files without a drawn home (sprint AM closes this):** on an overview
  with at least one system, files in loose folders under the repository
  (and files the repository owns directly) have no card, so their agent
  parks beside the project (AM2). Classic Xcode targets own their folders
  (AM3). Synchronized-folder *test* targets (components)
  already own their folders on `main`, which leaves those files without a
  card; AM2 should give them a home.
- **Edits that don't move a token (sprint AM closes this):** before AM4,
  shell-command, Codex and terminal-fallback edits were seen only when a file
  first enters the change set (about 3 s). Since AM4 every write is
  observed; such tasks still never show Working until AM5. The
  watcher notices `info/exclude` changes, `git add -f` into an ignored
  folder, or a nested `.git` disappearing only when the task restarts.
- **Linux-only test flake:** `provider::tests::batch_registration_starts_at_the_inspected_cli_contract`
  can fail with ETXTBSY on Linux (it rewrites and runs a script at once);
  macOS is unaffected.

## Deferred until after release

- Intel, older macOS, the Mac App Store.
- File-level Rust and Swift imports on the map (needs a new resolver on the
  Cargo/SwiftPM declarations); Python HTTP-client calls (`requests`, `httpx`).
- Official Gemini CLI/OpenCode support, more adapters, provider conversation
  titles.
- A unified provider picker, a first-run checklist, support diagnostics.
- Automatic or background cleanup, recovery copies, deleting unmerged work.
- Running agents after Atlas fully quits, remote execution, automatic task
  decomposition, test-result ingestion.
- Automatic updates, accounts, billing, a marketing site.
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md. Check the branch and `git status`; preserve
   edits you didn't make.
2. Take the first open item in **Next** (or the user's newer request). For
   sprint AM, read [AM_SPRINT.md](AM_SPRINT.md) and take its first open
   ticket. Define the result and its checks, implement on a task branch, run
   the affected checks and a Debug build, get one fresh review, and
   fast-forward `main`.
3. Update the Xcode Play folder (CLAUDE.md), then update **State**, **Next**,
   **Waiting on the user** and **Known limits** here. Remove what is done;
   don't append history.
