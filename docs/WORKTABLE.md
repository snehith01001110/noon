# Atlas worktable

The resume point: release scope, current state, what's next, what waits on
the user and the known limits. [AGENTS.md](../AGENTS.md) has the working
rules. Keep this file short: finished work goes in a commit message and, in
a line, under State; `git log` is the history. Everything this file held
until November 6, 2026 (finished tickets with their checks and reviews) is
in [HISTORY.md](HISTORY.md).

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. |
| Hardware / OS | Apple Silicon only; macOS 14 (Sonoma) or later from the next release (the user's decision, November 2; 0.1.0 and 0.1.1 need 27.0). Tested on 27.0.1; 14 and 15 are tested by the user on a second Mac before a release claims them. Future macOS versions are maintained as they ship, never claimed in advance. Intel is deferred. |
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`, and new Claude Code releases with `scripts/check_claude_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. |
| Distribution | Signed, notarized direct download. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. |
| Prompts and transcripts | Atlas never reads them, so a task row shows no generated title or last message. |

## State (November 9, 2026)

- **SSH hosts sprint, runtime side (November 9, the user's "execute this
  sprint"):** SH0 (the runtime builds, passes its Rust tests and serves on
  Linux; `platform.rs`), SH1 (`serve --listen`/`attach`: a runtime that
  outlives its client, newest client wins, idle exit), SH2 (static musl
  host runtimes in the bundle, 8.9/8.1 MB gzipped; installer; a real-sshd
  fixture; install and attach through OpenSSH with a task surviving a
  dropped connection) and SH7's runtime half (`session.output wait_ms`:
  echo 12–24 ms). On branch `claude/amazing-maxwell-1flcw4`, not yet in
  `main`: done in a Linux cloud session without Xcode. Checks: clippy on
  Linux and (cross, through zig) aarch64-apple-darwin, cargo test 640 + 76,
  test_listen 9, test_output_wait 4, test_remote_host 7, 44 runtime suites
  on Linux (13 listed in `scripts/linux/skips.txt` with reasons): exit 0.
  Two fresh Opus reviews: SH0–SH2 two majors (a stalled client froze the
  control loop; socket paths past macOS's 104 bytes in a task workspace),
  SH7 one major (a polled streaming task lost its output batch): repaired
  and confirmed. Not run: the macOS runtime and app tiers and the Debug
  build (the new Xcode phase included). Opus 5.5 at **medium** effort (the
  sprint is tagged high+; warned, proceeding on the user's instruction).
- **0.2.0 published publicly (November 8):** the user said "release",
  explicitly overrode the publication model gate, then said "piblicize it".
  `noon-releases` is PUBLIC; `v0.2.0` is published as latest, holding exactly
  `Noon.zip` and `appcast.xml`. Apple Accepted
  RC13 (`f94ea544-6370-4dcf-bc31-f8bd040999ab`); stapled app and extracted
  ZIP pass strict signatures, ticket validation and Gatekeeper. Final ZIP
  `build/RC13/final/Noon.zip` SHA-256
  `55e2c5e59ae58254064ed9254b6b9f7b4a76d5aeee736348764e7ac0cabce803`.
  Anonymous latest ZIP/feed download back identical; Ed25519, extracted
  signature, ticket and Gatekeeper pass (exit 0). Website
  `snehith01001110/theNoonLight` at `19481ea` restores public downloads,
  version and checksum; Pages run `42578437620` succeeded and live
  thenoonlight.com checked. Public Homebrew tap at `7b93087` matches the
  site's embedded cask and final ZIP. Fresh independent Codex review: no
  new blockers or majors; final public switch confirmed. Evidence beside
  the candidate: `notarize.txt`, `final-validation.json`, `appcast.log`,
  `published-release.json`, `public-download-verification.json`,
  `public-distribution-verification.json`, `site-deployment.json` and
  `publication.json`. Current model/effort unverified, explicit release
  override honored. Hands-on acceptance remains unrecorded; public
  requirements stay macOS 27. No app launched.

- **RC13 refreshed (November 8, the user's instruction):** Noon 0.2.0,
  build 3, from `05436ed`, including NT1. Signed ZIP and evidence in
  `build/RC13/` in this Noon task's workspace (`atlas/55e5f9d2-291c-4363-9d7c-eb80b96be9f3`);
  preserve that folder. Candidate/embedded checks, 12 older-runtime upgrade
  probes (including published 0.1.0 and RC12), strict signatures, ZIP
  byte/mode/link comparison, minimum OS metadata (14.0), full regression
  (4,186 s; Core 532 and Terminal 38), private Debug build, installed Codex
  0.167.0 and Claude Code 2.1.319 hook checks: all exit 0. Full regression's
  optional skips and test-code warnings remain in `verify.log`. Existing
  realistic soak reused: runtime and soak source unchanged from `560df75`,
  no failures/errors, prior load-inconclusive flag retained. No product
  code changed; prior implementation reviews stand; documentation diff
  and local links checked. Codex; exact model/effort unavailable, user's
  explicit override accepted for this refresh. Now notarized and published
  publicly (above); no app launched. Hands-on, real-provider,
  install/update and macOS 14/15 acceptance remain pending below.

- **NT1 (November 8, the user's request):** native macOS alerts for finished
  responses/processes, approval/input and provider/process errors. Silent launch
  baseline and Stop (including preparation cancellation), one alert per task,
  click to terminal; saved category/sound settings, permission/delivery feedback,
  no prompts/output in alerts. Checks in `build/Notifications/`: Core 532 tests,
  injected delivery harness, private Debug build (separate bundle identifier),
  size/colour/plural gates, project/diff checks exit 0. One fresh Codex review:
  two majors (preparation Stop alerted; runtime-only errors were silent), repaired
  and confirmed; no remaining blockers or majors. Untagged request; exact model
  and effort unavailable in session metadata. Hands-on/visual and macOS 14/15
  acceptance pending (checklist NT1 row).

- **Workspace cleanup audit (November 8):** no new defect reproduced in
  manual v2 cleanup. Confirmed removal of workspaces, ignored build output,
  Git registrations, ISO entries and eligible merged branches; history and
  outside files stay. Checks in `build/CleanupAudit/`: 38 Rust tests, 60
  cleanup integration tests, 3 temporary-folder/shared-lock tests, 17 Core
  tests, the workbench harness (unsaved-file refusal), two extra disposable
  probes (12 cleanup/delete cycles across restarts; cleanup beside another
  runtime's live agent), and a private unsigned Debug build: all exit 0.
  Existing limits below still apply: cleanup is manual, externally deleted
  folders block cleanup/erasure, and large tracked contents can exceed the
  2 GiB/30 s admission budget. Hands-on UI acceptance remains pending. No
  product code changed; audit build caches removed, logs retained. Codex,
  untagged audit; current model/effort unavailable.
- **Published:** Noon 0.2.0 (RC13, from `05436ed`, November 8), notarized,
  with the signed updater feed, Homebrew tap and public website. Previous
  public release: 0.1.0 (RC10, from `d054465`, October 29).
- **Built, superseded:** 0.1.1 (RC11, from `31f01a9`) and 0.2.0 (RC12,
  from `7e682b8`; `~/Developer/atlas-rc` still holds RC12's source).
  RC13 includes NT1 and has a passing final regression (above).
- **On `main`** (each ticket's result, checks and review are in
  HISTORY.md): the systems map (SM00–SM27, AM, MR1–MR2, MD1); the workbench
  (WB0–3, ED0–1, HL0–1, FC1); Files and the Git panel (FV1–3, GP1–5);
  cleanup (CL0–CL8, LF1–LF2); the release gaps (RG1–RG6); the performance
  pass (PF1–PF7); updates (U1); Noon's name and brand; macOS 14 or later
  (OS1, OS2); the map platform plan's Phase 0 (SF1, P0.2–P0.18), Phase 1,
  the live whole map (LM1–LM11, LMF1), Phase 5, the platform (EN1–EN3,
  FU1–FU3, P1.13f, P1.14a) and Phase 2, coordination (CO1–CO7, RB1–RB3,
  ND1, ND4); RID1; CI1; real agents and truthful presence (AG-R1–AG-R4);
  truthful under load (SK1, SK2b, TR1); the map sprint (MS0–MS11) with N2
  and N3; the map's controls, Follow and Fit (visual acceptance pending);
  N4 (the MCP trust spike); the agents' coordination sprint AC0–AC5 (Noon
  tells each agent what the others do through its hooks and answers three
  read-only tools; the card, the Coordination popover and the row show it)
  and AC6 (researched; the user accepted its conclusion: no AC7, no ND2); N6 (cal.com's TypeScript
  configurations: 17,659 → 6,204 unresolved imports, exact edges kept; the
  user accepted the result over the <6,000 target).
- **DB1 (November 6):** the runtime no longer exits with "database is
  locked" when a merge writes beside it (its transactions take the write
  lock first and wait; AC6's 1-in-31 exit). Checks in `build/DB1/`; one
  fresh Opus review, no blockers or majors.
- **AF1 (November 6):** what Noon tells agents is accurate: a shell
  command that writes a file (redirection, here-document, `tee`, `sed -i`,
  `perl -i`) is an edit for the notes; notes and `noon_file` read the
  journal's edits of the last 60 s; "no changes" says the task still runs
  and where; `told.json` merged under a lock. Checks in `build/DB1/af1-*`
  (both installed-agent checks pass); one fresh Opus review, no blockers or
  majors. Not measured: the brief without its "Ask noon_…" sentence (paid
  runs).
- **N10 (November 6):** an agent's work in another checkout of its
  repository is counted (Claude's file tools) and said on its card and row.
  Checks in `build/DB1/n10-*` (fast, test_agent_facts, test_runtime, Core
  509, Debug build); one fresh Opus review: one blocker (the app refused the
  new record kind, stopping its activity feed), repaired and confirmed.
- **N9 (November 6):** the hot files stop growing: `verify.sh fast` (and
  the hosted gate) fails when a tracked Rust or Swift file outside
  `Terminal/vendor` passes its limit, 1,000 lines or its size on
  November 6 in `scripts/file_sizes.txt` (60 files); after a split,
  `scripts/check_file_sizes.py --lower` (after a move, `--rename OLD
  NEW`), never raise. One fresh Opus review: one major (a rename blocked
  the gate), repaired and confirmed.
- **N7a (November 6):** Java on the whole map: imports, wildcard and
  same-package references as the code graph's edges (exact when one file
  declares the type), overlay edges, symbols. spring-petclinic: 41 of 50
  Java files with an edge either way (82 %; 38 making one: the rest are
  `package-info.java` and Spring components), code graph 0.5 s; mockito
  (multi-module Gradle): 953 of 1,015 (94 %), 2.3 s (`build/Density/N7/`).
  Publications change only in the 4 of 23 corpus repositories with Java
  (their source counts; `build/N7/compare.log`); oracles 28 pass. Runtime
  +555 KiB (28.7 MB). One fresh Opus review: one major (an import was
  exact while an unread JVM file could declare the same type), repaired
  (`java_unique_read_type`, likely) and confirmed; the numbers above held.
- **N7b (November 6):** Gradle and Maven modules are systems (packages
  owning their folders, references between them, test-only ones marked):
  mockito 25 modules and 27 references, nowinandroid 36 and 97 (`app`,
  `app-nia-catalog` applications), spring-petclinic one application (its
  new oracle case; 29 cases pass through N7). Publications change in the 6
  of 23 corpus repositories with Gradle or Maven files
  (`build/N7/b-compare.log`). One fresh Opus review: three majors
  (hostile manifests quadratic, references across independent builds,
  kinds from substrings) and a groupId point, repaired; its repair's
  mid-character slice, repaired; confirmed.
- **N8 (November 6):** Kotlin on the whole map, in Java's index (each
  imports the other's declarations; Kotlin's top-level functions and
  properties count): nowinandroid 298 of 310 Kotlin sources with an edge
  either way (240 making one), 1.8 s; `.gradle.kts` scripts counted as
  Kotlin but not read (`build/Density/N8/`). Publications change only in
  the 4 of 23 corpus repositories with `.kt` files (source counts;
  `build/N8/compare.log`); oracles 29 pass. Runtime +3.5 MB (32.2 MB, the
  Kotlin grammar). One fresh Opus review: a blocker (the Kotlin scanner
  looped forever on a file ending inside an annotation) and a major (a
  Kotlin function named like a package segment matched as exact),
  repaired and confirmed (9,300 fuzzed truncations, no hang).
- **N11 (November 6, the user's report from Play):** a task follows its
  agent through `/clear` and `/resume`: the hooks follow the conversation
  the task is in (a root SessionStart with source clear or resume moves
  them; nested agents stay dropped), Resume continues it (a cleared one
  once its first prompt is sent), Codex the same by thread. Checks in
  `build/N11/` (cargo, the whole runtime suite with a /clear fixture,
  Core, the installed Claude Code 2.1.319 check); one fresh Opus review:
  a major (Resume could name a conversation Claude never saved), repaired
  and confirmed. Not checked: a real interactive /clear (checklist row).
- **UI1 (November 6, the user's report):** connections never vanish while
  zooming the whole map: a bundle gives way only to the file lines drawn
  between its two frames; lines asked for every frame in view (10 pt,
  kept to 7); the caps said in the header. The render probe's new
  handover case found file lines costing up to 3.9 s a frame (dashes):
  likely lines are lighter, not dashed, cut to the view, with a length
  budget inside a frame (now 6.5–9.9 ms). Checks in `build/UI1/`; one
  fresh Opus review: a docs major, repaired and confirmed. Visual
  acceptance pending (checklist UI1 row).
- **UI2 (November 6, the user's question "what does the yellow mean?"):**
  the amber squares were files changed by archived tasks (the runtime
  reports every task's overlay; marks without an agent fell back to the
  accent). Only listed tasks mark tiles now; the tile hover says "Changed
  by Agent 2" etc.; Map coverage (ⓘ) lists what the colours mean;
  community tints avoid amber, ember and red. Checks in `build/UI2/`; one
  fresh Opus review: no blockers or majors. Visual acceptance pending.
- **UI3 (November 6):** one meaning per colour (BRAND.md's rule): amber
  waits on the user, red (`AtlasTheme.failure`) failed, list selection a
  neutral fill, aqua working and every link; agents 4 and 5 blue and
  violet (were ember and cream). `check_failure_colours.py` in the fast
  gate. One fresh Opus review: a major (failures still amber in places),
  repaired and confirmed. Visual acceptance pending.
- **UI4 and UI5 (November 6):** controls work where they are drawn
  (toolbar labels show their text; hidden × and ⓘ take no click, focus or
  VoiceOver; Escape on the map hides details that show and otherwise
  passes on, so Focus Map stays; Follow and Fit hit across their box) and
  text is right (one plural helper, no internal names, relative times
  that redraw, full-path tooltips, "Unavailable" red only once lost).
  Checks in `build/UI4/` (fast, map harness, Core 514, Debug build: exit
  0). Fresh Opus reviews: UI4 two majors (Escape left Focus Map; hidden
  controls kept focus), repaired and confirmed; UI5 no blockers or
  majors. Not done: UI5's Core test of the outside line's expiry (the
  line is in an app view) and its grep gate for unpluralised counts.
  Visual acceptance pending (checklist UI4 row).
- **UI6 (November 6):** the minimum window: a terminal under 80 columns
  says so with the way to a wider one (Focus Details); New Task scrolls
  its fields and keeps its buttons; one header for Tasks, Projects and
  Explorer, Drafts counted; a focus group's badge inside its corner; the
  map inspector's long lists show 50, then "Show all N". Splits:
  NewTaskView, CanvasInputSurface, FileInspector. Checks in `build/UI6/`
  (Debug build, fast, workbench, file cards, map harness, Terminal 38:
  exit 0). One fresh Opus review: a major (the hint missing when a task
  is shown again), repaired and confirmed. Not done: a wider details pane
  for the Terminal tab (the hint instead). Visual acceptance pending
  (checklist UI6 row).
- **UI7 (November 6):** a pan or zoom moves the canvas's own camera
  (`CanvasLiveCamera`); the store hears once, 200 ms after the move
  rests, so the window no longer re-evaluates at 60–120 Hz; the canvas's
  overlays, glowing tiles and tokens are made once per store publication
  (`CanvasMemo`). Checks in `build/UI7/` (Core 518, fast, map harness,
  Debug build: exit 0). One fresh Opus review: a major (the cache missed
  the runtime's last touches, AG-R2), repaired and confirmed. Not
  measured: the ticket's body-pass counts and 8-agent pan (they need the
  running app); not done: trails on one TimelineView, the tile hover's
  single hit test. Hands-on pending (checklist UI7 row).
- **UI8 (November 6):** a glide frame draws no text (back at rest); a
  project off screen draws nothing; marks only on the rows in view; a
  title clips only when it overflows (the per-title clip was most of a
  frame: 21.3 → 9.8 ms at 100,000 files, 12 pt); the hit test reads a
  grid of route segments (Core test: equal to measuring every route,
  under 1 ms on 500 nodes and 1,000 edges). The render probe now draws
  titles: every case under 8 ms but 100,000 files at 12 pt with lines,
  9.8 ms (9.7 before). Checks in `build/UI8/` (Core, fast, map harness,
  Debug build: exit 0). One fresh Opus review: no blockers or majors.
  Hands-on pending (checklist UI8 row).
- **UI9 (November 6):** a project's agent overlay keeps each path's
  node across rebuilds and is cleared only for the project that changed;
  a token keeps its identity when another project's block moves (its card
  stays open, its trail stays); a busy token's glow is a ring, not a
  blurred shadow. Checks in `build/UI9/` (Core with a kept-homes test,
  fast, map harness, Debug build: exit 0). One fresh Opus review: no
  blockers or majors (one minor fixed: a copy of the homes per rebuild).
  Not done: the overlay off the main actor, one shared pulse; not
  measured: 20 agents' rebuild time and idle CPU (the running app).
  Hands-on pending (checklist UI9 row).
- **UI10 (November 6):** a failed read of the file lines in view is
  retried with the files' backoff while the whole map shows, and the
  header says "File connections unavailable, retrying"; lines answering
  an older request are dimmed; the whole map's reads have a lane (16)
  and a third slot of their own beside the Changes polls. Checks in
  `build/UI10/` (fast, Debug build, Core, map, inspection coordinator with
  the runtime, graph shell, file viewer: exit 0). One fresh Opus review: a
  major (map reads took the coordinator's headroom), repaired and
  confirmed. Not done: Changes polls of off-screen tasks backing off,
  freeing collapsed projects' whole-map state, decoding replies
  concurrently; not measured: the 20-session bar. Hands-on pending
  (checklist UI10 row).
- **UI11a (November 6, the user's request):** room between the systems:
  gaps scale with the whole map (about 4 px between frames and 6 between
  groups at fit; +15 % area at 40 groups, +40 % at 300, over the ticket's
  ~25 %) and connected groups are placed together in two dimensions
  (15–19 % less weighted distance). Checks in `build/UI11/` (Core with
  WholeSceneSpacingTests, fast, map harness, probe, Debug build: exit 0).
  One fresh Opus review: no blockers or majors (three minors fixed).
  Hands-on pending (checklist UI11a row).
- **UI11b (November 6, the user's request):** the whole map's bundles
  are routed between the frames (a grid A*, heaviest first, sharing
  channels; off the main actor once per layout): on 100 bundles of 40–300
  groups, length over other frames to under 0.05 %, crossings 77–85 %
  fewer, none unrouted; the probe's fit frame 3–4 ms. Checks in
  `build/UI11b/` (Core, fast, map harness, probe, Debug build: exit 0).
  One fresh Opus review: no blockers or majors. Hands-on pending
  (checklist UI11b row).
- **UI11c (November 6):** zoomed in, a file line between two frames
  follows its bundle's route. Checks in `build/UI11c/` (Debug build,
  fast, map harness, probe: exit 0). One fresh Opus review: no blockers
  or majors. Hands-on pending (checklist UI11b row).
- **FB1 (November 6, follow-ups while the user was away):** review
  leftovers from UI3–UI11: the task row's dot, the Attention label's
  width, View → Map Coverage, "Show all" across republishes, and a fast
  gate (`check_plurals.py`) that found and fixed counts reading "1 files",
  "1 connections", "1 items". Checks in `build/FB1/`; one fresh Opus
  review: three majors, repaired and confirmed. Hands-on pending
  (checklist FB1 row).
- **FB2 (November 6):** an edge summary that relays out the map routes
  after the new layout, not before; a map-slot read leaves its project's
  turn in the shared slots; old file lines dim after a failed read for new
  frames. Checks in `build/FB2/`; one fresh Opus review: no blockers or
  majors.
- **FB3 (November 6–7):** the realistic soak, run twice on a quiet Mac,
  failed both times on one `session.changes`: Git hashing a file an agent
  was writing ("short read while indexing … cannot hash"). The read now
  goes again once after 150 ms on Git's own failure, and an empty Git
  diagnostic says its exit status. Checks in `build/FB3/`: unit tests,
  fast, the 55 runtime suites, and the soak on the fix: no failures, no
  errors (a task's change on the map p95 4.64 s, runtime 24.3 MiB, indexer
  100 MiB, no restarts; marked load-inconclusive, started right after the
  runtime suites). One fresh Opus review: no blockers or majors.
- **The gates on `main`:** `verify.sh full` passed on frozen RC13 source
  `05436ed` (November 8, exit 0; evidence above). Both installed-provider
  hook checks also pass against the extracted candidate runtime on Claude
  Code 2.1.319 and Codex 0.167.0. **The realistic soak (the release
  gate) passed on a quiet Mac on `560df75`** (November 7,
  `build/Soak/n1-realistic-main/`: no failures or errors, a task's change
  on the map p95 4.60 s, runtime 24.6 MiB, indexer 99.7 MiB, no restarts;
  "load inconclusive" only because the soak's own start passes the 18
  cores, as every run does), after FB3 fixed the race its first two quiet
  runs found (`build/Soak/n1-realistic-quiet*/`).
- **CI:** the hosted fast gate runs on pull requests and by hand only (the
  user's decision); GitHub refuses hosted runs until billing is fixed
  (Waiting on the user). The local gate runs before every merge.
- **Pushed as we go** (AGENTS.md): `origin/main` equals `main`.

## Next

Opus 5.5 at high effort executes and reviews everything here (the user's
standing override, November 6). Each item goes as AGENTS.md says: in a
Noon task, the task's own workspace (outside Noon, a worktree from
`main`), checks, one fresh Opus review (`Agent` with `model: opus`),
merge, push, Play.

**Release 0.2.0: published and externally verified.** The user's November 8
refresh, release, public distribution and both model overrides are fulfilled.
Source `05436ed` matches product code. In this Noon task's
`build/RC13/final/`: notarized `Noon.zip`, signed `appcast.xml`, final
`release-notes.md` and `SHA256.txt`. The earlier signed candidate remains
preserved in `build/RC13/`; its checksum differs because the final ZIP
includes Apple's ticket. Passing regression and publication checks are in
State. No release work remains. Hands-on findings become bounded fixes;
acceptance below remains the user's and is not inferred from publication.
Existing polish decisions remain the user's:

1. **The SSH hosts sprint** ([SSH_SPRINT.md](SSH_SPRINT.md), its Status
   first; **[Opus 5.5 or Fable 5.1, high+]**, covered by the standing
   override). **On the Mac first:** bring branch
   `claude/amazing-maxwell-1flcw4` into a Noon task's workspace, run
   `verify.sh fast`, `runtime` and `app` and a private Debug build (the new
   "Build Noon's host runtimes" phase: with zig and cargo-zigbuild
   installed it builds both host runtimes; without them it warns), then
   fast-forward `main`, push, Play. Then SH3 (the host connection in
   Core) → SH4 (one connection per host; the terminal's `wait_ms`) → SH5
   (Add Project over SSH) → SH6 → the rest of SH7 → SH8. Each ticket names
   its result, steps, checks, docs and reviewer probes. Seven product
   decisions taken for the user are under Waiting on the user.
2. **The map's polish sprint** ([TICKETS.md](TICKETS.md), written
   November 6 from the user's first hands-on in Play and a code review),
   in this order (N11, UI1–UI10 and UI11a–c landed; Opus 5.5 at medium
   effort, the user's override for this sprint, recorded in each commit):
   - The sprint's tickets are done. Left of UI11, waiting on the user:
     whether lines inside one frame show only on hover or selection
     (TICKETS.md UI11 item 4; a visible change).
   - Follow-ups left as trade-offs for the user (FOLLOW_UPS, UI10): free
     collapsed projects' whole-map state (memory against a re-read of up
     to 100,000 files on expanding), back off Changes polls of tasks off
     screen (CPU against fresher row counts), decode runtime replies
     concurrently (typing lag under many sessions; the runtime client's
     core path). Each needs the running app to measure.
   Each: its checks, one fresh Opus review, merge, push, Play, and its
   checklist rows; visual acceptance stays the user's. App files sit at
   their size limits (N9): split before adding (new Swift files need
   entries in `atlas.xcodeproj/project.pbxproj`; the last ids used are
   `…063`), and stage `scripts/file_sizes.txt` lowerings only for the
   files being committed.

Review minors go to [FOLLOW_UPS.md](FOLLOW_UPS.md) or Known limits the same
day.

**Decisions that hold:**
- **How Noon declares its MCP server (N4):** read-only, its tools
  pre-approved in the runtime's own options (Claude Code `--mcp-config`
  and `--allowedTools`; Codex `-c mcp_servers.noon.*` and
  `default_tools_approval_mode="approve"`); no tool that writes.
- **The roadmap** (approved November 5,
  `~/.claude/plans/abstract-sleeping-dragonfly.md`): real agents and
  truthful presence (landed; AG1–AG5 are the coordination sprint), one code
  engine for every language (the map sprint and N6 landed; N7–N8 follow), truthful
  under load (landed). CG5 stays out.
- **How agents learn about each other** (AC_SPRINT.md): agents never
  message each other; Noon tells each agent what the others do, from
  observed facts, through the hooks it already has (a brief at session
  start, a delta at each prompt, a one-line note when it touches a
  contested file), and answers three read-only MCP tools on demand. Facts
  first and only: the user accepted AC6's conclusion (November 6,
  `build/Agents/ac6-research/CONCLUSION.md`): no intents or claims (AC7), no
  holding or denying edits (ND2); the facts stay information, made
  accurate (Next).
- **The release gate is the realistic soak** (`verify.sh soak`). The stress
  profile (`--profile stress`: 100,000 files × 8 agents × 30 minutes) is
  reported, never required for v1.
- **Hosts over SSH** (SSH_SPRINT.md, November 9): the runtime runs on the
  host unchanged (static musl builds in the bundle, uploaded over the
  user's own `ssh`, in `~/.noon`); one `ControlMaster` per host, prompts
  shown as ssh prints them, no agent forwarding, no stored secrets; the
  helper serves a Unix socket and outlives the connection; the app holds
  one connection per host; no bundled SSH library, no TCP port, no mounts.
- **Model tags** (AGENTS.md's model check): tickets marked **[Opus 5.5 or
  Fable 5.1, high+]** need that model, reviewed by an opus-or-stronger
  subagent; the standing override above covers TICKETS.md, AC_SPRINT.md
  and SSH_SPRINT.md.

**Future releases** still need explicit instruction. RC13 is the published
0.2.0, build 3; raise the build for the next candidate (Sparkle compares it).
Use `scripts/release/` and `docs/RELEASE_PACKAGING.md`, preserve the old
runtime upgrade probes, freeze/check/notarize, publish ZIP and signed feed
as the latest release, then update the website and matching tap checksum.
Site is `snehith01001110/theNoonLight`, tap is
`snehith01001110/homebrew-noon`. Verify anonymous download/signature and
Pages/live content. Pending manual acceptance stays recorded, never assumed
passed. Do not expand macOS claims to 14/15 before second-Mac acceptance.

## Waiting on the user

In the order that unblocks the most:

- **The SSH sprint's decisions** (SSH_SPRINT.md, "Decisions taken for the
  user"): they stand unless you object before SH3 starts. Tasks on a host
  keep running when Noon quits, the Mac sleeps or the network drops; hosts
  are Linux x86_64 and aarch64 only (no macOS or Windows hosts yet);
  Noon's files on a host live in `~/.noon`; the app grows by about 20 MB
  (two gzipped Linux runtimes, so hosts need no internet); Noon never
  forwards your SSH agent and never stores a password or passphrase; one
  Noon per host at a time (the newest wins); the helper exits after 15
  idle minutes. Also yours: a container runtime on this Mac (Docker
  Desktop, OrbStack or Apple's `container`) so the Linux and `sshd`
  fixture tiers can run here (otherwise SH0's and SH2's tiers are recorded
  as not run), and, when SH2 lands, one notarization dry run of a build
  holding the Linux binaries as resources (an upload: your instruction).
- **Notifications (NT1):** in the latest Play build, allow notifications in
  Noon → Settings… (or on its first new event), then check completion, approval,
  input, errors, click-to-terminal and the category/sound controls. Automated
  delivery used a fake notification center; real banners/clicks and older macOS
  remain the user's acceptance (checklist NT1 row).
- **The hands-on.** Complete checklist acceptance remains unrecorded.
  Automated provider evidence here uses fixtures and a local stand-in model;
  real interactive acceptance remains the user's. In order of value; each
  finding becomes a ticket:
  1. **The map (ready now):** press Play, open this repository and
     `build/SM17/repos/excalidraw`, and go through the checklist's
     whole-map rows (UI_ACCEPTANCE_CHECKLIST.md, "the whole map" through
     MS10): the whole map at fit with bundles between the systems (the
     lighter ones likely), zoom to the files and their names, the grid
     button's Structure lens and back, the palette button's communities, a
     selected system's and file's "Connections" and the project's "Most
     imported files", and a running task's token on the tile it last
     touched. Known before you look: the first launch of this build
     rebuilds every project's code graph (the header says so), and Go's
     connections are all likely.
  2. **The agents in Play** (AC2–AC5): two tasks on one file: the brief
     and notes in the agents' terminals, "Recently, Noon and the agent" on
     the card and popover, "Noon told it N× recently" on the row, an agent
     calling `noon_status` with no dialog, and the Settings switch
     (UI_ACCEPTANCE_CHECKLIST.md, "What agents are told and can ask").
  3. **One real Claude Code task and one real Codex task** in a disposable
     repository, editing the same file at once: whether Claude Code asks
     "Do you trust the files in this folder?" in the new workspace and what
     Noon shows meanwhile, Codex's "Hooks need review", approvals, Stop,
     Resume, Changes, Merge, the amber link and the forecast. Also yours:
     whether Noon records Claude's folder trust for its own task workspaces
     (AG-R4b says what to press).
  4. **The rest of the [checklist](UI_ACCEPTANCE_CHECKLIST.md)**, including
     several agents typing at once, Resume, Workspace Cleanup, Noon's look,
     and the rows not yet seen: map progress and Cancel (P0.8), Save
     Diagnostics (P0.9), the map's status lines (P0.4, SF1, P0.12), each
     task's changed files lit and agents' tokens on tiles (LM9a, LM9b), the
     coordination line and the hover card's warnings (CO4a), the amber
     links, rings and frames (CO4b), and the forecasts and the Coordination
     popover (CO5).
  5. **Install:** the notarized ZIP on a clean Mac (Gatekeeper, no Command
     Line Tools: Install Command Line Tools and Rescan; no agents
     installed), then add a project and run a task; install and upgrade
     keeping project and task history; the first real Sparkle update from
     0.1.0 to the now-published 0.2.0. Remove an old Atlas.app first (one bundle id).
  6. **macOS 14 and 15 (OS1):** a Developer ID Release build on the second
     Mac (the latest 14.x or 15.x), the checklist's "Older macOS (14 and
     15)" with its `git --version`, and the Git row's LFS and sparse cases
     (OS2). Until it passes, the docs say tested on 27.0.1 only.
- **The Sparkle update key:** move `noon-sparkle-key.txt` out of the
  repository root to offline storage, and back up the key (created October
  28) with `generate_keys --account dev.thenoonlight.atlas -x <file>`;
  losing it means installed copies can't be updated. The file is excluded
  only by `.git/info/exclude`, which a fresh clone doesn't have, while
  `main` is pushed after every merge. Then `.gitignore` patterns and a
  secrets check follow (P0.1).
- **GitHub Actions billing:** since November 5 every hosted run is refused
  before starting ("recent account payments have failed or your spending
  limit needs to be increased"). Fix the payment or raise the limit in
  GitHub's Billing settings. The same gate passes locally.
- **P1.14b–c, removing the legacy graph:** still a decision. It removes the
  new-task sheet's area picker (used while a project has no map yet) and the
  legacy area inspector; the legacy graph's types are shared with the
  canvas's connection filter.
- **Rust pinning (P0.10):** whether to pin Rust locally with
  `rust-toolchain.toml` (rustup would download 1.94.1 beside `stable`
  before the next build, Play's included).
- **Noon's own task workspaces in this repository** (28 GB in the real
  data folder; agents never touch it): most task branches are merged into
  `main`; free them with Workspace Cleanup in Noon. Kept until you decide:
  `7135591b` (an unmerged commit, `003ac30`, named capsules), `8a4aefe2`
  (63 uncommitted files) and `ce8dcbb0` (RG5's uncommitted start; RG5
  landed from a copy, so it can go). In tigermonkey, two workspaces hold
  real work (`2d8221f5`: an unmerged commit; `2ea34982`: uncommitted
  edits).

## Known limits

The October 18 hang watcher expired (October 21) without a capture; the
app's own freeze detector (PF2) replaces it: a long stall leaves a line in
`Logs/runtime.log` and, from Play, a sample. Don't call the hang fixed
without that evidence.

**The November 8 hang (Play, the user's report):** Noon froze for good at
21:23:51 right after a click; its main thread waited forever inside
CoreAnimation, freeing a layer's accelerated drawing buffer
(`CABackingStoreDeleteBuffer` → `CA::CG::AccelDrawable::detach` →
`dispatch_sync`), with no other thread busy, and Xcode's GPU frame-capture
library (`GPUToolsCapture`) injected, hooking Metal and even `read`. No
Noon frame was on the blocked stack; earlier stall samples didn't show
it. Evidence in `build/Hang-20261108/` (the sample and the system log).
The shared scheme now turns GPU frame capture and Metal API validation off
(`enableGPUFrameCaptureMode="3"`, `enableGPUValidationMode="1"`); a
Release build never had them. If it freezes again under Play, the
detector's line won't come (it writes when the main thread returns):
sample the process (`sample <pid> 2`) before quitting it.

- **Connections on the map (measured November 6, after the map sprint):**
  most connections outside TypeScript are likely, not proved: here 114 of
  1,912 are exact (Rust `mod` declarations and unique Swift type names);
  Go's are all likely (the strict rules prove nothing on real modules);
  cal.com's exact edges are 469 of 6,789. Likely connections are drawn
  lighter and counted apart, never passed off as exact; an ambiguous name
  is counted, not guessed. Python's imports of third-party and standard
  modules stay unresolved by design. The whole map draws connections among
  frames in view at 10 pt or more, and bundles between frames at fit (the
  100 heaviest). Java connects on the whole map (N7a) and its Gradle and
  Maven modules are systems (N7b); a type Java's own package
  shadows reads as a same-package edge (likely); Kotlin (N8) shares Java's
  index and rules, so a Kotlin extension or member call by a bare name
  isn't a name, and Gradle's `.kts` scripts aren't read; every Flutter sample's
  Android shell is a Gradle `app` system (flutter-samples has 23); an import is still exact
  when another module's copy of its type sits in a file not named after it
  (a non-public type, a multi-class Kotlin file), and types generated at
  build time (annotation processors, protobuf) aren't seen at all. C#, C++, Ruby, PHP and
  Dart get folders and a name only.
- **Swift's likely references (MS1):** a single file past 50,000 records or
  200,000 syntax nodes in the code graph's permissive mode (but not in the
  strict one: generated sources) has its declarations dropped and its module
  treated as incomplete, so that module's exact edges become likely or go.
  No false exact edge appears.
- **Repositories with a Git filter (Git LFS):** files are read with filters
  off. Changes checks Git LFS files against their pointers (LF1); files under
  other filters, and LFS files it hasn't checked yet (over 2,048 per
  refresh, or a large file whose hash, 2 s per refresh, is still
  continuing), can show as changed. Uncommitted files can't be counted; a merge
  whose changed files use a filter can't be checked or made (follow-up LF3).
  Cleanup frees a workspace whose filtered files are all Git LFS files
  holding their pointer or exactly its content stored in the repository's
  own `lfs/objects` (LF2); relocated storage (`lfs.storage`) keeps it.
  Workspace creation runs no repository hook (release review), so Git
  LFS's `post-checkout` doesn't make `lockable` files read-only in a task's
  workspace. A
  workspace whose content (LFS included) exceeds the confirmed cleanup's
  2 GiB/30 s hashing budget can show ready and then be kept at confirm, as
  before for large files. LF1 and LF2 share one 4,096-entry digest cache,
  so heavy Changes refreshes can evict a cleanup's partial progress. LF1 edge cases:
  an LFS file staged by real Git LFS between a review's listings can be
  missing for one refresh; a committed change whose revert is staged keeps
  its earlier status and shows an empty patch.
- **Long instructions (RG2):** a launch that fails for good keeps its
  draft, which the snapshot sends whole every second; one whose
  `session.start` alone overflows the 64 KiB frame leaves its saved draft.
- **Agent environment (RG1):** read once per runtime start, so a profile
  change needs Atlas reopened; a task started while a slow profile is still
  loading (up to 5 s after Atlas starts) pauses the task service until it
  finishes; csh/tcsh and non-UTF-8 variables keep the basic environment;
  a profile that starts daemons (ssh-agent) starts them once per Atlas
  launch. Workspace creation still uses the `git` on Atlas's own PATH (the
  app adds Homebrew's, `/usr/local` and MacPorts' folders, so `git-lfs`
  from those is found), and the supervisor's Claude batch-hook probe runs
  without the login environment (a `claude` needing the profile's `node`
  fails it, as before).
- **Appearance:** dark only (`AtlasApp.swift`, `preferredColorScheme`), and
  the window needs 1120 × 720 pt, more than a display set to "Larger
  Text" offers.
- **What agents are told (AC2–AC5; measured by AC6's research, November
  6, `build/Agents/ac6-research/`):** a note on an edit reaches the model
  with the tool's result, after the edit; since AF1 a shell edit (`sed -i`,
  a redirect, a here-document) gets its note too, but only in plain literal
  forms (a variable or glob target, a script, `cp`/`mv` don't); notes and
  `noon_file` also read the activity journal's edits of the last 60 s, so
  they no longer trail an edit by the change list's 2–6 s, and a task with
  no listed changes is said to be still working and where (two tasks
  started together still both decide before either has changed
  anything); Codex never relays Noon's facts to the user,
  Claude always does and over-warns; the tools cost one or two extra model
  requests a task (about +30 % input tokens on one-line tasks, nearly all
  cached). In 17 runs with the channel on, conflicting merges were no rarer
  than in 7 silent runs.
- **Running in background:** a command holds only the reply that left it
  running (a dev server holds no later reply). Claude sends counts, so a
  command from a held reply that ends during the user's next turn makes
  that turn read as Claude's wake, so its reply stays held by the rest (a
  dev server) until the next prompt; a new command started in a turn that
  ended another isn't held. Codex: an interrupted turn doesn't settle the
  commands it started, so the next reply is held once by a dev server. A
  runtime from before AC2 (0.1.0, RC11, an older Play build) can't read the
  activity journal while it holds `advice`, `asked` or (N11) `conversation`
  records (the agents' notes and questions, a `/clear`). An older runtime
  (RC2) stops reading the activity feed on this build's `background`
  records, so run older candidates on their own data folder. Codex: a command
  that detached from the agent's tree (a daemon, `nohup … &` from a finished
  shell) isn't seen, nor one started under a second before the turn ended;
  the rule rests on Codex 0.162.1's process layout, rechecked by
  `check_codex_hooks_installed.py`. Claude relies on Claude waking its agent
  when the commands end.
- **Stop and background commands (to check):** stopping a task signals the
  agent's process group and the terminal's foreground group
  (`signal_unreaped` in `supervisor.rs`), not commands in sessions of their
  own (Claude's background shells, Codex's commands, Codex's MCP servers in
  their own groups). They end only if the agent ends them within the 750 ms
  before SIGKILL (not yet checked with either real agent). Process
  ownership: check real Claude Code and Codex, then decide whether Stop
  should end the agent's whole tree (`background.rs` finds it).
- **Codex background subagents** don't keep a task Working: its Stop event
  lists no background work. Using SubagentStart/SubagentStop changes Atlas's
  hook definitions (one more trust prompt) and needs checks of real payloads.
- **Runtime input closing:** requests still queued when the runtime's input
  closes are dropped unanswered, including a `shutdown` sent just before
  (the control loop checks the closed flag before each message). The app
  always waits for its shutdown reply, so only scripts that close input early
  see it (`422eb8b` fixed the one test that did).
- **Forecasts at scale (SK1):** 190 live pairs at 0.5 s each pass the
  forecaster's 60 s deadline, so late pairs read `merge_failed` until a
  later round.
- **Output batching:** a runtime killed outright can lose up to 40 ms of a
  task's output.
- **Resume:** a supervisor that fails after starting marks the task `failed`,
  which can't be resumed. Codex resumes the newest Codex conversation in that
  workspace. An ended task's old output reflows at a new width; only a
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
- **Tasks started together (SK2b):** a task waiting its turn for the
  project's lock says so where its terminal will be ("another workspace, a
  merge or a cleanup is using the repository"), but its row still reads
  "Preparing workspace", and a launch waiting after its checkout reads as
  starting. A merge or cleanup, whose own lock waits are seconds, can be
  refused while a burst of starts polls for the lock.
- **Workspace Cleanup:** an always-visible "N GB can be freed" notice needs
  background previews. A workspace folder deleted outside Atlas can't be
  cleaned and blocks Remove All Atlas Data. Since RG6 a Time Machine restore
  brings back the database without its workspaces, which then hit the same
  limit (restores already failed the workspaces' inode ownership checks).
  A cleanup interrupted during deletion stays needs-attention until the user
  chooses Finish Interrupted Cleanup (CL8); deleted ignored files don't come
  back when its workspace is put back, and a folder whose `.git` link was
  removed but that holds other files (named in the refusal) must be emptied
  by hand first; Finder's `.DS_Store` is removed with the folder.
- **Repository-configured commands after Stop (narrow):** Atlas's reads
  disable the parent repository's filters, hooks and fsmonitor, but
  `status --ignore-submodules=none` runs Git in each initialized
  submodule, whose own config isn't enumerated: a filter an agent set
  inside a submodule it initialized runs during Changes refreshes after
  the agent stopped (same account, no new privilege). Options: enumerate
  submodule configs, or ignore submodule content in status.
- **Programs named by the repository's own Git settings (F2, accepted by
  the user October 27):** workspace creation turns off hooks and
  fsmonitor but runs filters, so a filter (or Git LFS transfer agent,
  credential helper, `includeIf` file, promisor-remote fetch command) an
  agent writes into the shared `.git/config` runs at a later task start.
  The user's own `git` in that checkout would run the same settings. A
  partial fix was reviewed and found incomplete (conditional includes,
  lazy fetches) and it broke git-crypt, so the user chose to document it
  (Help, "Agents share your repository's Git settings"). The attempt is
  tag `archive/f2-creation-programs`.
- **A map past its deadline publishes nothing:** a run that can't finish
  in 120 s shows `timeout` and no map; reruns back off (release review).
  Since MD1 the 250,000-file limit takes about 14 s on this Mac (was 53 s),
  so it needs a much slower disk or a repository heavy in sub-16 MiB
  binaries (all hashed; not measured). Promoting the structure tier at the
  deadline would rarely help: it finishes at 64–98 % of a run's time (SM27,
  MD1), the most on the largest repositories.
- **Past the file limit (P0.12):** every run and every page of a card's
  file list lists the whole repository: at the 1,000,000-file ceiling about
  5.5 s a listing on this Mac with a warm cache (a run 19 s, 25 s when the
  runtime starts it), so a card's list (10 s per page) can time out on a
  slow or cold disk (not measured). Files left off the map aren't in any
  card's list. Folder discovery is budgeted, but ownership still walks each
  file's folders: 250,000 files with paths near macOS's 1,024-byte limit
  take up to about 18 s in the structure tier (1.7 × `main`, the review's
  measurement).
- **Agent capsules:** names truncate between about 56 and 85 pt; the approval
  and error glyphs hide below 56 pt (the Tasks list still shows attention).
- **Starting notice:** a slow runtime can briefly show "Starting…" over an
  already-running task whose first output page hasn't arrived.
- **Test leftovers:** a test that blocks Git's config read on purpose
  (`atlas-g07-real` fixtures) can leave that Git process running after it
  kills its runtime; one was found and ended on October 16.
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
  aren't its direct children don't get the boundary preview rank; when no
  repository card is drawn (every root file is some package's), opening the
  repository (from Find) shows everything it holds (MR1).
- **Folder groups under a classic Xcode app folder (AM3):** `Atlas/` gets no
  nested folder groups (`Views` 11 files, `Models` 7), so the `atlas` app
  card's inside is one `Atlas` folder card with no file count plus its two
  build steps; an agent editing `Atlas/Views/*.swift` stands on that folder
  card. Found while reviewing the map (October 19); the grouping rule
  (`graph_config::discover`) wasn't investigated.
- **Xcode folder claims (AM3):** the ambiguity rule is per project (two
  projects compiling one folder each claim it; the owner rule picks the
  smallest ID); a file reference the group walk can't resolve is skipped;
  Resources phases don't count.
- **Workspace writes (AM4/AM5):**
  - the 4,096-record activity journal fills sooner (one flooding task turns
    it over in about 4 minutes, three in about 80 s), so a quiet task's
    activity history goes sooner; its place on the map stays, from the
    runtime's last touch (AG-R2);
  - FSEvents keeps a file's created/modified flags for a few seconds, so a
    `chmod`, `touch` or xattr change on a file written moments before counts
    as an edit (also in a session's first seconds, after checkout);
  - when one path makes Git refuse a batch (inside a submodule folder that
    isn't checked out, or beyond a symlink), the batch is asked again path by
    path only up to 16 paths (folders count); a bigger one is still dropped
    with one `queue_pressure` gap, and the folder isn't learned, so each new
    path under it repeats the retry;
  - the first big burst into an ignored folder not yet learned (`npm
    install`) overflows the pending paths: one spurious `tracking_limit` gap;
  - ignore answers go stale on `info/exclude`, index (`git add -f`), a
    deleted `.gitignore` (a removal reaches only the code graph's deltas,
    SK2c, not the ignore rules) or a
    removed nested `.git` until the next `.gitignore` write; paths over the
    query budget or starting with `:` are dropped without a gap;
  - a Claude Write is both a hook edit and a workspace edit in the journal
    (the map skips the watcher's copy within 2 s); reads and writes outside
    the workspace never light the map, and since N10 an agent's work in
    another checkout of the repository is said on its card and row
    ("Working outside its workspace"), but only from Claude Code's file
    tools: Claude's shell commands there and all of Codex's work there stay
    unseen, and the token itself shows nothing (the ticket's hollow ring
    wasn't drawn);
  - a terminal task (or a Codex task still "connecting") looks busy from the
    runtime (AG-R3): a write in its workspace while its terminal printed,
    both within 5 s. So an agent that writes without printing doesn't look
    busy, and the user's save counts if it comes while the agent prints (a
    spinner, a redraw on focus);
  - files in subfolders a synchronized Xcode test target owns (wikipedia-ios
    `WikipediaUITests/Config`) go to the repository card, though the
    parent folder's card is drawn (ownership ranks predate the sprint).

## Deferred until after release

- Intel, macOS 13 and older, the Mac App Store.
- Python HTTP-client calls (`requests`, `httpx`) on the map.
- Official Gemini CLI/OpenCode support, more adapters, provider conversation
  titles.
- A unified provider picker, a first-run checklist.
- Automatic or background cleanup, recovery copies, deleting unmerged work.
- Running local agents after Atlas fully quits (tasks on an SSH host keep
  running: SSH_SPRINT.md), macOS and Windows hosts, automatic task
  decomposition, test-result ingestion.
- Accounts, billing.
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md. Check the branch and `git status`; preserve
   edits you didn't make.
2. Take the first open item in **Next** (or the user's newer request).
   Define the result and its checks, implement on a task branch, run the
   affected checks and a Debug build, get one fresh review, and fast-forward
   and push `main`.
3. Update the Xcode Play folder (CLAUDE.md), then update **State**, **Next**,
   **Waiting on the user** and **Known limits** here. Remove what is done;
   don't append history.
