# Sprint AM: agents on the map for any repository

The ticket specifications for the sprint recorded in the
[worktable](WORKTABLE.md) on October 16, 2026. Written for agents that start
without conversation context; [AGENTS.md](../AGENTS.md) has the working rules.
Update this file as tickets land (replace, don't append history); delete it
when AM6 closes the sprint and the worktable records the outcome.

## Why

On October 16 the user ran two Claude Code tasks against Atlas's own
repository and saw both tokens sit in the "outside this view" column (top
right) while the agents edited files. A read-only investigation of the live
app data showed:

- Hooks worked: both tasks recorded `read`/`edit`/`search` observations.
- A token parks whenever the file it last touched has no drawn system on the
  overview. In Atlas's repository everything under `Atlas/` (Views, Models),
  `docs/`, `scripts/` and the root has no drawn home: the `atlas` Xcode target
  owns no paths because the Xcode adapter only takes
  `fileSystemSynchronizedGroups` (`Runtime/src/architecture/swift.rs:749`),
  and loose folders under the repository are not overview cards
  (`systemKinds`, `Core/Sources/AtlasCore/ArchitectureProjection.swift:273`).
- Edits made through shell commands (`sed -i`, heredocs, scripts) are never
  `edit` observations; Codex never reports edits; terminal-fallback providers
  (Gemini CLI, OpenCode, custom commands) report nothing. The change ledger
  (`Core/Sources/AtlasCore/AgentChangeLedger.swift`) fires only when a file
  *first appears* in the task's change set (about 3 s), so a second edit to
  the same file never moves the token, and such tasks are never shown
  "Working".

The goal: people import any repository and watch their agents work on the
map, for the widest share of repositories and agents. The sprint turns that
into two measured invariants:

1. **Every file has a drawn home on the overview** (language-agnostic).
2. **Any agent that writes a file moves its token and looks busy, whatever
   the provider.**

Plus a corpus harness that reports both numbers on real repositories, so
adapter work after release is driven by measurement rather than guesses.

**Decisions taken with the user (October 16):** first users' stacks are
TypeScript/JavaScript web, Python and Swift/Xcode apps; Gemini CLI and
OpenCode stay on the provider-independent watcher (no new hook adapters this
sprint); files no system or folder card claims land on **one repository card**
per project, drawn last.

## Ground truth (verified October 16 by three read-only explorations)

Line numbers are from `main` at `683c114`; re-check them before editing.

### Map side

- Overview cards = `systems(scope)`: application, library, datastore, channel,
  external_endpoint, ingress with no system ancestor; else the repository
  (`ArchitectureProjection.swift:446-467`). `overviewScene` 469-512,
  `cardOwners` 649-665, `insideMembers` 429-435, `sceneChildren` 438-440,
  `openingFocus` 387-402 (SM19), `focusScene` 514-644 (port fallback about
  556), `makeCard` 684-700, `rank` 708-720, `isPeripheralGroup` 722-731 (root
  files key `Lg`, dot-folders, `assets`, `docs`), `disambiguate` about
  778-793, `outline` about 884-918, `ArchitectureOwnershipIndex` 961-995
  (repository 0 < source_group 1 < others 2). Loose `source_group` folders
  under the repository are drawn only in the repository's focus scene; on an
  overview with at least one system their files get `presence.node == nil`
  (`ArchitectureOverlay.swift:153-156` returns nil for repository-owned files;
  `drawn()` 147-152 walks owner + ancestors through `entityByNode`, filled by
  `ArchitectureMap.swift:233-252`). The app then parks the token at
  `block.frame.maxX + 16` (`Atlas/Views/WorkspaceCanvasView.swift:124-176`).
  `ArchitectureOverlay.outside` is computed but no view draws it.
- `structure` adapter (`Runtime/src/architecture/structure.rs:136-346`): every
  file gets a folder group (root files → "Project files", key `dir:Lg`);
  nesting by nearest covering ancestor, else `contains(repository, group)`;
  `packages::reparent_groups` (`packages.rs:1707-1796`) adopts a group under
  an application/library with exactly one covering owned path. `count_files`
  (348-445): `source_file_count` counts only swift/js/ts/py/go/rs and
  declarations (Java, Kotlin, C/C++, Ruby, PHP count 0); older fixtures carry
  no counts. `MAX_OWNED_PATHS` 256 (a root with more than 256 files leaves
  files owned by the repository itself).
- Xcode adapter `Xcode::targets` (`swift.rs:710-779`): `owned_paths` only from
  `fileSystemSynchronizedGroups`; `Project::locations` (677-708 →
  `swift_modules::locations` 355-380) maps PBX objects to paths;
  `launch.rs:1012-1166 compilers()` already walks Sources phases → build file
  → fileRef → locations (500,000-step budget). `swift_modules::xcode()` is
  stricter (drops targets with script phases; Atlas's has two). Ownership
  validation: at most 256 sorted unique safe relative paths; containment
  needs the container's paths to cover the group's (`validate.rs:880-898`).
- Contract: [PROTOCOL.md](PROTOCOL.md) scene attribution 1149-1150, selection
  rules 2124-2142, opening view 2143-2153, repository's inside 2154-2156.
- Fixtures and tooling: oracles
  `Runtime/fixtures/architecture/<case>/expected.json` (ticket regex
  `scripts/check_architecture_oracles.py:33` accepts SM06–SM27 only;
  `scripts/run_architecture_oracles.py` `ticket_key` about 40-42, `--corpus
  DIR` repeatable, `--dump`; `scripts/verify.sh:34` runs `--ticket SM27`);
  projection fixtures `Core/Tests/AtlasCoreTests/Fixtures/Architecture/*.json`
  (publication bodies with the sha256 first line stripped; `atlas.*` has 7
  loose folders, `online-boutique.full` 21 loose and 26 systems,
  `solo-web.full` has counts, `fastapi-compose.full` has context overviews);
  Swift harnesses compile AtlasCore as a dylib
  (`scripts/test_architecture_projection.sh:7-11`,
  `scripts/measure_architecture_layout.swift`);
  `scripts/measure_architecture.py` drives `atlas-runtime analyze` directly
  (pass the profile explicitly: the app uses `everything` v1). Real corpus:
  `/Users/nayak/Documents/helpatlas/repo-map-research-2026-10-12/repos/`
  (atlas-snapshot, eShopOnWeb, excalidraw, full-stack-fastapi-template,
  laravel, microservices-demo, node-express-realworld-example-app, ripgrep,
  spring-petclinic, taxonomy) with `research/corpus-manifest.json` entries
  `{name, commit, files, licenses, origin, working_tree_unchanged}`; cal.com
  and kubernetes under `build/SM17/repos/`; the `atlas-current` oracle case
  uses `--corpus /Users/nayak/Documents` (this checkout).

### Agent side

- Activity: `Runtime/src/activity.rs` (`Observation` 14-28; `append` 50-70
  prunes to 4096 records / 8 MiB across all sessions on every append; `read`
  187-273 pages at most 128 events / 32 KiB; `validate` 97-157 lists
  source/kind pairs; `validate_owner` 83-96 ties only hook sources to the
  integration, so a new source is valid for any session). Swift mirror
  `Core/Sources/AtlasCore/Activity.swift:25-72`; `ActivityTimeline.apply`
  rejects a whole page on one unknown event (147-148): **the Rust and Swift
  validators ship together.** The app polls a page every 500 ms
  (`Atlas/Models/InspectionCoordinator.swift:172-176, 218-240`).
- `git_status` observer (`Runtime/src/git_activity.rs`; `Metadata` struct
  60-66 `{source, kind, value, file_id}`; `valid()` 74-95): created per
  session in the supervisor (`Runtime/src/supervisor.rs:277-283`), polled
  while the agent runs (461-467, `Event::Git`), supervisor pass every 10 ms;
  samples `git status --porcelain=v2 -z --untracked-files=all` every 2 s;
  emits `file_state` only on per-file state change (re-saving a dirty file is
  invisible); more than 1024 paths → `observer_state=unavailable`; stored by
  the server for any integration (`server.rs:1546-1566`), `at` stamped by the
  server.
- Hook `edit`: Claude `Edit`/`Write` only (`provider.rs:597-602, 729`;
  MultiEdit/NotebookEdit give no file); Codex never (`codex.rs:647-692`,
  asserted by `scripts/test_codex_activity.py:204`). `file_id` = standard
  base64 (padded) of the workspace-relative path bytes;
  `provider::file_identity` (628-674) accepts existing regular files inside
  the workspace, no symlink components, no `.git`.
- Integration values: `claude_hooks`, `codex_hooks`, `codex_terminal`, null
  (`AgentLaunch.swift:22-26`, `server.rs:785-805`). Terminal fallback (null,
  and `codex_terminal`): process_state + git_status + git_trace2 only; never
  `isWorking` (`Core/Sources/AtlasCore/Protocol.swift`, `isWorking` = running
  and agentState == "working"); glyph `checkmark.circle` while running
  (`Atlas/Views/AgentPresenceViews.swift:117-122`), label "Terminal open".
- Existing FSEvents watcher: `Runtime/src/architecture/watch.rs` (`notify =
  "=8.2.0"`, already a dependency): skips `.git`, nested repositories,
  submodules, Access events (192-275); classifies new paths with `git
  check-ignore` using repository-local rules only
  (`core.excludesFile=/dev/null`, 311-359), caches, learns ignored
  directories, forgets on `.gitignore`/index/HEAD change; 150 ms debounce;
  bounded state (MAX_PENDING 4096, MAX_CACHE 16384); started from
  `architecture/jobs.rs:358-362`; `retire_watcher` about 489-493 drops the
  native watcher on a detached thread. `inventory.rs` `reader()` (about 244)
  is the restricted Git runner.
- Token UI: touches come from read/edit/search events with a `file_id` plus
  `store.agentChangeTouches` (`WorkspaceCanvasView.swift:56-78`); live window
  5 s (`ArchitectureOverlay.swift:40-45`); glow/pulse only when `isWorking`
  (`AgentPresenceViews.swift:211, 230-231`); trail only on live moves; card
  flash 1.2 s (`ArchitectureMapViews.swift:115-126`); parked text "…, outside
  this view" (`AgentPresenceViews.swift:149-154`);
  `SessionActivityPresentation.swift:87` labels non-hook sources "Git" and
  31-34 says "File activity unavailable" for non-hook integrations.
- Tests to copy: `scripts/test_git_activity.py` (Shell provider with
  `/bin/sh`, writes into `session['workspace']`, paginated `events()`,
  `wait_event` 8 s, base64 file_id matching, isolation, overflow, privacy,
  stop under 0.7 s);
  `scripts/test_runtime.py::test_claude_activity_paths_privacy_concurrency_and_live_terminal_continuity`
  (1018-1187, fake claude and the real `claude-event` forwarder);
  `scripts/test_architecture_refresh.py:39-120` (ignored outputs);
  `Core/Tests/AtlasCoreTests/{ActivityTests,AgentPresenceTests,ArchitectureOverlayTests,ArchitectureProjectionTests,ArchitectureMapTests}.swift`.

### External facts

- Candidate corpus repositories (all exist; classic Xcode verified by zero
  `PBXFileSystemSynchronizedRootGroup` code-search hits): `kickstarter/ios-oss`,
  `mozilla-mobile/firefox-ios`, `signalapp/Signal-iOS`,
  `wikimedia/wikipedia-ios` (classic PBXGroup projects); `android/nowinandroid`
  (Gradle), `wagtail/wagtail` (Django, pyproject), `zulip/zulip` (Django and
  node), `ytdl-org/youtube-dl` (setup.py only), `immich-app/immich` (TS, Dart,
  compose), `nestjs/nest` (TS monorepo), `flutter/samples`,
  `terraform-aws-modules/terraform-aws-vpc`, `redis/redis` (C, Makefile),
  `dotnet/eShop`, `mastodon/mastodon`. Octoverse 2025: TypeScript first,
  Python second; Python, JS, TS, Java, C++ and C# are about 80% of new
  repositories.
- Other agents' hooks (for post-release Tier A adapters, not this sprint):
  Gemini CLI has `BeforeTool`/`AfterTool`/`Notification`/`SessionStart`/
  `SessionEnd` with stdin JSON `session_id, cwd, hook_event_name, timestamp,
  tool_name, tool_input, tool_response{llmContent, returnDisplay, error}`;
  tools `read_file`/`write_file`/`replace` take `file_path`,
  `glob`/`grep_search` `path`, `run_shell_command` `command`/`dir_path` with
  `Exit Code` in the result; settings precedence project
  `.gemini/settings.json` < user `~/.gemini/settings.json` < system
  (`GEMINI_CLI_SYSTEM_SETTINGS_PATH` relocates the system file); project
  hooks are fingerprinted and re-warned on change (geminicli.com/docs/hooks,
  /docs/hooks/reference, /docs/tools/file-system, /docs/tools/shell).
  OpenCode's plugin API is being reworked (`@opencode/plugin` V2,
  Effect-based; `tool.execute.before/after`, `event` with `file.edited`):
  unstable. Cursor CLI: `afterFileEdit`.

## Design principles (apply to every ticket)

- Two layers on each side. Repositories: the `structure` baseline reaches the
  overview (AM2) and manifest adapters enrich it (AM3 and post-release work).
  Agents: the workspace write watcher is the baseline for every provider
  (AM4/AM5); hook adapters enrich with reads, searches, approvals and turns.
- Measure, don't guess: AM1 produces the baseline numbers before AM2/AM3
  change anything; AM6 re-measures and sets the release gate.
- No name heuristics in the runtime (a folder name is never a role); the
  projection may rank by name (PROTOCOL rank rule 5) but never hides files.
- Every ticket: one observable result, the checks named below with exit
  status recorded, lasting docs updated in the same change, one fresh
  subagent review (blockers and majors only) before fast-forwarding `main`,
  logs under `build/AMn/`, then the Play folder updated (CLAUDE.md).
- Model tag for every ticket: **Claude Opus 5.5 / high**, alternative
  **GPT-6.1 Sol / High** (Codex session). Run the model check (AGENTS.md)
  before starting.
- Commit subjects `AMn: <observable result>`; the body carries the checks
  with exit status, the review outcome and any check not performed.

## Tickets

Order: AM1 → AM2 → AM3 → AM4 → AM5 → AM6. AM2 (Swift) and AM3 (Rust) touch
disjoint trees and may run in parallel on two task branches. AM4 and AM5 are
sequential. Ticket tag for commits and oracle facts: `AMn`.

### AM1 — Map corpus and the "drawn home" metric (baseline first)

**Result:** `python3 scripts/measure_map_coverage.py --out build/AM1/baseline
--corpus <dir> [--corpus <dir>…] [--manifest scripts/map_corpus.json]` writes
`report.json` and `report.md` with one row per repository: files
(`git ls-files` at the pinned commit), overview cards, loose folders
(`source_group`s in `scope.children[repository]`), **the percentage of files
whose owner chain reaches a drawn node** on (a) the whole-repository overview
and (b) the opening scene the app would show, the count of repository-owned
files (the `MAX_OWNED_PATHS` truncation case), analysis and projection times.
The baseline is recorded in [MAP_SUPPORT_MATRIX.md](MAP_SUPPORT_MATRIX.md)
under a new "Drawn homes" table before AM2 lands.

**Design:**

- Runtime side: reuse `scripts/measure_architecture.py`'s `worker_run`
  plumbing (`atlas-runtime analyze`, release binary, explicit
  `profile={'id': 'everything', 'version': 1}`); keep the header-stripped
  publication bodies under `--out/publications/<name>.full.json` (not in a
  deleted tempdir).
- Projection side: a Swift harness `scripts/measure_map_coverage.swift`
  compiled against AtlasCore exactly like
  `scripts/test_architecture_projection.sh:7-11`. Per publication:
  `ArchitectureProjection`, `ArchitectureSceneRequest.initialOverview`, the
  opening scene through `openingFocus` (the rule the app applies in
  `ArchitectureMap.swift:161-171`), `ArchitectureOwnershipIndex.owner(of:)`
  for every path from a `files.txt` the Python side writes from
  `git ls-files -z`, and `drawn(owner)` = owner or nearest ancestor present in
  the scene's `entityByNode`. Expose a small public helper in
  `ArchitectureOverlay` for that rule and call it from both the app and the
  harness, so the metric and the app agree by construction. Output JSON; no
  layout needed (`entityByNode` follows from the scene's cards, ports and
  group without ELK: cards → `nodeID`, ports → `nodeID`, group → `nodeID`).
- Corpus: a new in-repo manifest `scripts/map_corpus.json` listing every
  repository with `name, origin, commit (40 hex), license, stacks, notes`.
  Existing clones (the helpatlas corpus and `build/SM17/repos/`) are
  referenced by name; new ones are fetched at the pinned commit into
  `build/Corpus/repos/<name>` (gitignored) with `git init && git remote add
  origin <url> && git fetch --depth 1 origin <sha> && git checkout FETCH_HEAD`
  (a `--fetch` option; never modifies the helpatlas folder). Add, pinned at
  the commit current on the day AM1 runs: `wikimedia/wikipedia-ios`,
  `mozilla-mobile/firefox-ios`, `kickstarter/ios-oss` (classic Xcode;
  first-user stack), `wagtail/wagtail`, `zulip/zulip`, `ytdl-org/youtube-dl`
  (Python layouts the matrix lists as unsupported), `immich-app/immich`,
  `nestjs/nest` (TS monorepos), `android/nowinandroid`, `redis/redis`,
  `flutter/samples`, `terraform-aws-modules/terraform-aws-vpc` (breadth).
  Record each license in the manifest (analysis only, nothing redistributed).
  Also the current checkout as `atlas` (corpus dir `/Users/nayak/Documents`,
  as the `atlas-current` oracle does). Disk use about 3 GB.
- Report columns as above and a `--gate N` option that exits 1 when any
  repository's whole-overview drawn-home percentage is below N (AM6 sets it).

**Checks:** the script on the full corpus (exit 0, logs under `build/AM1/`); a
unit test for the drawn-home computation on the checked-in fixtures
(`atlas.full` must report `Atlas/`, `docs/`, `scripts/` and root files as
homeless today; `fastapi-default.full` 100%); `cargo build --locked --release`
unchanged; `swift build` of the harness. No app change, so no Debug build.
**Docs:** MAP_SUPPORT_MATRIX.md ("Drawn homes" table with the baseline, and
how to rerun), [DEVELOPMENT.md](DEVELOPMENT.md) (the command, the corpus
folder, disk use). **Review:** fresh subagent on the metric's correctness
against `ArchitectureOverlay.build` and the manifest's pins.

### AM2 — Loose folders and the repository card on the overview

**Result:** on every overview (whole repository and any context), each
non-peripheral `source_group` that is a direct child of the repository and
has no system card above it is drawn as a card; the remaining
repository-owned content (peripheral folders: root "Project files",
dot-folders, `assets`, `docs`, and folders whose package belongs to another
context) is drawn as **one repository card**, titled with the repository
name, listed last, never omitted. An agent editing `AGENTS.md` or
`docs/WORKTABLE.md` stands on the repository card; one editing
`Atlas/Views/*.swift` stands on the `Atlas` card. On the whole-repository
overview, every file has a drawn home (the AM1 metric reads 100% except for
`MAX_OWNED_PATHS` truncation).

**Design (`Core/Sources/AtlasCore/ArchitectureProjection.swift`):**

- New `overviewCards(_ scope: Scope) -> (cards: [String], repository: String?, members: [String])`:
  `systems = systems(scope)` (unchanged function; `openingFocus` and the
  focus-scene port fallback keep depending on it); `owner = cardOwners(scope,
  cards: Set(systems).subtracting([repositoryID]))`; `loose =
  (scope.children[repositoryID] ?? []).filter { kind == .sourceGroup &&
  owner[$0] == nil && !isPeripheralGroup($0) }`; `drawn = (systems + loose)
  − {repositoryID}` in `SceneOrder`; `members = insideMembers(repositoryID,
  scope).filter { kind == .sourceGroup && !drawn.contains($0) }`; the
  repository card is appended last iff `members` is non-empty. With no
  systems at all the same rule applies (loose folders become cards, the
  repository card holds the rest; with nothing loose, today's single
  repository card with all members remains). Do **not** use
  `source_file_count` (absent in older publications, 0 for Java, Kotlin, C,
  Ruby, PHP). Context overviews use the same code path; "top" members whose
  parent is out of scope stay on the repository card's member list (keeps
  `aChosenWorkspaceContextOpensOnItsPackage`).
- `overviewScene`: `cardIDs = overviewCards(scope).cards`; `owner =
  cardOwners(scope, cards: Set(cardIDs))` so folder cards and the repository
  card own their files for edges, `boundaryChildren` and `internalRelations`
  (imports between loose folders are now drawn by the existing edge loop);
  the repository card is exempt from `maxCards` ranking (rank the others
  against `maxCards − 1`); `makeCard(repo, …, members:)` takes an explicit
  member list (new optional parameter defaulting to `insideMembers`); basis
  for the repository card from `basis(entity)`.
- `openingFocus`: remove the source-count branch (its case, one system plus
  loose folders, is now a multi-card overview). New rule: open on a focus
  only when `systems(scope).count == 1` and the overview's cards are that
  system plus at most the repository card; then `deepestSingle` as today, and
  only when that scene has two or more cards. So pixel-pane (one target and
  the repository card) still opens inside; solo-web/tigermonkey (one package
  plus loose folders) now open on their overview. **Visible change; an
  acceptance item for the user.**
- `focusScene` port fallback: `cardOwners(scope, cards:
  Set(overviewCards(scope).cards))`.
- `disambiguate`: a `.repository` entity's qualifier is "repository" (never
  its root path).
- `outline`: when the repository is a card, list it last with the card's
  members (`previews + hidden`) as its children instead of `insideMembers`.
- Optional (recommended, documented as rank rule 5): treat folder names
  ending in `.xcodeproj`/`.xcworkspace` as peripheral.
- `ArchitectureOverlay.build` (`ArchitectureOverlay.swift:153-158`):
  `node(path) = ownership.owner(of: path).flatMap { drawn($0.id) }`; drop the
  repository special case. Repository-owned files then map to the repository
  card on an overview, to the group node inside the repository, and park
  inside another system's focus scene (still truly "outside this view").
  Update the doc comments on `ArchitecturePresence.node` and `outside`.
- No app change needed: `WorkspaceCanvasView.agentTokens` hosts any node with
  a frame; `ArchitectureTokenPlacement` treats the repository card as a
  `.system` host; `agentActivity` reads "Edited AGENTS.md in atlas". No
  runtime change (`count_files` stays; `basis()` already falls back to
  "N files").

**Tests:** update `ArchitectureProjectionTests.swift`
`runtimeComposeTierGivesTheSixServiceOverview` (361, 401-402: six services
plus `scripts`, `hooks`, `img` cards plus the repository card per context),
`aLoneSystemOpensOnItsInside` (486-497 → `aLoneSystemBesideLooseFoldersStaysOnItsOverview`:
`openingFocus == nil`, card titles, repository card previews `[Project files,
.github]`, import edges drawn), `anInsideWithOneCardOpensThatCardsInside`
(537-555: still opens `g.app`; assert overview cards `[target, repo]`),
`theRepositoryInsideKeepsFoldersWhosePackageIsInAnotherContext` (582-583:
cards `[db, g.scripts, repo]`, members `[g.docs, g.api, g.web]`);
`ArchitectureMapTests.swift:92-114` (switch the opening fixture to
`solo-python.full`, assert solo-web `stack.count == 1`);
`ArchitectureOverlayTests.swift` 33/92 (`docs/WORKTABLE.md` counts on the
repository card; `s2.node == repositoryNode`). New tests:
`everyFileHasADrawnHomeOnTheWholeRepositoryOverview` over all fixtures (every
decoded owned path resolves through the overview's `entityByNode`),
`theRepositoryCardIsNeverOmittedPastMaxCards` (extend the 1,200-card synthetic
at about 217), `looseFoldersImportEdgesAreDrawnOnTheOverview`,
`theOutlinePlacesTheRepositoryLastWithItsPeripheralFolders`,
`aRepositoryFileStandsOnTheRepositoryCardOnTheOverviewAndParksInsideASystem`.
**Checks:** `swift test --package-path Core` (with the env from
`scripts/verify.sh:55-56`), `scripts/test_architecture_projection.sh`,
`scripts/test_architecture_map.sh`,
`scripts/architecture_projection_fixtures.py --check`, AM1's metric on
`atlas.full` (now 100%), private Debug build. No new oracle (no publication
change). **Docs:** PROTOCOL.md 1149-1150 (attribution to the repository
card), 2124-2142 (new **Loose folders (AM2)** bullet after **Systems**: the
rule, "listed last, never omitted", context overviews use
`scope.children[repository]`; rank rule 5 if `.xcodeproj` is added),
2143-2153 (**Opening view** rewritten), 2154-2156 (the repository's card
stands for its peripheral folders and own files); [MAP_GUIDE.md](MAP_GUIDE.md)
"Reading the map" and "Agents on the map" (a token waits beside its project
only inside a system that doesn't hold its file);
[UI_ACCEPTANCE_CHECKLIST.md](UI_ACCEPTANCE_CHECKLIST.md) 159-165 (one-system
projects: tigermonkey opens on its overview with a repository card;
pixel-pane unchanged) and 192-225 (edit `README.md` or a `docs/` file: the
token stands on the repository card); MAP_SUPPORT_MATRIX.md structure row.
**Review:** fresh subagent; ask specifically whether any file can still be
homeless on the whole-repository overview other than `MAX_OWNED_PATHS`
truncation, and whether `openingFocus` regressed pixel-pane. **Risks:** noisy
folder cards (`img`, `public`) on some repositories (AM6's counts decide
whether rank rule 5 grows); the opening-view change.

### AM3 — Classic Xcode targets own the folders they compile

**Status (October 27):** implemented on `claude/am-sprint` (`47a9305`,
repairs `9c60de5`, `dfca926`, `84f0f41`), fresh review CONFIRMED, Linux checks only. Differences from the design below:
only application and library targets claim folders (test bundles still
block); a compiled directory reference gives its own folder; an unlocatable
compiled file withholds the project's folders (`unsupported_construct`).
Pending on the Mac: Core fixture regeneration, Core `swift test`, Debug
build, merge, Play update; AM1's before/after numbers once AM1 exists.

**Result:** an Xcode target that lists its files through a Sources build
phase and PBXGroups (classic projects: Atlas itself, kickstarter/ios-oss,
firefox-ios, Signal-iOS, wikipedia-ios) owns the top-level folders holding the
files it compiles, so on Atlas's map the `Atlas` folder (Views, Models) sits
inside the `atlas` application card, and the AM1 metric for the classic Xcode
corpus repositories attributes their app code to target cards instead of
loose folder cards.

**Design (`Runtime/src/architecture/swift.rs` `Xcode::targets` 710-779):**

- For each `PBXNativeTarget`, walk `buildPhases` → `PBXSourcesBuildPhase` →
  `files` → `fileRef` → `project.locations[ref] == Some(Some(path))`, exactly
  as `launch.rs:1060-1100 compilers()` does, under one 500,000-step budget per
  project (past it: keep today's synchronized paths only, add an
  `analysis_budget` note).
- Folder rule: a derived folder is the first path segment after the project's
  root (the directory holding the `.xcodeproj`, repository-relative). Skip
  files directly in that root, segments ending in `.xcodeproj`/`.xcworkspace`,
  and the root itself. A folder that also holds a file compiled by **another
  target of the same project** (or equals or nests another target's
  synchronized folder) is ambiguous and owned by nobody. `owned_paths =
  synchronized ∪ exclusive derived folders`, `is_safe_relative`, sorted
  unique, capped at `MAX_OWNED_PATHS` with `owned_paths_truncated`. Nothing is
  derived when `locations` is empty (`projectDirPath`/`projectRoot` set) or
  the budget is exceeded. The entity keeps `project.cite(target_id)` as
  proof.
- `packages::reparent_groups` (`packages.rs:1714-1796`): index every owned
  path of every application/library as an adoption root (today only
  single-path packages adopt), smallest ID wins per root. Needed for targets
  with several folders (firefox-ios, Signal) so the map doesn't show both a
  target card and loose folder cards for the same code. Unit test
  `a_package_with_several_folders_adopts_each_of_them`.
- Containment validation holds by construction; the target beats the
  equal-path `dir:` group for files directly in the folder (verify counts in
  the dump; not a blocker).
- Oracle: add to `Runtime/fixtures/architecture/atlas-current/expected.json`
  the entity `{key: "app-folder", kind: "source_group", name: "Atlas",
  parent: "app", ticket: "AM3", cite: [atlas.xcodeproj/project.pbxproj, the
  `A00000000000000000000011 = {isa = PBXGroup; … path = Atlas; …}` line]}` and
  a README line. Widen `TICKET` in `scripts/check_architecture_oracles.py:33`
  to accept `AM[0-9]`; make `ticket_key` in
  `scripts/run_architecture_oracles.py` order `AM*` after every `SM*`;
  `scripts/verify.sh:34` → `--ticket AM3`; mention AM tickets in
  `Runtime/fixtures/architecture/README.md`.
- Regenerate `Core/Tests/AtlasCoreTests/Fixtures/Architecture/atlas.full.json`
  and `atlas.structure.json` from the dump (so AM2's tests see `Atlas` under
  the target) and adjust `atlasOverviewShowsItsSwiftAndRustSystems` (about
  143) if needed.

**Tests:** new `mod classic_tests` in `swift.rs` beside `context_cap_tests`
(about 1042-1060) with a small pbxproj literal: targets `App` (compiles
`App/A.swift`, `App/B.swift`, `Shared/S.swift`, `main.swift`) and `AppTests`
(`AppTests/T.swift`, `Shared/S.swift`) → `App` owns `[App]`, `AppTests` owns
`[AppTests]`, `Shared` nobody, root file ignored, `.xcodeproj` never; a
budget-exceeded case keeps synchronized paths only;
`scripts/test_swift_graph.py` if it asserts target `owned_paths`. **Checks:**
`cargo fmt --manifest-path Runtime/Cargo.toml --check`, `cargo clippy
--locked --manifest-path Runtime/Cargo.toml --all-targets -- -D warnings`,
`cargo test --locked --manifest-path Runtime/Cargo.toml`, `python3
scripts/check_architecture_oracles.py --corpus … --corpus
/Users/nayak/Documents`, `ATLAS_RUNTIME=<release> python3
scripts/run_architecture_oracles.py --ticket AM3 --corpus … --dump
build/AM3/dump` (all pass, none newly skipped), Core `swift test`, AM1's
metric on the classic Xcode corpus repositories (before/after numbers in the
commit), private Debug build. **Docs:** PROTOCOL.md about 2044-2066 (Xcode
ownership: Sources-phase folders, the ambiguity rule, the budget),
MAP_SUPPORT_MATRIX.md Swift row, MAP_GUIDE.md table row 80. **Review:** fresh
subagent; ask whether the folder rule can ever claim a folder another target
compiles from, and whether `reparent_groups`' generalization changes any
existing fixture.

### AM4 — Provider-independent workspace write watcher (runtime and validators)

**Status (October 27):** implemented on `claude/am-sprint` (`1e9225d`,
`4b19d5e`), fresh review PASS, Linux checks only (inotify). Difference from
the design below: `watch.rs`'s helpers are shared as `pub(crate)` functions
(`classify_within` takes the deadline) instead of an `IgnoreClassifier`
struct. Pending on the Mac: Core `swift test` (the Swift changes are
uncompiled), Debug build, the app run with a Shell task, FSEvents behavior,
merge, Play update.

**Result:** while a task's agent runs, every write to an existing regular
file inside its workspace (by any program: Claude's `sed -i`, Codex's
`apply_patch`, Gemini CLI, OpenCode, a custom command, a formatter) produces
an activity observation `workspace_watch / edit / write` with the file's
`file_id`, within about 250 ms, coalesced per file per window, rate-capped,
with gaps and availability reported like the Git observers, for every
integration (null, `claude_hooks`, `codex_hooks`, `codex_terminal`). The Core
validator accepts the new source so the app's activity feed never stalls;
the inspector labels it "Workspace".

**Design:**

- Vocabulary (`Runtime/src/activity.rs` `validate` 97-157 and
  `Core/Sources/AtlasCore/Activity.swift:32-56`, same change):
  `("workspace_watch", "edit")` value `write` with `file_id`;
  `("workspace_watch", "observer_state")` `available|unavailable`;
  `("workspace_watch", "observer_gap")` `tracking_limit|queue_pressure`.
  `validate_owner` unchanged (valid for any integration); `actor_id`/`call_id`
  stay rejected for non-hook sources.
- New module `Runtime/src/workspace_watch.rs` (`mod workspace_watch;` in
  `main.rs`), `pub struct Watcher`, created in `supervisor::run_owned` right
  after `git_observer` (`supervisor.rs:277-283`) from the canonical
  `session.workspace` (a non-symlink directory) and `git_common_dir`; failure
  → one `observer_state=unavailable`; success → `observer_state=available`
  first. Polled beside the Git observer only while `stopping.is_none() &&
  exit_code.is_none()` (461-467), at most once per 50 ms, at most 16 events
  per poll (the `git_activity.rs:652-688` pattern).
- Native watcher: `notify::recommended_watcher` (FSEvents) recursive on the
  workspace. Callback (mirror `watch.rs:192-275`): `Err` → failed;
  `need_rescan()` → lost; drop `Access`, `Modify(Metadata)`, `Remove`, `Other`;
  keep `Create`, `Modify(Data|Name|Any)`, `Any`. Per path: skip empty, `.git`,
  `.git/…`, learned-ignored directories, nested repositories; a `.gitignore`
  write forgets learned rules. Insert into `pending` (MAX_PENDING 1024; past
  it set `overflow`).
- Ignore classification: factor `watch.rs`'s `query`, `classify`,
  `nested_root`, `under`, `below_any`, `file_name`, `own_git_dir`, `Places`
  into a `pub(crate) struct IgnoreClassifier` (bounded as today) and reuse it
  from both watchers; the existing test
  `ignored_output_is_never_a_change_and_source_always_is` guards the refactor.
  `classify` uses `inventory::reader(root, common, deadline)` (`git
  check-ignore`, repository-local rules, `core.excludesFile=/dev/null`) with a
  2 s deadline; a linked worktree is accepted. No name heuristics
  (`node_modules` counts if the repository doesn't ignore it; the rate cap
  bounds it). A failed classification drops the batch (never emits
  unverified edits) and reports `queue_pressure` once.
- Worker thread `atlas-workspace-watch`: condvar wait; `DEBOUNCE` 250 ms
  window (all paths pending at the window's end form one batch, so a file
  saved every 50 ms yields one edit per 250 ms); classify;
  `file_identity(workspace, path)` per kept path (`provider.rs:628-674`: so
  deletions, directories, symlinks and outside paths never count); emit
  through `mpsc::sync_channel(256)` (full → `queue_pressure` in `poll()`).
  `RATE_LIMIT` 16 edits per rolling second per session; beyond it drop the
  rest of the batch and emit `observer_gap=tracking_limit` once per episode
  (an episode ends after a full second under the cap); `overflow` likewise.
  `lost` → `unavailable` before the next batch, then `available` with it; a
  watcher `Err` → `unavailable` for the rest of the session (git_status still
  covers changes). Debug-only env overrides `ATLAS_WORKSPACE_WATCH_DEBOUNCE_MS`
  and `ATLAS_WORKSPACE_WATCH_RATE_LIMIT` (pattern `watch.rs:41-48`).
- Lifecycle: `Drop` sets stopped, notifies, drops the native watcher on a
  detached thread (`retire_watcher` pattern), never joins the worker (it may
  be inside `git check-ignore`); stop stays under the existing 0.7 s budget.
- Plumbing: `supervisor::Event::Workspace { observation: git_activity::Metadata }`
  (the struct is already generic); server `event()` handles `Event::Git |
  Event::Workspace` in one arm (stored for any running session, `at` stamped
  by the server). Supervisor and server are one executable, so no skew.
- Duplicates with hook edits: accept both, newest wins (same path → the token
  doesn't move; badges count distinct files; the card flash restarts within
  250 ms and reads as one flash). No cross-source deduplication.
- `append`'s prune cost: at most 16 appends per second per session after the
  cap, below what git_status bursts already produce; leave `append` alone,
  assert terminal responsiveness in the rate-cap test; a follow-up may replace
  the window query if AM6 measures pressure. The 4,096-record window fills
  sooner ("Only part of this session's history is retained" appears earlier):
  document it.
- Minimal presentation: `SessionActivityPresentation.title`
  (`SessionActivityPresentation.swift:87`) names `workspace_watch`
  "Workspace" so rows never read "Git edited a file" (full wording in AM5).

**Tests:** new `scripts/test_workspace_watch.py` (copy `setUp`, `start_shell`,
paginated `events`, `wait_event`, `command` from
`scripts/test_git_activity.py:25-78`; register in `scripts/verify.sh` after
`test_git_activity.py`):

1. saves become edits and repeated saves repeat (write `README.md` → an edit
   with the base64 file_id; write again after 0.5 s → a second edit; ten
   writes in 100 ms → 1–2 edits after 1 s);
2. ignored outputs, symlinks, nested repositories, `.git` internals, outside
   paths and deletions produce no edit while a control write does;
3. two sessions keep their own workspaces;
4. rate cap: 200 distinct files in about 0.3 s → `observer_gap/tracking_limit`,
   edits ≤ 16 × seconds + 16, a later single write still arrives, and
   `command(session, "printf ok")` is acknowledged within 5 s;
5. stop is prompt (under 0.7 s) while a background loop writes;
6. a `claude_hooks` fake (the `test_runtime.py:1018-1040` fixture) whose
   `Write` yields both `claude_hooks/edit` and `workspace_watch/edit`;
7. privacy: serialized events never contain the workspace path.

Adjust `scripts/test_codex_activity.py` and `scripts/test_runtime.py` helpers
that read one 128-event page: paginate (as `test_git_activity.events` does)
or filter by source where counts matter; `test_codex_activity.py:204` stays
(it filters `codex_hooks`). Rust unit tests in `workspace_watch.rs` via a
`detached` constructor feeding `observe()` directly: coalescing,
metadata/access/remove never edit, ignored/nested/`.git` never edit, symlinks
and missing files have no identity, one gap per episode and recovery, pending
overflow is a tracking limit, drops flip availability, stop doesn't wait for
classification; an `activity.rs` vocabulary test (valid for `integration:
null`, `read`/`search` and `actor_id` rejected). Swift `ActivityTests`:
`workspaceWatchObservationsValidateForAnyIntegration` (and a page containing
them is accepted by `ActivityTimeline.apply`). **Checks:** `cargo fmt
--check`, clippy `-D warnings`, `cargo test --locked`, the new suite plus
`test_runtime.py`, `test_codex_activity.py`, `test_git_activity.py`,
`test_terminal_shutdown.py`, `test_architecture_refresh.py` (the classifier
refactor), Core `swift test`, private Debug build; run the app with the new
runtime (start a Shell task in a fixture repository under
`ATLAS_TEST_DATA_DIR`, write a file, see the `Workspace` row in the
inspector). Include the interruption case: kill the supervisor mid-burst and
confirm the session's later restart observes again. **Docs:** PROTOCOL.md
producers paragraph (about 267) and a new `### Workspace writes (AM4)` after
the Git observations section (about 284): vocabulary, file identity rule,
window, cap, gaps, availability, repository-local ignore rules, "whoever
writes counts", a partial observation and not an audit;
[ARCHITECTURE.md](ARCHITECTURE.md) "Agent observation" (105-128) bullet;
[PROVIDER_RELEASE_CONTRACT.md](PROVIDER_RELEASE_CONTRACT.md) table rows for
`codex_terminal` and the fallback tier ("files the agent writes are observed
from its workspace; reads need hooks"). **Review:** fresh subagent; ask about
data preservation (the watcher never writes to the workspace), stop latency,
the rate cap's starvation behavior, and the validator pairing.

### AM5 — Any agent looks busy while it writes, and its edits move its token

**Result:** a terminal-fallback task (Gemini CLI, OpenCode, custom command,
`codex_terminal`) whose agent writes files gets the same token behavior as a
hooked one: the token moves to the card holding the file within about a
second, shows the file name, the card flashes, the Tasks row reads "Edited
README.md in atlas", and the token glows and pulses while writes are recent
(the 5 s live window), then settles with a terminal glyph instead of a
checkmark; the inspector says "Edits are observed from the workspace; reads
need hooks" instead of "File activity unavailable". Hooked tasks keep
hook-driven Working and also move on watcher edits.

**Design:**

- `WorkspaceCanvasView.overlaySessions` (`Atlas/Views/WorkspaceCanvasView.swift:56-78`)
  already turns any source's `edit` with a `file_id` into a `.edit` touch;
  verify, keep `store.agentChangeTouches` as the fallback, fix the ledger's
  doc comment.
- Busy rule in Core next to `isWorking` (`Protocol.swift`):
  `isBusy(liveTouch:)` = `isWorking || (state == .running && agentState == nil
  && liveTouch)`. Observed providers keep hook-driven Working.
- Plumbing: `AgentActivityBoard` (`Atlas/Models/AtlasStore.swift:37-39`) gains
  `live: Set<String>` published by the canvas from its spots
  (`WorkspaceCanvasView.swift` about 479-481); the canvas schedules a one-shot
  re-evaluation when the oldest live touch leaves the window so the glow ends
  without new events; `store.isBusy(session)` wraps the rule.
- Views (`Atlas/Views/AgentPresenceViews.swift`): `agentStateGlyph` for
  running and `agentState == nil`: busy → nil (the dot pulses), else
  `terminal` muted (replaces `checkmark.circle`, 117-122); `AgentTokenView`,
  `AgentDot`, `AgentRowMark`, `AgentNameLabel`, `AgentHoverCard`,
  `agentStatus` use `isBusy` ("Working" in accent while busy, else "Terminal
  open").
- `SessionActivityPresentation` (Core): file activity counts `claude_hooks`,
  `codex_hooks` and `workspace_watch`; `fileSummary` for every session; new
  `fileActivityNote` = hooks ? nil : "Edits are observed from the workspace;
  reads need hooks"; titles "Workspace: file written", "Workspace writes
  observed/unavailable", "Workspace activity incomplete: …"; detail keeps the
  decoded path; the inspector shows the note.
- PROVIDER_RELEASE_CONTRACT.md tier wording: Tier A hooks (Claude Code,
  Codex: reads, edits, searches, approvals, turns); Tier B workspace (any
  command in the terminal: edits and Git state, busy while writing; no reads,
  approvals or finished turns); Tier C manual (observation off). Gemini CLI
  and OpenCode move from "experimental terminal options" to Tier B in the
  worktable's release-scope table.

**Tests:** the `isBusy` truth table (running + nil + live → true; running +
nil + not live → false; hooked `ready` + live → false; stopped → false) in
`ProtocolTests`/`AgentPresenceTests`; `SessionActivityPresentationTests`
(nil-integration session with `workspace_watch/edit` → `fileSummary ==
"Edited 1"`, row title/detail, the note; a hooks session shows no note;
update `gitCleanTransitionsRemainFileHistoryAndNeverWholeWorkspaceStatus`);
`ArchitectureOverlayTests` (a `workspace_watch` edit positions and lights the
card like a hook edit). **Checks:** Core `swift test`, private Debug build;
hands-on with a `/bin/sh` custom task running `echo x >> README.md` in a
fixture repository under `ATLAS_TEST_DATA_DIR` (token moves, glows, settles;
record it as the user's visual acceptance, pending). **Docs:** MAP_GUIDE.md
"Agents on the map", UI_ACCEPTANCE_CHECKLIST.md agents block (the custom-task
scenario; a Codex terminal-mode task moves on edits),
[ATLAS_HELP.md](ATLAS_HELP.md) if it describes provider support, the
worktable's release-scope "Providers" row. **Review:** fresh subagent on the
busy rule's edge cases (a hooked task in `ready` with a late watcher edit must
not glow) and the glow's end without events.

### AM6 — Re-measure, set the gate, finish the docs

**Result:** AM1's script rerun on the full corpus after AM2–AM5 shows 100%
drawn homes on the whole-repository overview for every repository (any
exception is a listed `MAX_OWNED_PATHS` truncation), opening-scene
percentages and card counts reported, no regression in
`scripts/measure_architecture.py` timings; `--gate 100` is wired into
`scripts/verify.sh` for the checked-in fixtures (not the network corpus); the
support matrix, map guide, acceptance checklist, provider contract and
worktable describe the new behavior; the worktable's release-scope table
lists Tier B providers. The sprint is closed in the worktable (State: one
paragraph; Known limits: anything the numbers show, such as noisy folder
cards or truncation cases), this file is deleted, and the release candidate
steps (R4–R6) resume.

**Checks:** `scripts/measure_map_coverage.py` (corpus, exit 0, report under
`build/AM6/`), `scripts/measure_architecture.py` on the nine SM17
repositories (timings within the matrix's targets), `bash scripts/verify.sh`
(full regression; about 31 min; exit 0), local Markdown link check, `git diff
--check`. **Docs:** MAP_SUPPORT_MATRIX.md (Drawn homes and Measured),
UI_ACCEPTANCE_CHECKLIST.md, PROVIDER_RELEASE_CONTRACT.md, MAP_GUIDE.md,
WORKTABLE.md. **Review:** one independent review of the sprint's combined
diff against the two invariants (blockers and majors).

## Not in this sprint (follow-ups in the worktable)

- Hook adapters for Gemini CLI (research above: events, payload, settings
  precedence) and OpenCode (API in flux); Cursor CLI.
- Python packages declared by Poetry or `setup.py` only, and
  `source_file_count` for Java, Kotlin, C/C++, Ruby and PHP: after AM2 these
  repositories get folder cards; package entities and import edges come after
  release, prioritized by AM6's corpus numbers.
- Replacing `append`'s prune window query (only if AM6 measures pressure).
- Deduplicating hook and watcher edits in the UI.
