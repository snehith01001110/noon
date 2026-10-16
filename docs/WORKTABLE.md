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
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. |
| Distribution | Signed, notarized direct download. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. |
| Prompts and transcripts | Atlas never reads them, so a task row shows no generated title or last message. |

## State (October 16, 2026)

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
- **Map zoom performance:** a camera move (open, Back, Fit) lays cards,
  tokens and headers out once, for its end, and each frame only transforms
  them (`932db41`); project headers follow their placement rules on every
  frame (`76c8a55`, the review's major on `932db41`). Debug build; review
  PASS. Visual check pending.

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

**Sprint AM, agents on the map for any repository (October 16): done.**
Every file now has a drawn home on the whole-repository overview, and any
agent that writes a file moves its token and looks busy, whatever the
provider. AM1 measures it on 25 pinned repositories
(`scripts/measure_map_coverage.py`, `scripts/map_corpus.json`); baseline 11
of 25 at 100% (Atlas 79%), after the sprint 25 of 25
([support matrix](MAP_SUPPORT_MATRIX.md) "Drawn homes"; `verify.sh` gates
the fixtures at 100%). AM2: loose folders are overview cards and one
repository card, last, holds the rest (a wrapper around an Xcode project,
like pixel-pane's, is no card). AM3: classic Xcode targets own the folders
only they compile from (Atlas's `Atlas/` sits in the `atlas` card). AM4:
the runtime watches each task's workspace and reports every write
(`workspace_watch`, 250 ms windows, 16 a second, repository-local ignore
rules). AM5: a task without hooks (Gemini CLI, OpenCode, custom commands,
Codex in terminal mode) moves on edits and shows Working while it writes.
Each ticket had one fresh review; the AM1, AM2, AM3 and AM5 repairs were
confirmed, and an independent review of the combined sprint passed. Full
regression (`verify.sh`, AM6): every step passed up to the Terminal suite,
which had 35 of 36 tests passing; the failure is the pre-existing flaky
test below (`build/AM6/verify.log`). Visible
changes for acceptance: the repository card and loose-folder cards, a
package beside loose folders opening on its overview (tigermonkey), busy
terminal tasks (checklist).

## Next

1. **Final candidate (R4–R5):** freeze current `main`; run the full backend
   regression (`scripts/verify.sh`) and the migration checks; build the Release app and ZIP per
   [packaging](RELEASE_PACKAGING.md); one independent release review.
2. **Developer ID signing and notarization:** needs the user at the Mac
   (Keychain) and the name of their `notarytool` Keychain profile. Ask at
   this step; never ask for passwords.
3. **User acceptance** on that exact artifact (see below).
4. **Publish (R6)** only on an explicit instruction from the user.

Independent work while waiting: the follow-ups below. (IS4, publishing
iso-code to crates.io, is optional and the user's to run.)

## Waiting on the user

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
  `controlsRacingAnObservedExitReconcileWithoutGlobalErrors` (October 16: it
  failed in AM6's full regression and in 2 of 3 reruns, and 5 of 5 times run
  alone against a runtime built from before sprint AM, so it isn't the
  sprint's).
- **Shell-read attribution:** two rare gaps, listed in the provider
  contract's "Known gaps".
- **Large overviews (sprint AM):** loose folders are cards, so some
  overviews grew (cal.com 137 cards, nest 71, flutter-samples 69). No
  folder is hidden by name; ranking more folders onto the repository card
  would need a product decision.
- **Repository card edges (AM2):** a parentless entity that owns no paths
  but whose descendants do leaves those files homeless (none in the corpus);
  a publication whose folder groups were dropped for the budget has
  repository-owned files with no card; the repository card's members that
  aren't its direct children don't get the boundary preview rank; opening
  the repository card opens the repository's whole inside.
- **Xcode folder claims (AM3):** the ambiguity rule is per project (two
  projects compiling one folder each claim it; the owner rule picks the
  smallest ID); a file reference the group walk can't resolve is skipped;
  Resources phases don't count.
- **Workspace writes (AM4/AM5):**
  - the 4,096-record activity journal fills sooner (one flooding task turns
    it over in about 4 minutes, three in about 80 s), and the app keeps 512
    records for every task's map touches, so a continuous writer can push a
    quiet agent's last touch out in about 30 s;
  - FSEvents keeps a file's created/modified flags for a few seconds, so a
    `chmod`, `touch` or xattr change on a file written moments before counts
    as an edit (also in a session's first seconds, after checkout);
  - a write inside an uninitialized submodule folder makes `git check-ignore`
    fail, so that 250 ms batch is dropped (real edits in it too) with one
    `queue_pressure` gap;
  - the first big burst into an ignored folder not yet learned (`npm
    install`) overflows the pending paths: one spurious `tracking_limit` gap;
  - ignore answers go stale on `info/exclude`, index (`git add -f`) or a
    removed nested `.git` until the next `.gitignore` write; paths over the
    query budget or starting with `:` are dropped without a gap;
  - a Claude Write is both a hook edit and a workspace edit (not
    deduplicated); writes outside the workspace aren't seen;
  - a terminal task's Working comes from the map's live touches, so it shows
    only while its project is on the canvas (Focus Details clears it); a
    Codex task whose hooks weren't trusted stays "connecting", so it moves on
    edits but never looks busy;
  - a rate-cap episode ends only on a later batch under the cap, so a second
    burst after a quiet stretch reports no new `tracking_limit` gap (an
    earlier gap keeps the "incomplete" notice up);
  - a hook edit arrives before the watcher's duplicate (about 300 ms later),
    so after an edit and a quick read the token can jump back to the edited
    file;
  - files in subfolders a synchronized Xcode test target owns (wikipedia-ios
    `WikipediaUITests/Config`) go to the repository card, though the
    parent folder's card is drawn (ownership ranks predate the sprint).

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
2. Take the first open item in **Next** (or the user's newer request).
   Define the result and its checks, implement on a task branch, run the
   affected checks and a Debug build, get one fresh review, and fast-forward
   `main`. (The AM sprint's ticket file was removed when it closed;
   `git log --diff-filter=D -1 -- docs/AM_SPRINT.md` finds the commit.)
3. Update the Xcode Play folder (CLAUDE.md), then update **State**, **Next**,
   **Waiting on the user** and **Known limits** here. Remove what is done;
   don't append history.
