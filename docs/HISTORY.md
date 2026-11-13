# Atlas history

What the worktable held before it was trimmed on November 4, 2026 (P0.18),
on November 6 and on November 9, word for word: finished tickets with their checks, reviews and commits.
[The worktable](WORKTABLE.md) is the resume point; `git log` has every
commit. Older handoffs, reviews and logs were removed on October 16, 2026
(`fe706e8`); read them with `git show fe706e8^:docs/<file>`.

## Noon 0.4.0 / RC15 published, November 13, 2026

At the user's explicit release instruction, frozen product `732fc75c33795e208c7eed5a1375d0ed5b2be4e2`
ships SH3–SH8 SSH projects. Release/private Debug, exact source/resource/ELF inventory,
strict signatures/minimum OS, 14 old-runtime upgrades, seven embedded stages including
actual packaged OpenSSH/Linux, official Codex 0.169.0 and Claude Code 2.1.323 probes
pass. Fresh metadata/provider/artifact/fixture/Linux/final-publish reviews find no
unaccepted blockers/majors. Evidence is retained under `build/RC15/`.

Regression is a qualified aggregate, not a claimed single clean `verify.sh` run:
the initial run exits 1 after 2,158 s because a pre-SM12 snapshot lacks SH4's computed
`folder_present`. Reviewed Python-only repair `628d1569` checks that value is true
and preserves all prior project/draft/session/baseline/workspace/database assertions;
all five determinism cases pass. Production source is unchanged. The passing prefix
is reused and the byte-identical remaining verifier tail exits 0 after 2,408 s,
including 18 layout, 596 Core and 56 Terminal cases. Original failure, exact tail
hashes and review are retained. Linux 44-suite aggregate has 42 main passes plus two
full lifecycle reruns passing with a reaping init (same binary/Git); the original
sleep-as-PID1 failures remain recorded. Optimized Debug opt-level 1 preserves debug
assertions/test hooks, and an empty /Applications supplies a Mac-path test precondition.
The pre-SM12 migration case explicitly skips on Linux because its archive predates
Linux support; actual Mac migration passes. Native container static rebuild is
unperformed without cargo-zigbuild; both signed static payloads are cross-built,
checked and the actual packaged aarch64 helper runs over SSH. Git 2.39 cleanup safely
refuses all workspaces: the user explicitly accepted deferring that finding, tracked
in WORKTABLE.md and disclosed in public notes, without silently raising requirements.

The realistic signed-package soak passes (20,000 files, three agents, 15 minutes):
worst-task overlay p95 4.2568 s, no errors/timeouts/indexer restarts; convergence 0.3 s.
Apple initially rejected agreement state; after the user resolved it, notarization
`c95c4c51-01e0-4f37-a325-e2fb95f1413a` is Accepted. Stapling, Gatekeeper, final fresh
extraction/inventory and Ed25519 feed verification pass independent final review.
Final Noon.zip is 38,231,841 bytes, SHA-256
`a3034f04914216e17929fb89f2fb0ba79034ef4b53efc681aef1946b9cdf1d8f`.
GitHub v0.4.0 is latest; anonymous ZIP/feed exactly match final bytes and the
downloaded app passes strict signature/stapler/Gatekeeper. Website `7550e66` and
independent tap `2ae1c0e` preserve history; Pages and exact live homepage/cask bytes
are verified. Manual UI/real-agent SSH/install/update/performance and macOS14/15
acceptance remain pending, never counted as passed. Public Mac requirements stay
Apple silicon/macOS27 tested27.0.1. No production app/user session was launched or
interrupted; owned test containers/services stopped. Existing Codex-session override
honored, exact model/effort unverified.

## SH3: the SSH host connection, November 11, 2026

At the user's instruction to complete SSH, `c4ee91b` added validated host/config
persistence, quoted OpenSSH arguments, a dedicated authentication PTY, bundled
helper validation/install, relay transport and serialized reconnect/stop/sleep
lifecycle. Private isolated tests only; app UI wiring remains SH4–SH5.

Fresh review found three majors: wake could take over after replacement,
refusal/DNS was incorrectly permanent and connection history was reset on
wake. `a22e62d` repairs all three with distinct regressions; review confirms.
`b711f26` records the reviewed PTY policy in the vendor patch (all 85 pinned
upstream hashes still reverse-verify), and `4d36c36` labels existing terminal
harness timeouts without changing bounds or performance bars. Both follow-ups
are confirmed by the same independent reviewer. Codex's explicit session/model
review override is honored; exact model/effort unverified.

Eleven Core SSH tests, three real-PTY tests, private Debug and fast pass (exit0).
The native Mac OpenSSH/Linux-container harness passes host-key confirmation,
install/hello, 1.62 s master-loss recovery with task baseline/workspace/input
retained, disconnect survival, helper death and changed-key refusal. The app
gate passes using the quiet rerun's layout and 580 Core tests, its unchanged
passing stages before terminal-path, the isolated enforced terminal-path pass,
and the remaining app checks (55 Terminal tests at the end). The initial
fixed-delay fixture race was repaired with observable readiness; unrelated
layout deadlines under parallel compilation and a terminal-path timeout were
investigated without relaxing a bar. Logs and confirmed reviews: `build/SH3/`.
The native fixture uses Apple container 1.7.1 installed for this work; no real
user key, host, repository, production app or session was used or interrupted.

## RC14 / Noon 0.3.0 build 4, November 10, 2026

The user requested a new release. Frozen source is
`4bc1f6f3851feb10bbc1b0c908b02b75917798d9`; candidate evidence is in
`build/RC14/`. Scope: FD1–FD3 and SP0–SP7; SSH remains runtime groundwork,
without remote-project UI. Public requirements remain Apple silicon and
macOS 27 (tested 27.0.1); the engineering deployment minimum is 14.0 and
14/15 manual acceptance remains pending. Existing Codex-session model
and review override honored; exact model/effort unverified.

Preflight and fresh review repaired three release problems: stale public
macOS claims (`5f81eb06`), unsupported `cargo zigbuild check` (`4feb2b07`),
and missing musl/seven Linux-only crate notices (`4bc1f6f3`). The notices
now union all three shipped target graphs, preserve previous texts and
include the shipped native mimalloc and full musl material. All repairs
have confirmed reviews with no remaining blockers or majors. Zig 0.17.1
and cargo-zigbuild 0.24.1 were installed; both Linux helpers cross-build
and pass independent gzip/hash/ELF/static-link/stripping checks. Linux
runtime/container/real-sshd execution remains unrun on this Mac.

Developer ID Release and isolated Debug builds pass (exit 0). Apple
notarization `6038c7d3-90ba-4fd9-a4a3-49ded64a604a` is Accepted. Both final
app copies pass strict signatures, stapler and Gatekeeper (exit 0).
Independent ZIP inventories match every byte, mode and internal symlink;
bundled documents match frozen source. The final ZIP is 37,523,953 bytes,
SHA-256 `3a2670d18b28d5f8d26b8778242371aecaf2a9a8039fd5f5f869689bf265278c`.
Sparkle's Ed25519 signature verifies with the unchanged embedded key;
version/build, URL, length and minimum OS match. Independent final-artifact
review found no packaging blockers or majors, conditional on the remaining
gates and manual acceptance.

All 13 preserved older-runtime upgrades, including published 0.2.0, pass
identity/data retention and a new task. All five embedded stages exit 0:
cleanup, three context formats and layout helper. Private official Codex
0.167.1 and installed Claude Code 2.1.321 pass stand-in probes against the
packaged runtime (exit 0), including hooks, trust, background completion
and model-visible coordination. Codex's upstream monitor exit 1 reflects
changed source; independent source review found the changes compatible,
and the latest-binary probe passed. The old REVIEWED baseline remains
unchanged during the freeze; the provider contract now describes 0.167.1's
local-tool `cwd` without claiming remote-executor coverage.

Full frozen-source regression exits 0 in 4,385 s: fast, runtime and app
tiers, including 58 Python suites / 892 cases and the terminal integration
suite (52 terminal tests). The realistic soak against the final notarized
packaged runtime exits 0: 20,000 files, three agents, 15 minutes; worst-task
overlay p95 4.7475 s, zero request errors/timeouts/indexer restarts, final
convergence 0.3 s. Runtime RSS peaks 23.9/24.2 MiB and indexer 100.2/99.7 MiB
across the two halves; load is not inconclusive. All automated gates pass.
Manual UI, install/update and Release performance acceptance remain
unrecorded. After being told those checks were pending and publication was
held, the user explicitly instructed "publish now"; this authorizes shipping
with those checks pending, without marking them passed. The frozen source
and final package stay unchanged.

GitHub v0.3.0 is published as latest, with the final ZIP and signed feed
(publication November 11 UTC / November 10 local). Website commits
`14bdb830` and `3ad36338`, and tap commit `4ec0ec6e`, are independently
reviewed and pushed to their respective main branches without force. Both
Casks are byte-identical with the final hash;
OS/hardware requirements and enabled download links are preserved. The
site-generated subtree is not a fast-forward of the independent tap, so
its own-history commit is used; no forced push. Anonymous latest-release ZIP
and feed downloads match final bytes, checksum, version/build/URL/length
and Ed25519 signature. The freshly downloaded app passes exact inventory,
strict signatures, stapler and Gatekeeper (all exit 0). GitHub Pages build
42980661227 succeeds at `3ad36338`; anonymous live homepage bytes exactly
match the reviewed page. The public tap Cask exactly matches both reviewed
copies and the final checksum. Publication evidence: `published-release.json`,
`published-latest.json`, `pages-build-final.json`, `pages-runs.json`,
`public-verification/verification.json`, and `public-*.log` in `build/RC14/`.
Temporary RC14 source/site/tap checkouts are removed after retaining evidence.
No production app launch or user-session interruption has occurred.

## Folders and speed, November 9–10, 2026

Claude landed FD1–FD3 and SP0–SP7 on `main` (`f038f744` through
`7b429a36`), but WORKTABLE.md still called the sprint planned. The
November 10 continuation reconciled the handoff with the commits and
per-ticket measurements in FOLDERS_SPEED_SPRINT.md. FD1–FD3 add consented,
cancellable Git setup for plain folders; SP0–SP7 instrument performance and
change the terminal path, concurrent decoding, pane layout, store/row
observation, task switching, startup and pulse clock. Checks, measurements
and deviations are in each commit; review minors remain in FOLLOW_UPS.md.
No user's Release report or visual acceptance is inferred from the harnesses.

SP7's final combined change (`b96cbe9b..7b429a36`) received a fresh,
independent Codex review on November 10: no blockers or majors; both earlier
majors (clock overhead and a stall freezing the watchdog) confirmed repaired.
Evidence: `build/Resume-20261110/sp7-review.md`. Reused unchanged passing
final-repair pulse, fast and private Debug evidence in `build/SP7/`; the
preceding app tier also passed. The user's November 10 model override
covers the Codex continuation and review; current model/effort is unverified.

The continuation reproduced SP6's incomplete runtime gate (76 tests, one
failure) and diagnosed its fixture race: the second task could register
before fake Claude's initial prompt hook, causing the valid coordination
note on stdout to violate an empty-output assertion. Test-only repair
`a399e8e` validates the hook's documented JSON, sends the first prompt
after the second shell is running and preserves the private terminal's
traceback on a failed input/acknowledgement. Focused test exit 0; restoring
only the old assertion fails at the ordered prompt (negative-control exit
1, expected). Fresh independent review: no blockers or majors, privacy and
both live-terminal continuity assertions preserved. Fast gate exit 0.
Final runtime tier exit 0: 58 unittest suites, 892 cases reported,
26 optional skips (archive/opt-in/root-only cases). Synthetic oracles:
18 passed, 0 failed, 12 corpus cases skipped. The load and map-coverage
probes passed; listen nine tests (one root-only skip), output-wait four
(echo 18–25 ms). Reused the existing pinned pre-SM12 runtime binary for
its compatibility test; copy hashes in `reused-archive.sha256`. Logs,
reviews and `summary.json` in `build/Resume-20261110/`. Nonfatal compiler
and test-pipe warnings are recorded in FOLLOW_UPS.md.
Product source is unchanged, so the passing app/private Debug evidence was
reused; no production/Play launch, user-session interruption or release.

## The worktable's State, November 6–9, 2026 (third trim)

Moved here word for word from the worktable on November 9, 2026, when the
SSH sprint's runtime side landed: the 0.2.0 publication and RC13, NT1, the
cleanup audit, DB1, AF1, N7–N11, UI1–UI11, FB1–FB3 and the gates on RC13.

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

## The worktable's State, November 6, 2026 (second trim)

Moved here word for word from the worktable on November 6, 2026, when it
was reorganized: N4, the coordination sprint AC0–AC5, N1's gates and N6.

- **N4, the MCP trust spike (AG0)**, through the real-agents tier
  (`scripts/test_mcp_trust.py`, `build/Agents/ag0/`): a stand-in server
  declared to Claude Code 2.1.319 and Codex 0.166.0 starts and is called on
  every task with no dialog about the server. Calling its tool asks on
  every task under the agents' default permissions, and nothing with the
  tools pre-approved in the declaration (Claude `--allowedTools`, Codex
  `default_tools_approval_mode="approve"`). One fresh Opus review approved
  it; its point for AC4 (verify the pre-approval under default
  permissions) is in AC_SPRINT.md.
- **Agents work in their task workspace** (AGENTS.md, "Work where Noon can
  see you", November 6): Noon sees no file outside it, so AC0's executor,
  working in `~/Developer/atlas-ac0` as AC_SPRINT.md said, kept its token
  on `AC_SPRINT.md` for an hour (182 tool calls, 3 writes, none placed).
  Docs only; N10 in TICKETS.md makes the case visible.
- **AC0, the measuring stick** (the agents' coordination sprint):
  `scripts/measure_agent_channels.py` measures, with stand-in models and no
  account, what each agent sends (Claude Code 2.1.319: 29,499 characters of
  tool definitions in every request; Codex 0.166.0: 21,160); Noon adds
  nothing yet. With a stand-in server declared: Claude Code defers every
  MCP tool (a name each in every request; `ToolSearch` loads one before a
  call), Codex sends a server as one `mcp__<server>` namespace tool every
  request, its instructions as the description; `--allowedTools
  mcp__noon__*` and Codex's `"approve"` mode both pre-approve (checked
  unpaid). The collision scenario
  (`test_two_agents_edit_one_file`, paid, `build/Agents/ac0/run2/`): Claude
  and Codex changed `shared.py` two ways; Noon knew the shared file and
  forecast the conflict while both were in Review, neither agent was told,
  and B's merge met that conflict. Tokens: Claude 127,786 input (110,627
  cached), Codex 67,284 (61,952 cached). Details in AC_SPRINT.md.
- **AC1, the facts** (`Runtime/src/agents/facts.rs`): what Noon can tell
  an agent about the other tasks of its project (`others`, `file`,
  `shared`, `find`, `since`), read-only from the database, the code graph,
  `forecast.json` and `owners.json` (both new, beside the code graph).
  p95 on 10 tasks × 5,000 changed and 200 added files: `others` 20.7 ms
  (at its 20 ms bar), `shared` 6.7, `find` 2.9, `file` 2.4 ms. One fresh
  Opus review: three majors (added files through the footprint, `since`
  missing newly shared paths, `near` dropping deletions) repaired and
  confirmed.
- **AC2–AC5, the agents told and asking** (each with one fresh Opus review,
  majors repaired and confirmed):
  - AC2: both agents' hooks print a brief at session start, a delta at a
    prompt, a note on a file another live task changed (kept in
    `told.json` once printed; `advice` records). Verified with real Claude
    Code 2.1.319 and Codex 0.166.0 against stand-in models (the checks),
    and once paid (`build/Agents/ac2/run1/`): Codex was told twice that
    Claude had just changed `shared.py` and edited it anyway.
  - AC3: `atlas-runtime mcp`, three read-only tools (`noon_status`,
    `noon_file`, `noon_find`) from one table; `asked` records; P1.13a's
    capability table and the app's `RuntimeCapability`.
  - AC4: the server declared to every observed task, its tools
    pre-approved (Claude `--mcp-config` and `--allowedTools mcp__noon__*`,
    Codex `default_tools_approval_mode="approve"`); the app's first
    Settings window ("Agents may ask Noon about other tasks"). Paid, under
    the agents' default permissions: no dialog, the tools named and called
    (`build/Agents/ac4/`).
  - AC5: the agent's card, the Coordination popover and the task's row
    show what Noon told it and what it asked. The app now reads the new
    record kinds (it refused unknown ones, which would have stopped its
    whole activity feed).
  - Costs per request: Claude 65 characters (three deferred names), Codex
    1,529 (the namespace); a brief ≈ 37 tokens, a note ≈ 25. Hooks p95: a
    note 3 ms, a prompt 8 ms, a brief 29 ms.
- **N1, `main` after the map sprint:** `verify.sh full` passed in parts:
  everything through `test_workspace_incomplete.py` on `29c794a`
  (`build/N1/full.log`), then the rest of the runtime tier and the whole
  app tier on `ed33c90` with no step failing (`build/N1/full-rest.log`).
  `check_claude_hooks_installed.py` and `check_codex_hooks_installed.py`
  pass on Claude Code 2.1.319 and Codex 0.166.0. The soak's quiet rerun is
  still due (Next).
- **The release gate, the realistic soak** (20,000 files, 3 agents,
  15 minutes), passed on `29c794a` (`build/Soak/n1-realistic/`): a task's
  change on the map p95 4.50 s, runtime 24.2 MiB, indexer 97.5 MiB, no
  restarts, no errors, converged in 0.3 s. One 10 s delay hit all three
  tasks at once while builds ran beside it, so a quiet rerun is due.
- **N6 landed** (Sol / medium explicitly authorized November 6;
  reviewed implementation `febaceb`): shared bounded configuration discovery for base and live scans;
  configuration first, sources next, data JSON last within the same 32 MiB
  budget; infer omitted module resolution and excluded importers' nearest
  config as likely; retain the fallback's actual failure reason. Cal.com:
  6,789 → 18,520 resolved, all 469 exact retained; 17,659 → 6,204 unresolved
  (the user explicitly accepted 6,204 instead of the original <6,000 target
  and instructed the merge, November 6), 51.4 s (<72 s). Excalidraw's code graph:
  3,414 → 3,934 resolved, 1,075 → 554 unresolved, exact unchanged; template
  unchanged (371 resolved, 313 unresolved). Fast gate, private Debug build,
  web integration, jobs (14) and overlays (7): exit 0.
  SM27 oracles: 27 pass, 2 corpus cases unavailable; all 54 publication dumps
  byte-identical after replacing only each run's project UUID. One fresh
  Opus 5.5 / high review found a major (all JSON put before sources), repaired
  with configuration-only priority and two budget regressions, confirmed with
  no remaining blockers/majors. Evidence: `build/Density/N6/`.

## The worktable's State, November 3–6, 2026

Moved here word for word from the worktable on November 6, 2026, when it
was trimmed again: each ticket's result, checks and review.

- **Phase 0 of the map platform plan** (`~/.claude/plans/create-a-plan-to-fizzy-ocean.md`),
  each with one fresh review, repairs confirmed:
  - SF1 (P0.2–3): structure first; a failed run keeps it.
  - P0.4: "Partial map" for every limit; unmapped languages named.
  - P0.5: an analyzer's crash costs only its part; gates fail on one.
  - P0.6: an unreadable map is said once, downloaded once.
  - P0.7: OS and editor clutter never part of a map.
  - P0.8: map progress (phase, files, elapsed, queue) and Cancel.
  - P0.9: map-run records and Help → Save Diagnostics… (maps opt-in).
  - P0.10: `verify.sh` tiers and a hosted fast gate (not yet pushed).
  - P0.11: release scripts in `scripts/release/`.
  - P0.13: runs the runtime starts on its own keep an unchanged map.
  - P0.14–15: sparse checkouts map; large unused files aren't read.
  - P0.17: the upgrade tests build their old runtime from history.
  - P0.18: this file trimmed, its history in HISTORY.md.
  - P0.16: layout fallbacks logged; a helper failure retried, a scene's
    kept; saves coalesced and closed at shutdown; the visible project first.
  - P0.12: over 250,000 files a map of the 250,000 that rank first (none
    past 1,000,000); folder groups stop at a depth that fits.
  - OS2: Merge's filter check on Git 2.39; the coordinator harness's
    flake fixed.
- **Phase 1 of the plan, the live whole map,** each with one fresh review,
  repairs confirmed:
  - LM1: the code graph's store (`codegraph.sqlite3`: a base and per-task
    overlays, a canonical dump).
  - LM2: the indexer child builds each project's base (file digests) from
    its newest map, resuming, skipping unchanged files by stamp, paused
    while a map runs; `activity.read` `codegraph`.
  - LM3a: each file's owner (the map's ownership rule), language and
    lines; an extractor bump never trusts old rows; recycling measures the
    physical footprint.
  - LM3b: JavaScript/TypeScript and Python import edges, unresolved ones
    kept with their reason; parse results cached by digest and runtime
    build, in committed batches; partial only for limits on own code.
  - LM6: `project.map.files` (columns in owner, folder, name order, paged
    under 6 MiB of JSON, by revision) and `project.map.edges` (by file
    index, linear in its owners); capability `whole_map_v1`; Swift
    decoders. The revision moves only when a file or its edges change.
  - LM7a: the whole scene in Core (`level = .whole`): every overview card a
    group of frames sized by their files (bins F0–F9), titles distinct by
    path, packed by `WholeSceneLayout` (corpus ratios 0.95–1.35); other
    scenes byte-identical.
  - LM7b: the app's Whole map button. Frames are drawn with titles and
    file counts. A drill is a camera move onto a frame (Back, breadcrumbs,
    Home, Return, the outline), and Fit shows everything. The camera
    follows only the project it was aimed at. Two repairs were confirmed.
  - LM8a: a shown whole map reads `project.map.files` page by page (the
    activity feed's `codegraph` statuses say when). It is sized by every
    file each owner holds. A failed read retries with backoff, and a moved
    base is `invalid_cursor` from the runtime. The repair was confirmed.
  - LM8b: files as tiles in their owners' frames. The cost follows what is
    on screen (row strips clipped to the columns, so gaps show the frame).
    A click picks a file from 6 pt, and a double-click opens it. The repair
    was confirmed.
  - LM8c: a tile's file after a rest on it, folder bands, and folder names
    and then file names up close (120 a redraw, nearest the centre). The
    repair was confirmed.
  - LM8d: import edges among the frames in view, once the camera rests (a
    glide is waited out). `project.map.edges` takes owner lists of 1–64,
    with first indexes from one grouped pass. The repair was confirmed.
  - LM3c: Go, Rust and Swift edges in the code graph. Go and Rust parse on
    the code graph's time. Go keeps up to 250,000 file pairs, measured at
    about 0.9 KB each. A panicking analyzer costs only its language. Two
    repairs were confirmed.
  - LM4: each task's worktree changes reach the indexer as deltas (1 s
    quiet, 3 s cap, 64 paths; re-lists on gaps, Git operations, Git panel
    writes, new bases, and every 10 s while the Git status sampler is
    blind). Ended tasks are followed for saves, after a restart too. Drops
    are kept until confirmed. The child only acknowledges deltas. The
    repair was confirmed.
  - LM5a: each task's overlay in the code graph from its deltas (`added`,
    `modified`, `deleted` against the base; reverts remove rows),
    `project.map.live`, capability `whole_map_live_v1`. Deltas run while a
    build is paused. Listings are lenient and capped. Stores stay open. The
    reply is under 6 MiB. Clutter and nested repositories are no part of an
    overlay. An unreadable path costs only itself (limited). Two repairs
    were confirmed.
  - LM9a: each task's changed files lit on the whole map in its agent's
    colour (a deleted file outlined). Reads follow the `overlays` count,
    with lookups by hash, marks built off the main actor, paths grown in
    place, and a retry backoff. Two repairs were confirmed.
  - LM5b: each task's changed JS, TS and Python files carry the import
    edges of its view (the base without what it changed, plus what it
    added). They are what a base built from the worktree would give them.
    - Configuration is followed through `extends` and `references`.
    - Changed files' parses are kept in the child by path and digest: 1,024
      changed files cost 1.4 s once, then about 27 ms a delta. Reads are
      fingerprinted by their own bytes.
    - A new base leaves rows `stale` until the relist that follows
      (`project.map.live` counts them).
    - The repair was confirmed. The design study is `build/LM5b/design.md`.
  - LM9b: on the whole map, each agent's token stands on the tile of the
    file it last touched, which glows in its colour while the touch is live.
    The minors' repair was confirmed.
  - LM5c: the same edges for Go, Rust and Swift files. Context files (every
    file of the language) are read in a context form, without their own
    imports, `use`s or type references.
    - Context parses missing from the base's cache are kept in the child,
      and at most 512 are parsed afresh a delta (`overlay_edges_deferred`).
    - Nothing resolves while a base builds, and a delta resolves only the
      languages it touched.
    - About 13 ms a delta at 10,000 Go files. The repair was confirmed.
  - LM5d: `project.map.live_edges` (capability `whole_map_live_edges_v1`)
    serves a task's resolved overlay edges, page by page with interned
    paths, counted as JSON escapes them. Core decodes it
    (`WholeMapLiveEdges`) and counts it against the client's inspection
    slots; nothing in the app reads it yet (CO1–CO2). The repair was
    confirmed.
  - LMF1 (from LM5c's review): `setup.cfg` and `.cargo/config(.toml)` wake
    their language, and a path appearing or going in the view (an
    `App.vue`, a link) wakes the web analysis. The repair was confirmed.
  - LM10a: each file's definitions in the code graph (`atlas-syntax`'s
    `symbols`, from the grammars' `tags.scm`), the base's and each task's
    own, read by `project.map.symbols` (capability `map_symbols_v1`).
    - Schema 5 adds the tables to a schema 4 code graph in place.
    - The base's pass is the indexer child's own work after `base_done`,
      sent to each new child until `symbols_done`.
    - Only definition patterns run, with no doc-comment parts, and a file
      stops at 2 s.
    - A read whose symbols aren't made for the file's content says
      `pending`; `limited` says what cut them.
    - A definition's digest leaves out those inside it.
    - The repair of three majors was confirmed.
  - LM10b: a task's added, modified and removed definitions against the
    base (`session.symbol_changes`, capability `session_symbols_v1`).
    - Matched by text first, then by name and kind in order.
    - Files pending or limited on either side aren't compared.
    - The repair of four majors was confirmed. Two of them, a file deleted
      outright and a version bump, were fixed in LM10a's repair.
- **Phase 5, the platform:**
  - EN2: map publications of schema version 2 are read by both decoders,
    with their unknown fields and values kept and hashed. Writers still
    write version 1.
    - The runtime serves a version 2 publication as its tree, and the app
      keeps the reassembled tree.
    - Every key is a lowercase identifier. Each record, and the header, is
      at most 256 KiB.
    - The vectors come from `architecture_vectors.py`, checked against
      `docs/architecture-publication.schema.json`. `docs/SCENE.md` is new.
    - Two repairs were confirmed: the app couldn't receive version 2
      publications, then their header was unbounded.
  - EN3b: file types in one table (`atlas_syntax::filetypes`). It is used
    by the structure tier's language note and source counts, the code
    graph's own-code test and the symbols. Sets that differ on purpose keep
    theirs and say so.
  - EN3d: the app's analyzer names are generated from the runtime's table
    (`names.rs` and `scripts/generate_analyzer_names.py`, checked in
    `verify.sh fast`).
  - EN3e: `Package.swift` manifests are read within a count and byte budget
    (2,000 manifests, 16 MiB, 1 MiB each), not the clock.
    `SWIFTPM_VERSION` 2. The repair (the version bump) was confirmed.
  - All three keep publications' meaning: the oracle dumps' 56 semantic
    revisions are equal.
  - FU3: merge orders by project name; the footprint says when only the
    first 10,000 files were grouped (`files_limit`, its own field) and reads
    "+N or more" for a next page; the render probe's failure line names its
    cases and the load. The repair (`truncated` also meant 100 files a
    system) was confirmed.
  - FU2: in the Coordination popover, a conflict path the task deleted reads
    "deleted in this task" instead of opening a missing file. Confirmed.
  - FU1: every full-tier adapter's panic is unit-tested, the
    shared-definitions budget is split equally by task, and a cut count
    reads "at least" on the row, hover card and popover. The repair (two
    views missed it) was confirmed.
  - P1.14a: the legacy `project.map` method is removed, with its capability,
    `code_map::index` and Core's `ProjectMap`. No app ever called it. The
    review was confirmed.
  - P1.13f: the canvas's lookups (kinds, frames and edges by id, the group
    nodes) are built once with each laid-out scene, not on every drawing
    pass. Confirmed. Follow-ups:
    - the per-pass agent overlays (`overlaySessions`, `liveTiles`, about
      0.35 ms) need their inputs' revisions to be memoized;
    - the whole map's non-group frames could be precomputed like the groups;
    - a few event-time linear scans could use the new lookups.
  - EN3a: the full tier's 14 adapters are one table (`FULL_TIER`).
    - Publications are byte-identical: the 56 oracle-case dumps match, and
      the review's 16,218 comparisons over budget cuts, dropped layers and
      every panic hook matched too.
    - Confirmed with minors.
- **Phase 2, coordination:**
  - CO6: where tasks changed the same definitions. A pair of running tasks
    lists the definitions both changed in the files they share.
    - Definitions are named by their container (`A.__init__`, `Foo.new`,
      Go's receiver, a Swift extension's type; `symbols-3`, schema 6).
    - The rows, the hover card and the Coordination popover say them before
      shared files.
    - At most 500,000 definitions are compared a read; a forecast's read
      skips them.
    - The repair of three majors was confirmed (same-name methods of
      different types, removals named from another class, no budget).
  - CO1: where tasks' changes meet. Pairs of tasks that changed a same path
    and `delete_modify` warnings (both tasks) come from their overlays.
    - `activity.read`'s `coordination` counts the live tasks' (the child
      counts after each changing delta).
    - `project.coordination.read` (capability `coordination_v1`) gives them
      in full, within 1 MiB, the tasks at most half.
    - The shared paths equal the app's own overlaps on the same base.
    - The repair was confirmed.
  - CO2: dependency overlap. A file one task changed that imports, to depth
    2 (3 at most), a file another changed, in its own view, with the
    shortest chain (`a_depends`, `b_depends`, `top`).
    - Every changed file's walk runs forwards one level at a time, so a cut
      (10,000 files a walk, 2,000,000 edges a read, live tasks first) loses
      only the deepest level.
    - The slowest read measured is 0.97 s (10 tasks × 5,000 files); dense
      Go-like graphs read in 0.2 s at depth 3.
    - Two repairs were confirmed (a budget that starved later pairs, then
      later dependents at depth 3).
  - RB1–RB2: the code graph child.
    - Memory is checked after deltas too, except while a base is due.
    - After each base, overlays of tasks Noon no longer has, or whose
      workspace a cleanup removed, are swept (`retain`), and the counts come
      with the base, so a restart or a late-followed project has them.
    - The build hands its store back (no second `quick_check`).
    - Both reviews were confirmed with minors only.
  - CO4a: the app reads `project.coordination.read` when a project's
    revision or base moves while it has two tasks: at most every 3 s, one
    read at a time, failures backed off.
    - A task's row says the most serious in amber ("Deleted a file Codex
      changed", "2 files also changed by Codex", "Imports changes by
      Codex"), all of them in its help.
    - The agent's hover card lists the warnings' files and up to two import
      chains.
    - The app keeps its own per-file overlaps for shared files: they follow
      the checkout and aren't capped at 16 paths a pair (the plan had the
      runtime's replace them).
    - The repair was confirmed (warnings lost after a restart, fixed by
      RB1's counts).
  - CO4b: on the map, tokens of tasks whose changes meet are linked in
    amber, with the shared files' count at the middle (solid, with a warning
    glyph, for a delete/modify).
    - On the whole map, a tile two tasks marked is ringed (dashed, over a
      dark halo, apart from a selection's solid square), and its frame's
      border is dashed amber.
    - Notes are built once per change. The repair was confirmed (the ring
      looked like a selection).
  - CO3: merge forecasts. Each live task's state (its HEAD plus its changed
    files as they are now) becomes a commit through a private index, and
    `merge-tree` forecasts live pairs that meet and each task against the
    project's branch (`project.coordination.read`'s `forecast` and
    `target_forecast`, capability `coordination_forecast_v1`).
    - Everything a forecast writes goes to a private object store, with the
      repository's as an alternate. The private index writes nothing
      beside the agent's, and Git through `GitReader` is never the task's
      own operation. A merge driver, a partial clone or a filtered file
      makes it unavailable.
    - The test checks each forecast against a real `git merge`, the agents'
      indexes byte-identical (a stat-dirty file and a split index
      included), and the user's object count unchanged.
    - Two repairs were confirmed (objects in the user's store, a split
      index written into the agent's gitdir, memoized commits for another
      state; then porcelain `diff` refreshing the agent's index).
  - CO5: the app shows the forecasts. Predicted conflicts come first on a
    task's row and card and make a map link solid. The task's status bar
    has a Coordination popover (the forecast into the branch, then each
    other task: its forecast with Open links, shared files, delete/modify,
    import chains). The merge line adds the forecast with uncommitted
    changes.
    - A finished forecast moves `activity.read`'s `forecasts`, so it is
      read again (the review's major), and one task's forecast is read too.
      The repair was confirmed.
  - CO7: merge-order advice (`project.coordination.read`'s `merge_order`):
    the largest set of running tasks that merge cleanly into the branch and
    with each other first, then the others by fewest predicted conflicts,
    shown in the task's Coordination popover. The repair was confirmed
    (ended tasks kept a frozen order).
  - RB3: the coordination counts start from the live tasks (11 ms with 18
    ended tasks sharing 10,000 paths, was 130 ms); a counting error is
    logged; a row inside a folder that became a nested repository goes,
    unless the base tracks that folder (the repair: Git still lists its
    changes); a held edge note is logged once. The repair was confirmed.
  - ND4: a task's footprint by system (`session.footprint`): its changed
    files grouped by the system owning them (an added file takes its nearest
    folder's), shown in its Changes tab ("Runtime 12 · Core 3 · +2 more",
    each selecting the system on the map). The repair was confirmed (a
    failed read looped; a second file in a new folder lost its system; the
    read lagged the overlay).
  - ND1: the suggested merge order under the running tasks in the Tasks
    list, and as the first part of the project's Repository pane list. Two
    repairs were confirmed (it overflowed a short pane, then was squeezed to
    its label).
  - EN1: the parsers in their own crate, `atlas-syntax` (`Runtime/syntax`),
    the three cycles broken through `common.rs` and `paths.rs`; the gates
    run `--workspace`. Confirmed with minors only.
  - LM11: the whole map's tile render probe (`measure_tile_render.sh`, in
    `verify.sh app`), at 10,000 and 100,000 files and four zooms, 2×.
    - The worst p95 is 6.05 ms on this idle Mac (8 ms budget). It warns past
      8 ms, and fails past 24 ms or when a case draws nothing; `--strict`
      fails at 8 ms.
    - The tile drawing moved unchanged into `WholeMapTileDrawing`. Two
      repairs were confirmed (it drew at 1× with a case empty; a busy Mac
      failed it).
- **RID1 (the user's app, November 5):** after a restart, macOS gave the
  Data volume another device number (…230 became …232), and every project
  read as "replaced".
  - A directory is now the same while its path and inode are; the device
    number is information only.
  - That applies in Atlas (project and workspace bindings, owner intents,
    cleanup journals and restores) and in ISO-Framework (`0cb6ee8`,
    `117b573`, pushed to its `main` with the user's go-ahead).
  - `test_repository_renumbering.py` shifts every stored device number and
    checks the map, merge, a new task, Resume, cleanup before and after,
    and Finish. A real replacement and a mounted volume are still refused.
  - Two reviews; both repairs were confirmed.
- **CI (November 5):** the fast gate runs on pull requests and by hand only
  (the user's decision, after GitHub stopped starting jobs at the spending
  limit), not on pushes: macOS minutes count ten times on a private
  repository, and the local gate runs before every merge. The runtime tier is a manual workflow (`runtime.yml`), not
  yet run.
- The shell-trace test (`claims_match_what_bash_and_zsh_actually_ran`) tries
  each shell up to three times, because a background job's error can split
  zsh's trace line (it failed about 1 run in 20). Its review was confirmed.
- A flaky test fixed: `test_codegraph_job.py`'s owner test now holds the
  map's change watcher off and waits out the racy window (16 of 16; 1 in 8
  failed before). Its review was confirmed.
- CI1: the hosted fast gate's first runs on GitHub's `macos-15` (Git
  2.39.5) failed on two Rust tests that assumed this Mac:
  - `check-attr --source` is now asked only where Git has it, in both
    loops of the filter test;
  - the shell-reads test drains every 2 ms, not 10. The loss the runner
    showed (5 of 65) is designed, and is in the provider contract's gaps.
  - The gate passed on `8b30fa9` (513 Rust tests). Git 2.39's fallback
    reads the sparse case right, so the macOS 14 path is fine. One review
    blocker (the second loop) was repaired and confirmed.
- **The roadmap's item 1, real agents and truthful presence** (November 5),
  each with one fresh review, repairs confirmed:
  - AG-R1: `verify.sh agents` (opt-in, `ATLAS_REAL_AGENTS=1`) runs the
    installed Claude Code (2.1.318) and Codex (0.166.0) through a private
    runtime as the app does: a task, its states and activity, Stop with a
    background command, Resume into a next prompt; transcripts in
    `build/Agents/<run>/`. Typing is kept from changing the machine
    (stand-in package managers, Esc on update offers, prompts only on a
    quiet screen). An early version's stray Enter updated the user's Codex
    from 0.162.1 to 0.166.0 (the hooks check passes on it). What it found is
    AG-R4 below.
  - AG-R2: each task's last touched file is kept by the runtime
    (`last_touches` in the snapshot), so a quiet agent keeps its place after
    the journal lets its records go, and after a restart.
  - AG-R3: a terminal task's Working comes from the runtime (`busy`: a write
    while its terminal prints, both within 5 s), on the row and the token,
    wherever the project is shown; the user's own save doesn't count.
  - AG-R4a: Noon's Codex hooks are the same for every runtime build
    (`"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event`), so builds from it on
    share one trust; switching with an earlier build (the installed Noon.app
    until a release has it) asks each time.
  - AG-R4b: "Waiting for Claude" or "Waiting for Codex", with where to look
    (the folder's or the hooks' trust, or the next prompt) in the tooltip,
    the agent's card, VoiceOver and Help; the tier checks the write reaches
    the map.
  - AG-R4c: `check_claude_hooks_installed.py`, the installed Claude Code
    checked through Noon's runtime with a stand-in model, no account, none of
    the user's variables or settings. It covers ready, working, a Read, an
    approval (denied) and review; the interactive terminal, the trust dialog and Needs
    input stay `verify.sh agents`'. All seven pass on 2.1.318.
- **The roadmap's item 3 begun, truthful under load:**
  - SK2b: tasks started together on a large repository all get their turn.
    - A queued start waits up to 10 minutes for the project's lock (was 40 s:
      3 of 8 failed on 100,000 files). The 45 s deadline counts from when
      the checkout holds the lock, so a task still fails at the lock, never
      partway through.
    - Stop ends a task waiting its turn at once, and its agent never starts,
      also after the lock frees. A burst of controls meanwhile can't end the
      task or the runtime. A supervisor that ends before its agent fails the
      task, never the runtime.
    - A task whose creator found the lock held says so where its terminal
      will be (the snapshot's `queued`): "Waiting its turn: another
      workspace, a merge or a cleanup is using the repository…".
    - Its repairs were confirmed (two for the queue, one for the text).
  - TR1a: what the coordination's pair cut leaves out is said (`pairs_unlisted`,
    `unlisted_live` with their forecasts, which the merge order now uses),
    dropped warnings still warn, and the import walk's cut is said.
  - TR1b: each task's changed files whose imports weren't resolved (past a
    delta's 1,024, deferred, an analyzer failed, or while a base builds) are
    counted per language in the code graph (schema 7) and said on its row,
    card and popover, and to the tasks it may meet.
  - SK1: the soak tier (`scripts/soak.py`, `verify.sh soak`). It runs the
    release runtime on a synthetic project, with stand-in agents writing,
    committing and switching branches, and the app's polling.
    - It measures each task's overlay latency (open-loop markers), the
      requests, the runtime's and the indexer's memory and restarts,
      forecasts, and status-exact convergence after the writers stop.
    - **The realistic profile, the release gate (20,000 files, 3 agents,
      15 minutes), passed on `main` once** (`build/Soak/sk1-realistic/`). It
      can fail intermittently until SK2c: a 1.5-minute run, `build/Soak/dev6/`,
      left 2 deleted markers in their overlays. The run used the script
      before its final review fix (the convergence's expected statuses; that
      run converged, so its numbers hold). The run's numbers:
      - overlay p95 4.4–4.5 s per task, no timeouts;
      - snapshot p95 8 ms, Changes p95 0.38 s;
      - runtime 24 MiB and indexer 97 MiB, flat, no restarts;
      - 71 forecast changes, converged in 0.2 s, no errors.
    - The stress profile (100,000 × 8 × 30 minutes) is SK2a's comparison
      (Next).
- **The map sprint (MS0–MS11, November 5–6; the user's decisions and the
  tickets are in HISTORY.md, "The map sprint"):** the code graph connects
  Swift (likely type references), Rust (modules and crate paths), Python
  scripts, TypeScript workspaces and Go on real repositories, all byte-
  identical in the publications; the whole map is the default view, with
  bundled connections at every zoom (likely ones lighter), a stable
  connectivity-aware layout, communities (the palette button), and the
  inspector's connections and most imported files (MS9: a system's imports
  each way from the summary, a file's `project.map.file_edges`, the
  project's `hubs`; one fresh Opus review, one major (a frame's counts
  missed the owners it holds) repaired and confirmed). Every ticket had one
  fresh Opus review; every major was repaired and confirmed. The final
  measurement (`build/Density/MS11/`, `MS11-atlas/`; the baseline is in
  HISTORY.md):

  | repository | files | edges (exact / likely) | unresolved | system pairs | files with an edge |
  | --- | --- | --- | --- | --- | --- |
  | atlas (this repository) | 846 | 1,912 (114 / 1,798) | 654 | 48 | Swift 237/274 · Rust 101/116 · Python 66/78 |
  | excalidraw | 1,315 | 3,414 (3,120 / 294) | 1,075 | 314 | TypeScript 560/684 |
  | calcom | 7,702 | 6,789 (469 / 6,320) | 17,659 | 1,685 | TypeScript 2,469/5,026 |
  | full-stack-fastapi-template | 252 | 371 (371 / 0) | 313 | 66 | TypeScript 84/109 · Python 23/43 |
  | microservices-demo | 364 | 35 (0 / 35) | 77 | 0 | Go 9/29 · Python 6/13 |
  | ripgrep | 237 | 266 (78 / 188) | 0 | 23 | Rust 76/110 |
  | kubernetes | 31,435 | 131,059 (0 / 131,059) | 25 | 10,659 | Go 5,336/17,904 |

  What stays unresolved: Python's imports of third-party and standard
  modules (654 here, by design); cal.com's `tsconfig` shapes the resolver
  refuses (12,852 `web_configuration_unsupported`, N6 in TICKETS.md);
  excalidraw's imports of assets and npm packages. Go's connections are all
  likely: the strict Go rules prove nothing on real modules (every edge is
  `go_local_package_member`).
- **The queued tickets (TICKETS.md), November 6, executed by Opus 5.5:**
  - N1 (in progress): the realistic soak passed on `29c794a`
    (`build/Soak/n1-realistic/`): a task's change on the map p95 4.50 s
    (sk2c-realistic-2: 4.27 s), runtime 24.2 MiB, indexer 97.5 MiB, no
    restarts, no errors, converged in 0.3 s. One 10 s delay hit all three
    tasks at the same moment (max was 6.0 s) while builds ran beside the
    soak; a quiet rerun is due. `verify.sh full` stopped at a stale test:
    since SK2b a supervisor whose control pipe closes before its agent runs
    takes the parent as gone, and the ownership test closed it at once
    (`aeddd05`, the pipe kept open; its review approved). The rest of the
    regression is rerunning.
  - N2: the whole map says what it waits for: in its header, before the
    map's notes ("Indexing 12,400 of 31,435 files…", "Reading 31,435
    files…", a failed index with its reason, "No files to show" with Show
    Structure, "The files show once the project's map is complete" for a
    structure-only map), and a word inside frames without tiles. The
    numbers are their own object, so progress never redraws the window.
    Help and MAP_GUIDE describe the whole map and each language's proven
    and likely connections. One fresh review; three majors (the line hidden
    on Go and Rust repositories, a promise of indexing without a complete
    map, the guide's Rust and Python rows) repaired and confirmed.

## State on October 27, 2026

**`origin/main` merged (October 27; `8b05218`):** a cloud session rebuilt
AM3 and AM4 on `76c8a55`, the last commit pushed, and moved `origin/main`
to it (`166f989`, branch `claude/am-sprint`). Local `main` already had
both (October 16) and 78 later commits, RC7 included. The merge keeps
local code and docs and takes only the cloud's Linux `process_started`
(`merge.rs`; macOS code unchanged). One finding of the cloud's reviews also holds here (a deleted
`.gitignore`, Known limits). `main` still doesn't build on Linux
(`background.rs` uses `proc_listchildpids`). Rust 394 + 1, fmt, clippy
(exit 0); fresh review PASS
(no blocker or major).

**Release review of `main` (October 22–26; `9db81d7`..`062d345`):** six
fresh readers reviewed `c234018`, one area each (runtime lifecycle, data
safety, the app, security boundaries, the map's robustness, the release
artifact and docs), blockers and majors only. No blocker; twelve majors
(three the same finding), one of them wrong (`git-lfs` is found from the
Finder: the app adds Homebrew's, `/usr/local` and MacPorts' folders to the
runtime's PATH). Fixed:
- workspace creation ran the repository's hooks and fsmonitor command (an
  agent can leave one in the shared `.git`): now off, filters still on;
- a task's end stalled every other task's terminal for up to 2 s (the
  control loop waited for the supervisor, whose exit joins a Git status
  sample): ended supervisors are reaped on a thread, their late messages
  ignored by generation, and shutdown joins the reapers;
- after a power loss the retained-WAL check refused an intact database
  whose index was stale: without an index it now ends the WAL where
  SQLite does;
- a map run past the 120 s deadline was rerun at full cost every few
  minutes forever: repeated failures double the wait, up to two hours;
- a runtime that died on its own could end Atlas with SIGPIPE;
- agent-name saves fsync'ed on the main thread;
- Remove Project checked each finished workspace with no feedback: a
  sheet with Skip;
- the two nested executables were signed without `--timestamp`
  (notarization needs it);
- docs: "in-app guide", the install page's RC1-era opening, versions.
The fix review found a blocker (Skip could resume a continuation twice and
end Atlas) and a major (a Resume right after Stop got the old supervisor's
late disconnect and failed); the regression found a third (shutdown no
longer waited for reaped supervisors). All repaired and confirmed.
Recorded under Known limits, not fixed: an interrupted cleanup's dead end,
a filter left in a submodule, a timed-out map publishing nothing.
Checks (exit 0): notices, SwiftTerm vendoring, Markdown links (66 files),
`git diff --check`, `cargo audit` (194 crates, no advisory); full
regression of `c234018` (2413 s); on the fixes: fmt, clippy, Rust 394 + 1,
every `verify.sh` step through `test_operation_lock` on `c5e455d`, then
the runtime suite (70) and every step from `test_workspace_ownership` on
`79b9e02` (1982 s, Core 314, Terminal 37), architecture refresh 8 on
`062d345`, Debug build. Each new test fails on the build before its fix.
Logs: `build/ReleaseReview/` (the `c234018` regression and audit in the
main checkout, the rest in `build/FromWorktrees/atlas-rg6/ReleaseReview/`). Models: Claude Fable 5.1, then
Claude Opus 5.5 (xhigh) from `508098e`.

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
  `f93cdd1` (tag `v0.2.0`, on ISO's `main` since October 29) with default features off; the vendored copy is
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
- **Backlog fixes (October 16, evening),** each with one fresh review:
  - the flaky Terminal test: the host's first PTY resize, sent 50 ms after
    layout, met the exit before the control under test; the test now waits
    for it (12/12 alone, suite 36/36 three times; `5c04f3f`);
  - a task's Changes stop offering "Free This Workspace…" once Workspace
    Cleanup removed it, this launch or earlier (`1c387f8`; visual check
    pending);
  - the map skips the watcher's copy of a hook edit (within 2 s), so the
    token no longer jumps back to an edited file after a read; a Codex task
    whose hooks never reported ("connecting") looks busy while it writes
    (`62b3cf9`);
  - workspace writes: when one path (a submodule folder that isn't checked
    out, a symlinked folder) makes Git refuse a batch, up to 16 paths are
    asked again one by one, so the rest of the batch counts; each rate-cap
    burst reports its own gap (`67564c6`; two review majors repaired and
    confirmed: reading `.gitmodules` was wrong, and a deadline cut-off
    answered a real file as ignored);
  - the cleanup preview test waits for the runtime's 30 s preview deadline
    (29/29 three times; `c3c8c69`).

**Documentation audit (October 16):** corrected stale ISO vendoring and test
coverage wording, the ISO plan, RC1 status, map controls/reading limits/Tasks
list, and cleanup acceptance instructions. Local Markdown links and
`git diff --check` pass (exit 0). Documentation only; no build or runtime
checks rerun. Manual acceptance remains pending. Documentation commit
`1596edf` was pushed to `origin/main` at the user's request; no release was
published.

**Atlas is now Noon (October 27; `cc926c0`, `eb2b11a`):** at the user's
request the product is named Noon everywhere a user sees it (Noon.app,
menus, alerts, task-service messages, Help bundled as `NOON_HELP.md`, the
map and install guides, the license, the notices); "Atlas" stays the
codebase name. Kept so data and integrations carry over: bundle id
`dev.thenoonlight.atlas`, module `Atlas`, `atlas-runtime`/`atlas-layout`,
`atlas/<id>` branches, the worktree lock reason, the `Atlas-Session`/
`Atlas-Source` merge trailers; saved errors starting "Atlas " still count.
Review: two majors ("tha Noon" from the phrase fix; the scheme still named
Atlas.app) repaired and confirmed. Full regression on `eb2b11a`: exit 0,
2621 s (`build/FromWorktrees/atlas-rg6/RenameNoon/`). One `cargo test` run of five
had one failure, the known occasional unnamed one.

**Release candidate 9, notarized** (`build/RC9`, October 27; RC8 is
superseded): Noon.app built from `eb2b11a`, Developer ID,
all three executables timestamped with the hardened runtime, help
identical, ZIP extracts identical, data from nine older runtimes (RC8 back
to pre-SM12) opens intact, embedded checks pass; notarized (Accepted),
stapled, Gatekeeper "Notarized Developer ID" on the extracted copy. Final
`build/RC9/final/Noon.zip`, SHA-256
`ae1be8e8bedc7dc2825b9d96c6d679debdd1f7812aec8f4138f400a9a3fee79b`.
RC10 replaced it before publication (Next). thenoonlight.com is Noon's
page (`/atlas` redirects there; the site's other projects were taken down
at the user's request, tag `archive/before-noon` keeps them; the user's
uncommitted `universe/` work stays untracked on disk).

**LF2, Workspace Cleanup with Git LFS (October 21; `9879ca8`):** a
workspace in a Git LFS repository could never be freed (any filter
attribute refused it). Now only filters other than `lfs` are refused; an
LFS file must match its index blob, or hold exactly its pointer's content
(size and SHA-256, never running Git LFS) with an identical copy in the
repository's `lfs/objects`; else `workspace_dirty`, `lfs_content_missing`
or `lfs_checking` (hashing stops 5 s before the deadline and continues next
check). The app explains both new reasons. Rust 394 + 1, clippy, cleanup
preview 30, commit 9, full 15, deletion boundary 4, runtime 67, git
activity 21, integration 41, Core 313, Debug build (exit 0); review PASS
(`build/FromWorktrees/atlas-rg6/LF2/`). Hands-on check with real Git LFS pending
(checklist "Cleanup with Git LFS").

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

**Release review (October 18):** a code review of the app for its first
users (install, first task, a long prompt, a problem report, an upgrade,
removal) found the gaps ticketed under **Release gaps** below.

**RG2, long instructions (October 18; `efb2c42`, `2069ccb`):** a task's
instructions reach 32 KiB; past that the composer and New Task say so and
keep the text. Rows, headers and alerts show the first line; so does the
merge commit. The supervisor's specification frame is 1 MiB, the snapshot
sends at most 4 KiB of instructions and no launched drafts, and the records
Workspace Cleanup and incomplete annotations copy a session into grew to
fit (the review's one major, repaired and confirmed). New
`test_task_instructions.py`, Core 290, workspace suites, Debug build; review
PASS (`build/RG2/`). Visual check pending (checklist "Long instructions").

**RG3, a log file (October 18; `f141b08`, `bb2027c`):** the app keeps
the runtime's stderr, stamped, in `<data>/Logs/runtime.log` (4 MiB, one
previous copy); the runtime logs each task's start, resume, end, failure and
lost supervisor, never instructions or output; Help → Reveal Logs and
"Reporting a problem" (log and crash reports). The review's major (log lines
panicked on a closed stderr when the app vanished) is fixed with a
never-panicking `diag!`; confirmed. New `test_runtime_log.py`, Core 296,
full regression on `f141b08` (exit 0, 2280 s), Debug build; review PASS
(`build/RG3/`). Reveal Logs needs a hands-on check.

**RG4, Help (October 18; `3f63160`, `2fd6a30`):** Help, the Tasks
welcome and the user guide say what a task's workspace holds (a fresh
checkout of the current commit, without uncommitted edits or ignored
files), how Git filters behave, and that updates come from whoever gave you
Atlas; About has a copyright. The fact check's major (Changes and Merge do
work with Git filters) is corrected and confirmed, and RG5 re-scoped. Links,
`git diff --check`, Debug build. Visual check pending (checklist: About,
Help menu, Tasks welcome).

**Three-agent hang investigation (October 18; continued October 19):**
macOS reported Atlas PID 53333 unresponsive at 23:36:47.797 PDT (last reply
2 s earlier); Xcode killed it at 23:38:01.222. The runtime kept recording
all three agents' activity during the freeze, then stopped them within one
second of the app's death. The user was typing in an agent terminal.
**The blocked function and cause are still unconfirmed; no fix is claimed.**
- The 114 SwiftUI publication warnings were at 23:30:35/44, six minutes
  earlier. Rebuilding launch-time source `9d03166` maps their app offsets
  to the sidebar tab picker's `setNavigatorTab` / `persistPresentation`.
  The rebuilt UUID differs; two separately named original entry offsets
  match, but this is reconstructed symbol evidence, not an original dSYM.
  The warnings are a separate lead, not proof of the terminal freeze.
- Five-task streaming/input and bounded-output tests PASS (exit 0, 18.2 s,
  unchanged source/conditions reused). Replayed 1.25 MiB of retained
  pre-resume terminal bytes in 12 parser and 6 off-screen view/input cases:
  PASS (exit 0), worst chunk 4.5 ms; this omits the original full window,
  event timing and earlier trimmed output. Private Debug rebuild of the
  old source PASS (exit 0). No GUI automation or screenshots.
- WindowServer logged 279 synchronization timeouts in the freeze's minute;
  the context cannot be reliably attributed to Atlas. Neither these nor
  the post-restart memory sample establish the cause. The original hang
  was not sampled; tailspin was disabled. No recent Atlas crash report.
- Exact restarted-image symbols (`2A3A5341…`, binary plus dSYM) are saved
  under `build/HangInvestigation/current-symbols/`. A read-only watcher
  (PID 53227, Atlas PID 6392) started October 19 at 00:16:56 PDT for at
  most one hour; it runs `/usr/bin/sample` on a new macOS hang notification,
  then exits, and also exits if this Atlas process ends. It never signals
  Atlas. `watcher.json`, `watch-long.log`, trigger checks and all evidence
  are under `build/HangInvestigation/`. The first 5 min watch saw no hang.
No product code changed, no production launch or session interruption.
Investigation untagged; active model/effort unknown.

**Running in background (October 18):** a turn that ends while a command
the agent started still runs (a background test run, a build, a dev server)
showed "Response finished" with a notification. It now shows "Running in
background" (new provider state `background`: busy, no attention), and
"Response finished" comes once the commands end; a command holds only the
reply that left it running (a dev server holds no later reply). Claude:
Stop's `background_tasks` shells and monitors, sent as a count. Codex: the
supervisor reads the agent's process tree (`background.rs`; a child of the
agent's process group in a session of its own, older than 1 s). Rust 386 +
1, clippy, runtime suite 60, Codex suite 18 (1 skip), real Codex 0.162.1
end to end (`check_codex_hooks_installed.py` step 5), Core 297, Debug build;
review: one major (a dev server held every later reply) repaired and
confirmed (`build/BackgroundCommands/`). Visual check pending (checklist
"Commands left running").

**RG6, workspaces out of Time Machine (October 19; `3907d38`):** after
each runtime handshake the app marks `workspaces`, `architecture-v1`,
`architecture-geometry-v1` and `graph-cache-v1` excluded from backups
(`DataFolderBackup`), creating a missing one 0700, never the data folder,
never through a link; the database and records stay in backups. Help, the
user guide and DEVELOPMENT say so, including that a workspace's
uncommitted changes aren't backed up. New `DataFolderBackupTests` (also
with `ATLAS_TEST_TMPDIR` in a backed-up folder: `tmutil` reports the four
[Excluded], the data folder [Included]), Core 299 (15 skipped), Debug
build; review PASS (`build/FromWorktrees/atlas-rg6/RG6/`). Pending:
`tmutil isexcluded` on the real data folder's four folders once the user
runs this build from Play (it was [Included], 28 GB).

**Map review of Atlas's own repository (October 19; MR1, MR2):** the
user imported Atlas into Atlas and saw the "atlas · repository" card hold a
copy of the whole map. Analyzing this checkout with the release runtime and
projecting the scenes with `AtlasCore` confirmed two defects. MR1: the card
previewed its five leftover folders but opened into 15 cards, every
parentless package and target drawn beside it again, because the
repository's inside was "everything with no scene parent" while its card
held only what no other card shows. Now the repository's inside is what its
card holds (`insideMembers` in `ArchitectureProjection.swift`; the
everything rule stays as `heldByRepository` for the card's members and for
a repository with no card), systems a member relates to are boundary ports,
and the inspector's Contains matches. MR2: an "architecture" application
card was a false Docker image: `is_dockerfile` took any `dockerfile.<ext>`,
so `Runtime/src/architecture/dockerfile.rs` was parsed and its `from = …`
assignment became `FROM =` (present since SM25). A Dockerfile variant with a
source or text extension is no longer one, a FROM base must look like an
image reference, and the `atlas-current` oracle forbids the entity. On this
checkout the overview now has 10 cards and the repository opens on its five
folders. Checks: Core 298 (exit 0), Rust 389 + 1 and clippy (exit 0),
rustfmt, oracles 19 passed with `atlas-current` against a clone of
`02c4af4` (exit 0), citation check (exit 0), drawn-homes gate 15 of 15 at
100% (exit 0), runtime worker 9 and protocol 7 suites (exit 0), Debug build (exit 0), `git diff --check`;
logs under `build/MapReview/`. Review (`557cc7c`): one major, a loose
folder drawn beside the card still counted inside the repository group,
so a connection from the card to it vanished when the card was opened;
repaired in `9333c9e` (such a folder is a port too; Core 299, gate, Debug
build, exit 0), confirmed; PASS. Visual check pending
(checklist "Loose folders and the repository's card"). Model: Claude Fable
5.1 (untagged work).

**RG5, Changes names a Git filter (October 19; `c7a3cc5`):** when a listed
tracked file uses a configured clean/process filter, `session.changes`
reports `content_filter` and Changes says "This repository uses a Git
filter such as Git LFS. Atlas reads files without it, so filtered files can
show as changed when they aren't." Only listed files are checked (no
`ls-files` of the whole repository per refresh); untracked files aren't.
Carried over, at the user's request, from the interrupted Atlas task in
workspace `ce8dcbb0` (left untouched). Rust 386 + 1, clippy, runtime suite
60, Core 300, Debug build; review PASS (`build/FromWorktrees/atlas-rg6/RG5/`).
Visual check pending (checklist "Git filter note").

**LF1, Changes checks Git LFS files (October 19; `32bbf3e` + review
notes):** an LFS file whose working-tree content matches its pointer's
size and SHA-256 is no longer listed (it was, whenever Git's stat cache was
stale, because Atlas reads with filters off); a committed or staged LFS
change shows its pointer diff. Never runs Git LFS or writes the index;
digests cached per file stamp, 2 s of hashing per refresh, resumed next
time. Rust 392 + 1, runtime 61, git activity 21, integration 41, cleanup
preview 29, Core 302, Debug build (exit 0); the new runtime test fails on
the previous runtime; review PASS, two minor notes fixed (no legacy
pointers; the user guide's wording). Hands-on check with real Git LFS
pending (checklist "Git LFS files").

**RG1, agents get the login shell's environment (October 19; `5e451b0`, `922f70b`):** at start
the runtime runs the account's shell once, interactive and login (`-i -l
-c`, as Terminal and VS Code), in a session of its own with a 5 s
deadline, and reads `env -0` between random marks; sessions get it over the
runtime's own environment (PATH: the shell's first, then Atlas's folders),
Atlas's variables still win, and `tools.check` and the Codex probes search
and run with it. A hanging, failing or csh/tcsh shell keeps the old
environment and logs why. New `login_env.rs` (unit test), runtime tests with
a private HOME (profile and rc variables and PATH reach a session from a
Finder-like environment, a fake `claude` only on the profile's PATH is
found, a hung profile falls back within the deadline with its shell ended,
a failing one at once); three Codex discovery tests now put their fake
`codex` first through a private `.zprofile` (one of them had silently
started testing the real Codex). Review: two majors with one cause (a
probe waited for the shell inside its own deadline, and any process could
start the shell: supervisors re-ran it per Claude task and could drop the
batch hook; the first agent check could say the Command Line Tools were
missing): only `serve` reads the shell, probes never wait, the checks wait
before their deadlines; repair confirmed. Rust 394 + 1, runtime 64, Codex
18 (1 skip), git activity 21, Terminal 36, Core 302, Debug build (exit 0).
Hands-on check from the Finder with the user's own profile pending.

## The map sprint (November 5–6)

Maps of other people's repositories, MS0–MS11, executed and reviewed by
Opus 5.5 at medium effort (the user's override). The user's decisions
(November 6): both the data and the picture, data first; likely connections
allowed, drawn dashed (later lighter) and counted apart, ambiguous names
counted, not guessed; Swift, Rust, Python scripts, TypeScript monorepos and
Go (Java and Kotlin after); the whole map as the default view with the cards
as the Structure lens; CG5 out; communities required; one hands-on at the
end, on this repository and excalidraw. The ticket file (`docs/MAP_SPRINT.md`,
removed at the close) is in history: `git log --diff-filter=D -1 --
docs/MAP_SPRINT.md`.

The baseline (November 6, `build/Density/`, Debug runtime at `1d86f9d`):

| repository | files | edges | unresolved | pairs | files with an edge, by language |
| --- | --- | --- | --- | --- | --- |
| atlas (this repository) | 841 | 3 | 663 | 0 | Swift 3/274 · Rust 0/114 · Python 0/78 |
| excalidraw | 1,315 | 3,120 | 1,369 | 291 | TypeScript 460/684 |
| calcom | 7,702 | 369 | 24,084 | 86 | TypeScript 261/5,026 |
| full-stack-fastapi-template | 252 | 371 | 313 | 66 | TypeScript 84/109 · Python 23/43 |
| microservices-demo | 364 | 0 | 91 | 0 | Go 0/29 · Python 0/13 · C# 0/9 |
| ripgrep | 237 | 0 | 0 | 0 | Rust 0/110 |

The result (November 6, `build/Density/MS11/`, `MS11-atlas/`): atlas 1,912
edges (114 exact), ripgrep 266 (78), excalidraw 3,414 (3,120), cal.com
6,789 (469), kubernetes 131,059 (0), Online Boutique 35 (0); the table is
in the worktable's State. The tickets as the worktable recorded them:

- **MS1 (the map sprint, November 6):** Swift references on the code graph,
  exact or likely (`swift_index::Analyzer::for_codegraph`; exact edges are
  the strict rules' by a tested invariant; publications byte-identical over
  the 56 oracle dumps). This repository: Swift 236 of 274 files connected
  (3 before), 1,182 edges (3 exact, as before), 27 connected system pairs
  (0). One fresh Opus review: two majors (exactness leaks) repaired and
  confirmed. Model: Opus 5.5 medium (the sprint's override).
- **MS2 (the map sprint):** Rust modules and crate paths on the code graph:
  the strict analyzer (exact) beside `rust_loose` (a crate's module tree
  through any manifest; `mod`, `use` trees and qualified paths; a plain
  `mod x;` exact, the rest likely). This repository: Rust 99 of 114 files
  (0 before), 1,773 edges with MS1, 48 connected system pairs; ripgrep 76
  of 110 (0), 23 pairs. Publications byte-identical. One fresh Opus
  review: two majors (squared counts, a crates × files scan) repaired and
  confirmed. Left as minors: `#[path]` inside an inline module, a file
  reached from two roots, a deadline-cut manifest loop isn't said.
- **SK2a (MS0):** overlays under load: small deltas ahead of relists, the
  Git status sampler paced by its cost and cancellable on stop, commits and
  failed listings relisted at the task's pace, the watcher's lost events
  relisted. Stress soak (100,000 × 8, `build/Soak/sk2a-stress/`, beside the
  map work's builds): markers seen p50 25 s, p95 55 s (33 s and 58 s on
  `main`), 813 not seen within 60 s (1,664); still failing, not required for
  v1. Realistic soak (`build/Soak/sk2a-realistic/`): overlay p95 4.2 s
  (4.4–4.5 s), memory flat, no restarts; failed only on SK2c's two ghost
  markers. One fresh review: three majors repaired and confirmed.
- **MS3 (the map sprint):** Python scripts on the code graph: a script's
  neighbour module (only for "not found", only in a folder without a
  regular `__init__.py`, never a built-in name), nested imports and
  `sys.path` files' imports, all likely, in a second pass with budgets of
  their own; exact edges are the strict rules'. This repository: Python 66
  of 78 files (0 before), 1,905 edges in all. One fresh Opus review: two
  majors (shared budgets, the fallback inside packages) repaired and
  confirmed.
- **SK2c:** a file deleted or renamed away leaves its task's overlay: the
  watcher reports a removal (only of a path it reported written, outside
  the writes' rate cap) to the code graph's deltas, never to the journal.
  **The release gate passes** (`build/Soak/sk2c-realistic-2/`: no failures
  or errors, overlay p95 4.3 s, no timeouts). One fresh review: one major
  (atomic saves' temporary files) repaired and confirmed.
- **MS4 (the map sprint):** TypeScript monorepos on the code graph: the
  map's resolver first (exact), then a permissive one with its own budget
  for what failed (a workspace member by package name, a `tsconfig` that
  extends a workspace package's: likely); each workspace's members found
  once. Cal.com 369 → 6,789 edges, 2,469 of 5,026 TypeScript files, 1,685
  connected pairs (86), its code graph faster (65 s, 72 s before);
  excalidraw 3,120 → 3,414. Publications byte-identical. One fresh Opus
  review: two majors (a loose configuration's exact edges; overlays missing
  an extended configuration) repaired and confirmed.
- **MS5 (the map sprint, GO1):** Go on real repositories: each `go.mod`/
  `go.work` parse keeps the strict verdict and a lenient one; the code
  graph also searches modules and workspaces only the lenient one accepts
  and modules a local `replace` names (likely); `vendor/` never read.
  Kubernetes 0 → 131,059 Go file edges, 10,659 connected pairs, Go 5,336
  of 17,904 files (61 % of those not vendored, tests or build-constrained),
  indexer peak 221 MiB; Online Boutique every local Go import. One fresh
  Opus review: one major (a loose workspace member's exact edges) repaired
  and confirmed.
- **MS6 (the map sprint):** connections at every zoom of the whole map:
  `project.map.edge_summary` (owner pairs by confidence, totals, unresolved
  by language; on demand, cal.com 25 ms) and the app's bundles between
  frames (the 100 heaviest, straight lines, width by connections, lighter
  when mostly likely, bright for the selected frame) with a legend. Render
  probe at fit with bundles: 4.5 ms (10,000 files), 8.1 ms (100,000, a
  warning at the 8 ms budget). One fresh Opus review, confirmed with minors.
  The look is the user's (the sprint's hands-on).
- **MS7 (the map sprint):** connected systems sit together on the whole
  map and stay put: the layout packs groups and frames in a connected order
  (weights from the edge summary), keeps the last order while it is at
  least 90 % as good, and keeps it too while a new file set waits for its
  summary; 1,990 nodes in about 30 ms. No layout-input schema change (the
  ticket's `SceneEdge.weight`): weights go beside the input; the order lives
  in memory, so a relaunch starts from the fresh, deterministic order. One
  fresh Opus review: one major (a double jump after each re-map) repaired
  and confirmed.
- **MS8 (the map sprint):** the whole map is the map: a project opens on it
  (at fit: the first default drops the card overview's saved camera and
  re-arms the canvas's fit, and the all-projects camera too), unless the
  user chose the structure for it; the grid button's choice is remembered
  per project (`atlas.mapLevel.v1`). Whole-map reads run only for projects
  on the canvas. One fresh Opus review: two majors (no fit; every project
  reading at launch), the fit repaired twice, all confirmed.
- **MS10 (the map sprint):** communities on the whole map: a palette
  button (whole map only, remembered per project) tints each system by its
  community (Louvain over the code graph's owner pairs,
  `project.map.communities`, capability `map_communities_v1`; cal.com
  29 ms, 23 communities; kubernetes 442 ms, 9), and the header names the
  largest with their most imported files. One fresh Opus review: one major
  (a failed read ended the lens) repaired and confirmed.
- **EM0 (November 6):** `scripts/measure_codegraph_density.py` measures how
  much of a repository the code graph connects, through a private runtime
  (`build/Density/`: this repository 3 resolved file edges in 840 files;
  excalidraw 3,120; ripgrep 0). Measurement tooling, no gate runs it, no
  review.

## The map platform plan's Phase 0 (November 3–4)

**The map platform plan (the user's request, approved November 3):**
`~/.claude/plans/create-a-plan-to-fizzy-ocean.md`. A review of map building
on import, the vision (the control room for agents; a graphify-like code
graph beneath the systems cards, queried by agents, evidence-only and
deterministic), and tickets: Phase 0 launch hardening (P0.1–P0.18), Phase 1
platform (crate split, adapter registry, schema v2, `noon-map` CLI, corpus
CI), Phase 2 the code graph (CG0–CG11), Phase 3 ecosystem breadth, Phase 4
the control room. Waiting on the user: the stack order, moving the Sparkle
key out of the tree (P0.1), the runtime size budget before grammar waves, the
MCP trust-prompt spike. Done:
- **SF1 (P0.2 + P0.3), structure first** (`8d7db54`, `81a9ebd`): the job reader drains
  stderr on its own thread and reads status lines as they arrive; the
  structure tier is published when its line verifies and the repository is
  unchanged, while the full tier is mapped (`tier_running` turns `full`, and
  activity statuses carry it so the app reads the map). The default tier is
  now the newest full tier, else the structure tier (`Jobs::current`,
  `ArchitectureRead.preferred`), so a first map shows folders and packages
  at once and a refresh keeps the previous full map until the new one. A
  failed or timed-out run removes only its staging files (the reader no
  longer deletes anything; a stale report removes staging files only); a
  first map whose connections failed says "Mapping connections took too
  long. Showing folders and packages." with Retry; pruning keeps the newest
  full tier too. Checks (exit 0): Rust 450 + 1, fmt, clippy; new worker
  tests (structure before full, a timeout keeps it, a refresh shows the
  previous full map), each failing on `main` with only the delay hook added;
  worker 13, protocol 8, refresh 8, determinism 4, oracles, coverage gate,
  files 15, runtime 72; Core 447 (two new); inspection coordinator and map
  harnesses; Debug build. Review: one major (a worker that died after the
  structure tier counted as a success, so a refresh showed the older full map
  as complete with no Retry and no backoff): such a run now fails
  (`worker_failed`, `Outcome::FullFailed`) and keeps its structure tier; the
  reviewer's probe reports `failed` and the previous full map; Rust 450 + 1,
  map suites, runtime 72, Debug build rerun (exit 0); repair confirmed PASS
  (first map shows `connectionsFailed`, a failed early promotion still
  promotes from the staging name, no successful run reads as failed).
  Visual check pending (checklist rows come with P0.8's status line). Logs
  `build/SF1/`.
- **P0.4, truthful partial maps** (`b2e25ec`): any adapter's
  `analysis_budget` note now makes the map "Partial map" (the structure
  adapter's sentences lead, other limits are counted: "Also N other
  limits."); a size fallback notes every adapter of each layer it leaves out
  (before, only the three import adapters, FastAPI and Compose), in
  status-line sentences ("Imports aren't shown because the map would be too
  large (…)."; `layered` in `worker.rs`); the structure coverage names the
  languages that are at least a tenth of the code (3+ files, peripheral code
  not counted) but whose connections aren't drawn, in a
  `connections_unmapped` note ("Connections between files in Go aren't
  mapped yet; the map shows their folders and packages."), shown by the new
  informational `connectionsUnmapped` state with Map coverage (ⓘ) visible;
  `structure` version 6 (one re-map per project). Fixtures `unmapped-go` and
  `adapter-budget` (`scripts/architecture_status_fixtures.py`). Checks
  (exit 0): Rust 452 + 1 (census and fallback tests), fmt, clippy; worker
  13, protocol 8, refresh 8, determinism 4, oracles, coverage gate (17
  fixtures at 100 %), files 15, runtime 72; Core 447; map, projection and
  inspection-coordinator harnesses (the coordinator's known flake once, then
  twice clean); projection fixtures; Debug build. Minor, not fixed: the
  drawn-homes checks sample owned paths without a file list, so a
  repository whose root holds only a package's manifest counts the
  repository's own `""` path as homeless (the fixtures carry a README).
  Review: two majors, repaired: plain `.h` headers were counted as C (a
  Swift app's umbrella headers read "C isn't mapped"; wikipedia-ios named C
  first); they're no longer counted. The import adapters' own budget cuts
  (cal.com: about a quarter of its JS/TS imports not drawn) read as
  complete: a deterministic budget now adds an `analysis_budget` sentence
  ("Some web imports aren't shown…"; `web_imports`, `python_imports`,
  `swift_references` version 2). The confirmation found that rule too broad
  (a JSON-filled scan budget made Kubernetes partial, a vendored minified
  bundle wagtail): only a cut of the project's own source in the adapter's
  languages, or a cut without a file (or whose record an overflowing
  recorder lost) count now; `swift_scope_budget` (work or time) left the
  list. A third pass dropped an "any overflow counts" term that made a
  repository with over 4,096 recorded files partial from a vendored cut and
  could vary by machine; confirmed PASS on the corpus and eight probes
  (cal.com partial for its own cut TypeScript, Kubernetes "Go isn't
  mapped", wagtail and the vendored, JSON and header probes complete). Visual
  check pending (checklist rows for the status lines). Known limit until
  EN3: their time-based
  limits (`*_time_budget`, the resolution budgets that mix time with
  operation counts) leave their own note but don't make the map partial,
  since they vary with the machine. Minor: committed CocoaPods `Pods/` isn't
  peripheral, so its sources count in the census. Repair checks (exit 0):
  Rust 453 + 1 (headers case; deterministic import limits only), fmt,
  clippy, map suites, coverage gate, runtime 72, Core 447, map and
  projection harnesses, Debug build. The inspection-coordinator harness
  failed twice in the full chain, right after the runtime suite, on "membership
  limit was hidden" (legacy graph memberships, untouched here; the case
  waits only three ticks, `settle`), and passed three times out of three
  alone on this branch and on `main`: a load-dependent flake, recorded;
  under ten busy loops `main` itself fails it (1 of 3). Second repair's
  checks (exit 0, `build/P04/repair2/`): Rust 453 + 1, map suites, coverage
  gate, Core 447, harnesses, Debug build; the runtime suite's Claude hook
  case (`test_claude_activity_paths_privacy_concurrency_and_live_terminal_continuity`,
  a 5 s wait for the fixture's acknowledgement; hooks untouched here) failed
  once under the chain's load and passed alone twice: a second load flake,
  recorded. Logs `build/P04/`.
- **P0.5, an analyzer's crash costs only its part** (`c3a0ba6`,
  `2cbeba9`): every adapter call in both tiers runs under
  `catch_unwind` (`caught`/`guarded` in `worker.rs`), and so does each of
  the structure adapter's own steps (folder groups, language census,
  placing folders in packages, file counts); a panic leaves that part out
  with an `adapter_failed` note, which the app reads as "Partial map"
  (`partialCodes`). The worker's panic hook prints only the place, and the
  runtime logs a finished worker's stderr. Debug hook
  `ATLAS_ARCHITECTURE_WORKER_HOOK=panic:<id>`; fixture `adapter-failed`.
  The map measurements, oracle runs and determinism suite fail on an
  `adapter_failed` note unless the hook is set. Review: two majors (the
  structure adapter's own steps unguarded; the gates passing a caught
  panic) repaired, confirmed PASS (real panics in `source_groups` and
  `count_files`; 17 fixtures × 25 hook ids, all valid and deterministic;
  publications byte-identical to `main` without a panic). Minors: a
  Compose panic shows its Dockerfiles as standalone images; one package
  panic drops all five package adapters. Checks (exit 0): Rust 454 + 1,
  worker 14, determinism, map suites, runtime 72, Core 447, Debug build.
  Logs `build/P05/`.
- **P0.6, an unreadable map is said once** (`77b8d4c`): a
  publication that fails the app's decoder or validation was downloaded
  again on every poll (up to 64 MiB every 1.5 s) and shown as a generic
  system error, and the throw hid the job's state. The runtime already
  re-validates stored publications on restore, so the case is a damaged map
  or an app/runtime mismatch (a bug), not an older app reading a newer map.
  Now `ArchitectureSnapshots.load` fetches a publication once and remembers
  an `ArchitectureError` by publication ID (transport errors still retry);
  the coordinator reports it from `failure` beside the current job state and
  publishes only when the error changes; `ArchitectureError` reads "Noon
  can't read this project's map (code: detail)", which `AtlasIssue` turns
  into "Noon can't read the map its task service made. If this keeps
  happening, update Noon, or send its log (Help → Reveal Logs)."; the
  detail goes to `runtime.log` once (`RuntimeClient.noteDiagnostic`).
  Checks (exit 0): Core 448, inspection coordinator (new case fails with
  the old publish condition), seven other app harnesses, Debug build.
  Review PASS (publication IDs hash every record, so a remembered failure
  can't hide a readable map; runtime errors stay `RuntimeFailure` and
  retry). Minors: Retry stays offered but changes nothing while the content
  is the same, and the error outranks "Updating…" during it; other
  `ArchitectureError`s (children, evidence, files) say "send its log" but
  log nothing; no fallback to a readable structure tier on a fresh launch.
  Logs `build/P06/`.
- **P0.7, OS and editor clutter skipped** (`e505157`, `d9673dc`): a fixed
  list (`inventory::is_clutter`: `.DS_Store`, `Icon\r`, `._*`, volume
  system folders, Xcode's `UserInterfaceState.xcuserstate`, Vim, Emacs,
  JetBrains and Kate swap and backup files) is never listed, tracked or
  not, and neither the map's watcher nor the task workspace watcher counts
  it. `structure` version 7 (one re-map per project); the input
  fingerprint names the rule. Review: one major (Xcode replaces its window
  state through Foundation's atomic-save temporary,
  `UserInterfaceState.xcuserstate.sb-<hex>-<6>`, which still started runs
  and journaled edits: 3 s of saves took a map from generation 1 to 7):
  such a temporary of a clutter name is clutter too; new suite cases for a
  capture with clutter written mid-read and the task watcher. Repair
  confirmed PASS (3 s of atomic saves start no run; a source save still
  does; 1,200 Foundation temporaries of seven save kinds match the rule).
  Checks (exit 0): Rust 458 + 1, map suites (determinism 5: committed
  `.DS_Store` and untracked clutter publish the clean repository's maps;
  fails on the old runtime), runtime 72, workspace watch, git activity,
  Core 448, harnesses, Debug build. Logs `build/P07/`.
- **P0.8, map progress and Cancel** (`cf6357b`, `cb721e4`, `1a8a437`):
  `project.architecture.cancel` (`architecture_cancel_v1`) stops or
  dequeues a run, keeps the maps, removes its staging files, ends `idle` /
  `cancelled` and holds hints and reconciliation until the next refresh.
  The worker prints progress lines (`architecture::progress`: listing,
  reading with counts, structure, connections); the job and the activity
  statuses carry `elapsed_ms`, `progress` and a waiting project's `ahead`;
  the app re-reads a map only on the job's fields (`readKey`), shows
  progress from its own `ArchitectureProgressModel` (only the status line
  observes it) and Cancel; `.cancelled` offers Map Again. Review: two
  majors (a task ending sent the app's refresh, which cleared Cancel and
  mapped again; a cancelled first map said "Showing the previous map" over
  its structure tier) repaired: the app's own refreshes are `automatic` and
  leave a cancelled map alone, and `.cancelled(showing:)` names the tier.
  The confirmation found the repair's own major (a cancelled project
  removed and added again stayed unmapped: removal kept the cancel):
  removal forgets it; confirmed PASS (the real coordinator against a real
  runtime: a task ending leaves a cancelled map alone; a 40-round
  refresh/cancel race leaves no staging or temporary file). Checks (exit
  0): Rust 459 + 1, refresh 12, worker 14, map suites, runtime 72, Core
  449, app harnesses, Debug build; the coordinator harness's known load
  flake once, 3/3 alone. Minors: `ahead` undercounts for ≤ 250 ms after a
  `repository_changing` completion; progress adds a little to activity
  pages (one running project). Visual check pending (checklist "Map
  progress and Cancel (P0.8)"). Logs `build/P08/`.
- **P0.9, map-run records and Save Diagnostics** (`5daf384`, `93c2d10`):
  each run's end is recorded (`runs.jsonl`, newest 50:
  outcome, reason, clipped detail with `~` for the home folder, tiers,
  duration, peak memory) and served by `project.architecture.runs`
  (`architecture_runs_v1`). Help → Save Diagnostics… writes a zip
  (`DiagnosticsBundle`, `ditto`): manifest, versions, the log, its
  previous copy and freeze samples, and per project the job, runs and
  coverage; maps (each publication file as the runtime verified it) only
  when the user ticks the box. Never file contents, instructions, output,
  transcripts or session records. Decision: maps are opt-in (they name
  every folder and file), not always included as the plan listed. Review:
  one major (unticked, coverage notes still named files the map couldn't
  read, against the checkbox's promise): without the map, coverage is a
  summary (analyzers, statuses, counts, note codes), and the alert and
  Help say error messages in the log and runs can name a file involved;
  `job.json` redacted too; details lose control characters and the
  history's read cap is 256 KiB; the runs fetch waits 3 s per project.
  Repair confirmed PASS (an unticked zip from a real publication holds no
  repository name, base64 included; note codes can't carry names). Checks
  (exit 0): Rust 460 + 1, refresh 12, map suites, runtime 72, runtime log,
  Core 450, app harnesses, Debug build. Minors: runs aren't recorded for a
  run ended by removing its project or by shutdown; `job.json`'s
  `app_error` is an error message too (redacted). Hands-on pending
  (checklist "Save Diagnostics (P0.9)"). Logs `build/P09/`.
- **P0.10, the fast gate** (`a9212ce`, `35cb4ec`): `verify.sh` runs in
  tiers (`fast`, `runtime`, `app`, `full`, the default); `full` is the
  same 80 steps in the same order (compared line by line). The hosted
  workflow `.github/workflows/fast.yml` runs `verify.sh fast` on every
  push and pull request (macos-15, Rust 1.94.1 as stable is here, 15 min
  limit). Waiting on the user: a push to see it run (the hosted runner has
  Git 2.39.5, so a Rust test that needs Git 2.54 would show there), and
  whether to pin Rust locally with `rust-toolchain.toml` (rustup would
  then download 1.94.1 beside `stable` before the next build, Play's
  included). Review: one blocker (a fresh runner has no crate sources, so
  the notices check's `cargo metadata --offline` failed at step 2): both
  workflows `cargo fetch --locked` first; with an empty `CARGO_HOME` the
  check fails before the fetch and the fast tier passes after it (48 s).
  Repair confirmed PASS (fetch, then the fast tier, with empty `CARGO_HOME`
  and `HOME`: exit 0, 54 s). Minor: a few Rust tests assert 100–200 ms
  limits (`workspace_watch.rs:880`, `login_env.rs:331`,
  `graph_index.rs:941/966`) and may flake on a 3-core runner.
  Logs `build/P10/`.
- **P0.11, release scripts tracked** (`a6df180`, `c4497c5`):
  RC10/RC11's untracked `build/RC*/` scripts are `scripts/release/`
  (`build`, `inspect`, `package`, `upgrade`, `embedded-checks`,
  `candidate`, `notarize`, `verify-run`, `upgrade_probe.py`; `--rc N
  --source DIR [--out DIR] [--app PATH]`, logs in the main checkout's
  `build/RC<N>/`, the version from the built app, identity and notary
  profile from `ATLAS_SIGNING_IDENTITY`, `ATLAS_DEVELOPER_TEAM`,
  `ATLAS_NOTARY_PROFILE`). Checked without building a release:
  `inspect.sh` on a copy of RC11's app and RC11's source reproduces RC11's
  `inspect.txt` byte for byte; `package.sh` reproduces `package.txt` but
  for the new ZIP's date and checksum. Review: two majors (an `--out` that
  couldn't be made a folder left `OUT` empty, so a script ran in the
  caller's folder and removed its `extract/`; a relative `--app` was read
  against `--out`): `common.sh` refuses an unusable `--out` (exit 2) and
  a script outside a checkout, makes `--app` absolute, and the steps that
  need an app refuse a missing one before writing anything. Confirmed
  PASS. Not run (they build, sign, upload or take 45 minutes): `build`,
  `upgrade`, `embedded-checks`, `notarize`, `verify-run`; the next
  candidate runs them.
- **P0.17, the upgrade tests need no untracked binary** (`9ea9f4d`,
  `4bbe453`): `test_runtime.pre_context_runtime` builds
  the runtime of the last commit before SM12 (`24e1a53`, iso-code vendored,
  offline in about 12 s) into `build/upgrade-runtimes/` once, unless
  `ATLAS_PRE_CONTEXT_RUNTIME` (or `ATLAS_PRE_SM13_RUNTIME`) names one;
  a clone without that commit skips. `test_task_context.py` and the
  determinism suite's upgrade case use it; `verify.sh` and the release
  regression no longer point at `build/SM12/`. The determinism upgrade
  case had been skipped in every worktree run (the binary lived only in
  the main checkout); it runs now. Review: one major (a failed build
  showed only `CalledProcessError`, cargo's message lost with its
  temporary folder): it raises with the end of both attempts' output and
  how to skip the build (naming the suite's own variable); confirmed PASS.
  Logs `build/P17/`.
- **P0.14 + P0.15, sparse checkouts and bounded hashing** (`4e84886`,
  `7414778`, `5a06f96`; `structure` version 8, one re-map per project):
  a sparse checkout failed every capture as "a listed path vanished" (its
  skip-worktree files aren't on disk); the listing now tags entries
  (`ls-files --stage -t`), and an `S` one missing from disk is counted in
  the coverage instead (one on disk is mapped), the index digest
  unchanged. A file left over the read budget
  that is large (> 64 KiB) and unused by the map (images, fonts, data) is
  digested by size without being opened. On the 12 corpus clones every
  record is identical to `main`'s worker (evidence digests included); on
  1.2 GB of unused images a run takes 0.13 s instead of 0.97 s. Review:
  one major (a file marked skip-worktree by hand, still on disk, dropped off
  the map): decided by presence on disk; the confirmation's major (files
  outside a large sparse checkout then counted against the 50,000-file
  limit): with sparse checkout on they're counted, never stored; also code in unconnected languages
  is still read (its long lines mark generated code), the flag rides in the
  listing's map (no extra set), and the docs name the per-file limit.
  Confirmed PASS (60,000 entries outside a cone map under the default
  limit; a hand-marked file on disk is mapped; a sparse index's digest
  matches). Checks (exit 0): Rust 465 + 1, map suites, runtime 72, task
  context, workspace watch, Core 450, Debug build, the corpus identical to
  `main`'s worker. Logs `build/P14/`.
- **P0.13, unchanged maps are kept** (`cd4616f`, `f2ac3c6`): every
  launch analyzed every project again, and reconciliation re-analyzed each
  one every five minutes even when nothing changed. Runs the runtime starts
  on its own (the app's launch and task-end refreshes, hints,
  reconciliation, retries) now check the newest full map first: the same
  analysis key (schema, runtime and adapter versions, profile) and the same
  listing and stamps (`quick_stamps`: listing and `lstat` only, the
  capture's own first pass) end the run `unchanged`, the map kept. The
  user's refresh always analyzes. The record persists in `verified.json`,
  so a restart keeps it. Unchanged run records coalesce (`count`). Review:
  four majors, repaired: the analysis key didn't change with the code
  (`CARGO_PKG_VERSION` is 0.1.0 forever; unversioned adapters): it now
  names the build (the executable's LC_UUID), reported by the worker; the
  repository's `info/attributes` (vendored and generated marks) wasn't
  checked: its bytes are; a user's refresh that retried after
  `repository_changing` could end `unchanged`: its retries stay the
  user's; at launch the first project was analyzed before its map was
  restored: runs wait for the restore. Also a map a time limit cut isn't
  kept as current. Confirmed PASS (a reworded build re-maps, the same build
  stays unchanged; three corpus copies all unchanged at two launches).
  Checks (exit 0): Rust 467 + 1, refresh 15, map suites, runtime 72, Core
  450, harnesses, Debug build. Minors: a linked or over-1 MiB
  `info/attributes` hashes as "other"; budgets mixing time and counts
  without `_time_budget` in their name still leave a map current. Logs
  `build/P13/`.
- **The coordinator harness's flake, fixed** (`d0b2973`, `7afc316`):
  its legacy-membership case ("membership limit was hidden") failed in
  most full chains since P0.4. The review found the cause: under the
  fixture's tiny budgets two concurrent Changes replies race, and when
  project a's lands last no membership is wanted until the next reads
  (3 s, 5 s of wall time), so more ticks alone change nothing. It now ticks
  with the clock moved on 6 s a round until the limit shows (at most 50).
  Review: the first version (immediate ticks) changed nothing; repaired;
  confirmed PASS (25 of 25 alone, one run hit the race and recovered in 2
  rounds; 8 of 8 under load). Logs `build/CoordinatorFlake/`.
- **OS2, Merge's filter check on Git 2.39** (`422b988`, `3a9b387`; found
  in P0.10's review): the merge check read each tip's filter
  attributes with `git check-attr --source=<tip>` whenever a clean/process
  filter is configured (Git LFS's global one included); `--source` arrived
  in Git 2.40 and macOS 14's `/usr/bin/git` is 2.39.5, so Merge's check
  failed there. On an older Git (`git --version`, asked once) the tip's
  tree goes into a private temporary index (`read-tree` with
  `GIT_INDEX_FILE`) and `check-attr --cached` reads it; the repository's
  own index is never touched. Review: one major (Git 2.39's `--cached`
  skips a nested `.gitattributes` outside a cone-mode sparse checkout's
  cone, read from Git v2.39.5's `attr.c`): the fallback runs with
  `core.sparseCheckout=false`; confirmed PASS against Git v2.39.5's
  source. Checks (exit 0): Rust 461 + 1, integration 43 also with the
  fallback forced, cleanup preview and commit, runtime 72. Pending: the
  second Mac's checklist row confirms it on real 2.39, a sparse project
  included (no Git 2.39 here). Logs `build/OS2/`.

## From the final review to the map platform plan (October 27 – November 3)

**Final review (October 27, at the user's request):** four fresh readers
(runtime and data; the app; release artifact and docs; security and
providers) reviewed `43fbd37`, blockers and majors only. No blocker; the
app and the artifact passed (signature, notarization, Info.plist, bundled
Help and notices identical, every user-facing claim backed by code). Two
majors:
- **F1, Merge overwrote ignored files: fixed** (`32b5d4e`, `d6b6503`).
  An agent's commit of a path the user keeps ignored (`.env`, force-added)
  passed the check and Git's merge replaced the user's file. The check now
  reports `untracked_in_target` (paths the merge adds that exist untracked
  in the target worktree, non-directory parents of them, untracked files
  in a tracked folder the merge replaces with a file; case-insensitive
  lookup in the target commit), and the merge refuses. Rust 394 + 1,
  integration 43, Core 314, Debug build; review: one major (a replaced
  tracked folder) and a false refusal (case-only folder rename) repaired,
  confirmed PASS.
- **F2, programs named by the repository's own Git settings:** documented,
  not fixed, at the user's choice (Known limits).
- **CL8, finish an interrupted cleanup: done** (`b02a086`, `ebe8df0`).
  Workspace Cleanup shows an interrupted cleanup with Finish Interrupted
  Cleanup… (`session.workspace.cleanup.finish`, confirmed): a folder gone,
  empty, or holding only Finder's `.DS_Store` and its own `.git` link is
  forgotten as a completed cleanup; files left in the original folder are
  re-admitted under the journaled HEAD (missing tracked files restored
  from Git, never overwriting or following links), so a normal cleanup can
  run again; anything else is refused, naming what was found. Rust 395 +
  1, finish suite 6, cleanup commit 9, full 15, deletion boundary 4, Core
  318, Debug build (rechecked on top of U1); review: one major (a folder
  left with `.DS_Store` stayed stuck) repaired, confirmed PASS. Visual
  check pending.
- **U1, updates: done** (`6c6deeb`, `3bebf89`). Sparkle 2.9.2 (SwiftPM,
  pinned as Pixel Pane), started only in a Release build with the
  production bundle id, no `ATLAS_TEST_DATA_DIR` and a real 32-byte
  SUPublicEDKey (the user's key since October 28, `d054465`); feed
  `noon-releases/releases/latest/download/appcast.xml`, daily checks, no
  silent install, Check for Updates… after About; installing goes through
  Noon's quit confirmation, so running tasks are never stopped silently.
  `scripts/sign-sparkle.sh` (build phase) signs Sparkle's nested code and
  refuses a distribution build with the placeholder key;
  `scripts/make-appcast.sh` signs and verifies the appcast. Core 318,
  notices, `test_make_appcast.sh` 11/11, Debug and Release builds; review:
  one major (the placeholder could ship) repaired, confirmed PASS. Signed
  with the real Developer ID in RC10; not yet run through a real update. Every
  release must raise `CURRENT_PROJECT_VERSION` (Sparkle compares it). An
  ad hoc Release copy can't load Sparkle (different team); don't use one
  for hands-on checks.

**Files and a Git panel (the user's request, October 29; SSH/remote hosts
deferred by the user).** Plan: `~/.claude/plans/i-want-to-make-parsed-locket.md`
(protocol, app design, tickets). One ticket at a time, each in a temporary
worktree in `~/Developer`, one fresh review, then `main`:
- **FV1 runtime files: done** (`5440a7f`, `44d06c2`). `files.list` and
  `files.read` on the inspection lane for a task workspace or a project
  checkout (`files_v1`; PROTOCOL "Files (FV1)"): never follow links,
  refuse `..`/absolute/`.git` (any case)/NUL ids, FIFOs are `other`, text
  2 MiB, images 4 MiB, replies under 6 MiB serialized. Rust 401 + 1, fmt,
  clippy, `test_files.py` 8 (in `verify.sh`), runtime 70, integration 43,
  cleanup preview 30, inspection shutdown 9, preflight responsiveness 2
  (exit 0); review: one major (a control-byte file or listing could exceed
  the app's 8 MiB frame and drop the connection) repaired, confirmed PASS.
  Logs `build/FV1/`.
- **FV2 Files tab: done** (`82f7059`, `d5d31e1`). Task tab Files (⌘3,
  hidden without `files_v1`): lazy folder tree (filter, Show Ignored Files,
  arrow keys), read-only viewer (`FileViewer`: line numbers, wrap, ⌘F find
  bar while focused, images, empty states, `highlightedLines` for FV3),
  Open in (`EditorLauncher`, remembered), Reveal in Finder, Copy Path, Show
  Changes. Polls folders 5 s and the open file 3 s only while shown; status
  letters come from the task's Changes (`FileStatuses`), listings send
  `status: false` (new `files.list` param). Core 327, `test_file_viewer.sh`
  7 (in `verify.sh`), session inspector, inspection coordinator, graph
  shell, `test_files.py` 9, Rust 401 + 1, Debug build (exit 0); review: two
  majors (each folder poll ran a full review; highlight bands laid out
  off-screen text, 31 s for 30k lines) repaired, confirmed PASS (12 ms).
  Visual check pending (checklist "Files tab (FV2)"). Logs `build/FV2/`.
- **Files viewer fixes (October 29, the user's report):** the Files tab
  showed a blank window with only line numbers. Since macOS 14 views
  aren't clipped by default and the gutter filled its whole dirty rect,
  painting over the window (`b39186d`: gutter, text and scroll view clip;
  the gutter fills only itself). Its review found two FV2 majors, fixed in
  `899e186`: Wrap hung the app (a width-autoresizing text view re-wrapped
  on every clip resize) and the gutter hid column 1 (positions now kept
  from the text's start); then two minors in `dda4eca` (the find bar's
  inset isn't saved; files open at the top). `test_file_viewer.sh` 8
  (hosted display with a watchdog, column 1, pixel checks; each fails on
  the code before its fix except dda4eca's, which only the reviewer's
  probe reproduces), Debug build (exit 0); review PASS on each. The
  vertical restore drifts about 27 pt (known, older).
- **FV3 Changes and links: done** (`2d80b0d`). Changes preview Diff | File
  (File mode: the working-tree file with tints from the patch, Core
  `UnifiedPatch`, parsed off the main actor; app-wide choice), Changes row
  menu (View File, Open in Editor, Reveal, Copy Path), file links from the
  agent hover card and map evidence (`WorkspaceModel.showFile`), project
  selection with a `ProjectInspector` Files tab (`FilesRoot`); clicking a
  project's name focuses the map and selects it. Core 344,
  `test_file_viewer.sh` 12, session inspector, graph shell, inspection
  coordinator, Debug build (exit 0); review PASS (UnifiedPatch checked
  against real git diffs incl. CRLF and the untracked format; layout probe
  at 340–1200 pt, no hang). Minor follow-ups: tints can lag the file by up
  to 3 s while an agent edits; a lone `\r` or U+2028 numbers lines unlike
  git; an LFS pointer's tints on its content; on an old runtime a project
  click shows "Files unavailable". Visual checks pending (checklist FV3
  items). Logs `build/FV3/`.
- **GP1 runtime commit: done** (`57faa7e`, `684a27c`). `session.git.stage`,
  `.discard`, `.commit` (`workspace_commit_v1`; PROTOCOL "Committing in a
  task (GP1)"): Git as the user (merge's environment plus the login
  environment), each write on its own worker, one per task, refused while
  the agent works, during merges/cleanup, with `index.lock`, unresolved
  conflicts or a missing identity; discard never removes folders or link
  targets and keeps a path whose on-disk name differs in case
  (`case_conflict`); commit 300 s, hooks stopped INT → TERM → KILL; a
  commit made despite a hook timeout is reported as made. Rust 408 + 1,
  fmt, clippy, `test_workspace_commit.py` 15 (in `verify.sh`), runtime
  70, integration 43, files 9, cleanup commit 9 (exit 0); review: a
  blocker (discard overwrote a file differing only in case) and two
  majors (commit outcome misreported; SIGTERM could strand pre-commit's
  stash) repaired, confirmed PASS. Minor follow-up: a file whose name is
  stored decomposed (NFD) can't be staged or discarded (fails safe).
  Logs `build/GP1/`.
- **GP2 commit UI: done** (`7f23f96`, `70c6d17`). Changes: message field,
  Stage All, Skip hooks, Commit (⌘↩ in the field); per-file Stage/Unstage
  and Discard… (alert names the files); a bounded, scrolling result block
  (headline ≤3 lines, output in a popover); refreshed Changes after each
  write; hidden while the agent works or without `workspace_commit_v1`;
  Git writes on their own request lane (75 s / 330 s, one per task,
  batched); quitting during a write asks first (Wait / Quit Anyway, also
  for Sparkle's install). Core 361, `test_commit_controls.sh` (in
  `verify.sh`), session inspector, file viewer, graph shell, inspection
  coordinator, Debug build (exit 0); review: three majors (the banner
  could overflow the pane; 64 KiB output re-laid out per keystroke, 54 ms;
  quit cancelled a commit silently) repaired, confirmed PASS. Minors: a
  commit past the app's 330 s timeout no longer blocks quit; the commit
  block can flash for one frame on task switch. Visual check pending
  (checklist "Committing in a task (GP2)"). Logs `build/GP2/`.
- **GP3 runtime repository: done** (`bcbc71e`, `18cba68`, `b0b22f9`).
  `project.repository.status` (branch, upstream ahead/behind, redacted
  remotes, dirty counts, 60 commits, branches with task ids, last fetch;
  ≤1 MiB) and `.operate` fetch/pull/push/switch, `.operation`, `.cancel`
  (`repository_panel_v1`, `repository_operations_v1`; PROTOCOL "Your
  repository (GP3)"). Pull = fetch + `merge --ff-only
  --no-overwrite-ignore` after F1's `untracked_in_target` check (never
  merges/rebases/stashes); push = `refs/heads/<branch>:<upstream>` only,
  never forced or tags, confirmed; switch = existing exact name, clean
  tree, not held by a task. No password prompts (askpass off, ssh
  BatchMode unless the user set an ssh command). The update step can't be
  cancelled once started, writes to a log file so Git finishes if Noon
  quits, and a marker reports the outcome after a restart
  (`running_detached`, `finished_after_restart`, `interrupted_update`).
  Shutdown waits once (≤10 s). Rust 416 + 1, fmt, clippy,
  `test_repository.py` 17 (in `verify.sh`), runtime 70, integration 43,
  workspace commit 15, files 9 (exit 0); review: a blocker (pull/switch
  overwrote ignored files such as `.env`) and two majors (a cancelled or
  quit update left a half-updated tree reported as unchanged) repaired
  over two rounds, confirmed PASS (its restore-advice follow-up was fixed
  in GP4 Part A). Logs `build/GP3/`.
- **GP4 Repository pane: done** (`884330d`, `e64bdab`, `fdc60ae`). A
  project's Repository tab (default when supported; ⇧⌘R): branch, ⇡/⇣,
  last fetch, dirty summary, Fetch · Pull · Push with confirmation sheets
  showing the exact command, Cancel while cancellable, `running_detached`,
  a bounded result banner, Branches with Switch… and task chips, History
  (60), Remotes; ⇡/⇣ in the sidebar; Push after Merge; quit asks while an
  operation runs. Pull and Push are bound to what the sheet showed
  (`repository_operations_v2`: expected branch, head, upstream; a push
  sends exactly the shown commit). An operation lost in a runtime restart
  ends as `unknown`. Part A: after a restart a moved HEAD is reported
  first. Rust 416 + 1, `test_repository.py` 19, Core 381,
  `test_repository_pane.sh` (in `verify.sh`), commit controls, file
  viewer, session inspector, graph shell, inspection coordinator, Debug
  build (exit 0); review: two majors (a lost operation kept the project
  busy; the confirmation wasn't bound to the pushed branch) repaired,
  confirmed PASS. Pending: visual check and a hands-on Fetch/Pull/Push
  against the user's real remote over SSH and HTTPS, and with Git LFS
  (checklist "Repository pane (GP4)"). Logs `build/GP4/`.
- **GP5 docs: done** (`c802f59`). NOON_HELP: Browsing files, Committing in
  Changes, Your repository: fetch, pull, push; privacy updated (which
  operations run hooks; Merge never pushes). ARCHITECTURE "Files, editing and Git".
  `verify.sh` runs `test_commit_controls.sh` (missing since GP2).
- **RC11 (0.1.1, build 2), built and passing; notarization waits on the
  user's "go"** (`build/RC11`, from `31f01a9` in a temporary worktree
  `~/Developer/atlas-rc`). Developer ID, SUPublicEDKey the user's, help
  identical, every file in the ZIP identical (76), data from eleven older
  runtimes (RC10 back to pre-SM12) opens, embedded checks pass. Signed ZIP
  `Noon-0.1.1-arm64-signed-31f01a9.zip`, SHA-256 `02fa4e57…9135`. Full
  regression exit 0, 2604 s (`build/RC11/verify.log`). Earlier attempts
  (`first-attempt/`, `second-attempt/`): the first found GP3's dropped
  "already" in a workspace refusal (fixed `31f01a9`); the second hit the
  known load-related flake `merge::tests::hanging_hook_hits_the_deadline_
  and_is_restored` right after the build (5/5 alone, 3/3 full runs).
  Next: `build/RC11/notarize.sh` on "go", `make-appcast.sh`, a new release
  `v0.1.1` with `Noon.zip` + `appcast.xml` and `build/RC11/release-notes.md`
  on "publish", the site's version and checksum, the Homebrew cask (README
  steps), then remove `~/Developer/atlas-rc`.

**The workbench (the user's request, October 30): files, editing, colouring,
and a map that ends at files.** Plan:
`~/.claude/plans/i-want-to-make-parsed-locket.md` (design decisions,
protocol, nine tickets WB0–WB3, ED0–ED1, HL0–HL1, FC1, checks). The user
decides every release: none is scheduled; 0.1.1 (RC11) stays built and
waits for "go"/"publish". Tickets, one at a time, each in a temporary
worktree with one fresh review:
- **WB0 done** (`92fca07`): `project.architecture.files`
  (`architecture_files_v1`; an entity's files by the map's ownership rule,
  regular files only, so a source group lists exactly its `file_count` on
  both tiers; paged, cursor bound to publication and entity) and
  `files.find` (`files_find_v1`; subsequence scoring). `count_files`
  refactored onto `structure::Ownership` (old version kept as a test
  oracle). Vectors, oracles and the coverage gate unchanged; Rust 421 + 1,
  test_files 12, architecture protocol 8, worker 9, refresh 8, runtime 70,
  Core 385, Debug build (exit 0); review PASS (probe: 300 root files, NFD,
  `|` in names, case twins, gitlinks, FIFOs — every group matched).
  Notes for WB3: send the first page's `publication_id` with later pages;
  a source group lists files a full-tier owner holds on the map (say so in
  the inspector); each page re-lists the checkout (measure lane occupancy
  on a large repository); `files.find` errors rather than truncates when
  Git is silent past its deadline. Logs `build/WB0/`.
- **WB1 done** (`9526931`, `37a0b50`, `f0aafd4`): the center is a
  document area (Map tab pinned + up to 20 file tabs, the map kept mounted
  and drawing nothing while hidden, the Tasks list still live); every
  "open this file" opens a tab; tabs persist in `workbench-v1.json`;
  ⌘W / ⌥⌘W (Close All) / ⌃Tab / ⇧⌘[ ] (key monitor scoped to the main
  window, no sheet, >1 document); ⌘S/⌥⌘S present but disabled. Every map
  navigation (`WorkspaceModel.requestMap`, `showProjectOnMap`, Focus Map)
  shows the Map tab; scope changes keep the file. Core 392,
  `test_workbench.sh` 6 (in `verify.sh`), file viewer, architecture map,
  session inspector, graph shell, commit controls, repository pane,
  layout workspace, Debug build (exit 0); review: two majors (map
  navigation happened behind a file tab, twice) repaired, confirmed PASS.
  ⌥⌘S replaced SwiftUI's unused Toggle Sidebar. Visual check pending
  (checklist "Document tabs (WB1)"). Logs `build/WB1/`.
- **WB2 done** (`4f5b88d`, `728de0d`): Explorer navigator tab (project
  sections; running tasks of the scoped project + the selected task; file
  trees with status letters, filter, ⋯ menu), Reveal in Explorer
  everywhere, ⌘3 reveals the task; inspector Files tabs retired (task:
  Terminal/Changes; project: Repository); with nothing selected the right
  pane shows the scoped/only project's Repository (`detailContent`).
  Explorer reads: roots 5 s, unlisted folders at once, listed folders only
  while on screen, background priority, ≤ 8 waiting, never the queue's
  last 16 places; only user-expanded folders saved; arrow keys only move.
  Core 397, `test_workbench.sh` 13, inspection coordinator 52, session
  inspector, repository pane, file viewer, Debug build (exit 0); review:
  two majors (Explorer polling starved Changes and dropped forced
  refreshes; arrow keys opened a tab per file) repaired, confirmed PASS
  under load. Minor: a removed task clearing the selection under Focus
  Details keeps the Repository full width (`update` reconcile). Visual
  check pending (checklist "Explorer (WB2)"). Logs `build/WB2/`.
- **WB3 done** (`667118c`, `2ac9486`): the map inspector's "Files (N)"
  (paged 200, Load More with the first page's publication, ≤ 2,000 rows,
  open/reveal/open in editor/copy path, error sentences + Try Again) and
  ⌘P Go to File (replaces the unused Print; debounced, one search in
  flight, recents first; Return before the current query's results arrive
  opens its first match on arrival; stale rows narrowed and dimmed).
  On demand only, selected priority within the queue headroom. Core 403,
  `test_entity_files.sh` (now in `verify.sh`), workbench, architecture map,
  file viewer, session inspector, graph shell, repository pane,
  inspection coordinator (flake once), Debug build (exit 0); review: one
  major (Return opened a result of the previous query) repaired,
  confirmed PASS. Visual check pending (checklist "Map → files and Go to
  File (WB3)"). Logs `build/WB3/`.
- **ED0 done** (`d188bc8`): `frames_v2` (4 MiB request frames, app
  connection only; Core sends > 64 KiB only for `files.write`),
  `files.read` digest + stamp, `files.write` (`files_write_v1`; refusals
  agent_working, merging, repository_operating, workspace_unavailable,
  read_only incl. NUL/hard links/locked/not owned, in_the_way,
  case_conflict, changed_on_disk; temp + fsync + `RENAME_SWAP` with
  swap-back, `RENAME_EXCL` to create), own writes not credited to the
  agent (OwnWrite, 2 s). Rust 431 + 1, `test_files_write.py` 11 (in
  `verify.sh`), runtime 72, workspace watch 11, files 12, workspace
  commit 15, integration 43, cleanup commit 9 / finish 6, repository 19,
  Core 409, Debug build (exit 0); review PASS (probes: NFD/case variants,
  clones, concurrent creates/replaces, SIGKILL at 7 delays — never a
  corrupt file). For ED1: treat any `files.write` error or local timeout
  as "outcome uncertain, re-read"; a kill can leave one `.noon-write-*`
  file (documented). Logs `build/ED0/`.
- **ED1 done** (`7f83d34`, `1441e86`): editing in document tabs (undo per
  document, ⌘S / ⌥⌘S, dirty dots, BOM and line endings preserved, an
  incremental line index, ~2.3 ms per keystroke on 2 MiB), refusals
  explained, Changed on disk → Reload / Keep Mine / Overwrite, uncertain
  outcomes re-read and compared by digest, close and quit guards, a
  removed root's dirty file kept as a read-only "(deleted)" tab, Open in
  <editor> at the cursor's line. Remove All Data and Workspace Cleanup
  refuse while Noon holds unsaved changes there. Core 419,
  `test_file_viewer.sh` 16+, `test_workbench.sh` 14+, session inspector,
  entity files, commit controls, graph shell, inspection coordinator,
  layout workspace, repository pane, Debug build (exit 0), end-to-end
  probe (BOM+CRLF round trip byte-identical); review: three majors (typed
  text lost when Close → Save or Reload overlapped typing; Remove All
  Data quit over unsaved files) repaired, confirmed PASS. Follow-ups:
  Close → Save refused `changed_on_disk` re-asks in a loop until Cancel
  (nothing lost); ⌃Return types U+2028; a BOM can't be removed in Noon;
  undo back to saved still shows dirty; typing into another workspace
  while Remove Project's cleanup runs leaves unsavable text; O(n) line
  shift per keystroke. Visual check pending (checklist "Editing (ED1)").
  Logs `build/ED1/`.
- **HL0 done** (`c51e415`, `5e007be`): `Runtime/src/highlight.rs` colours
  JS/JSX, TS/TSX, HTML, CSS, Swift, Python, Go and Rust with the linked
  tree-sitter (no new crate; notices unchanged): text ≤ 512 KiB, a 2 s
  stop, ≤ 100k spans; `files.read {highlight}` and `files.highlight`
  (`files_highlight_v1`); spans packed as base64 of 9-byte records,
  unpacked off the client queue. Also fixed: `LineFramer` rescanned the
  whole pending line per 8 KiB read (quadratic): a plain 2 MiB read
  framed in 1.36 s, now < 1 ms. Rust 444 + 1, test_files 15,
  test_files_write 11, runtime 72, Core 425 (timing tests), Debug build
  (exit 0); review: one major (a highlighted reply stalled the client
  queue, terminals included, for seconds) repaired, confirmed PASS
  (pathological inputs bounded at 2.2 s; 180k fuzz inputs well formed).
  For HL1: request highlights only when the digest changed; one
  `files.highlight` in flight, lowest priority. Logs `build/HL0/`.
- **HL1 done** (`6242d9c`, `f7f7e39`, `648a37e`): document tabs coloured
  from the runtime's spans (palette `AtlasTheme.syntax`, contrast ≥ 5.4;
  layout-manager temporary attributes, applied lazily to visible text;
  spans in a gap buffer shifted on edits; re-highlight 0.5 s after typing
  at idle priority within the queue headroom; spans requested only on the
  first read or a changed digest). A line stays plain when > 10,000 units
  or > 120 coloured spans (> 40 unwrapped): AppKit's cost follows colour
  runs. Ranges clamped to composed characters. Core 432,
  `test_file_viewer.sh` (colourComposedCharacters, colourLineLimits, 2 MiB
  timing), workbench, entity files, Debug build (exit 0); review: one
  major (minified one-line files stalled every keystroke) then two in the
  first fix's windowing (wrong colours at emoji edges; 2× cost with many
  long lines) repaired, confirmed PASS (0 wrong colours over 600 random
  edits; every timing under a 16 ms frame; a dense minified screen +12.6
  ms per keystroke). Minors: a line an edit brings under a limit stays
  plain until the re-highlight (~0.5 s); spans held twice; a file changed
  elsewhere shows plain for one read round trip. Visual check pending
  (checklist "Syntax colours (HL1)"). Logs `build/HL1/`.
- **FC1 done** (`dbd2164`, `a496b6f`, `a9f4c2e`, `d444330`): a leaf
  folder card opens to show file cards (≤ 120 + "and N more"; tokens on
  the file an agent last touched; `.file` selection → FileInspector;
  double-click opens a tab). The scene and both layout engines untouched;
  the opened box grows after layout (`ArchitectureFileGrid.fit`: grow in
  place moving whole-right/whole-below nodes and labels with their edges,
  else a columns layout, else the engine's box with shrunk cards), each
  accepted only if it validates, keeps edges clear of the box, adds no
  U-turn or long detour, and keeps labels by their edges. AM6 corpus
  (4,690 leaf scenes, 647 with ports), both engines: 0 problems; ELK
  4,679 grown / 11 columns, native 4,534 / 156. Core 443, architecture
  map, file cards (in `verify.sh`), projection (scenes byte-identical),
  entity files, Debug build (exit 0); review: four rounds (detached edges
  on grown boxes; U-turn detours; labels drifting from their edges) —
  confirmed PASS. Visual check pending (checklist "File cards (FC1)").
  Logs `build/FC1/`.

**The workbench plan is complete** (WB0–WB3, ED0–ED1, HL0–HL1, FC1).
Full regression of `main` after it (`0d63948`, October 30): `verify.sh`
exit 0, 2823 s (`build/WorkbenchRegression/`). No
release is scheduled: the user decides (0.1.1 / RC11 still waits for
"go"/"publish"; a new candidate would come from `main`). Waiting on the
user: the visual and hands-on checks of every workbench checklist item:
WB1 (document tabs in the center), WB2 (Explorer; Repository with nothing
selected), WB3 (map → files, ⌘P), ED1 (editing), HL1 (colouring), FC1
(file cards in a folder).

**Noon's brand (the user's request, October 30): done; the site is live.**
[Brand guide](BRAND.md). The noonlight theme everywhere and a new
logo: the word, with the sun inside its first n (the user's choice, over the
mark beside the word, which read "n noon", and a word without a sun). The mark
alone is for small squares; the site's hero and link card show the logo alone.
`scripts/render-brand.swift` draws every logo file. Amber is selected, primary
and waiting; Working moved to aqua; agents are aqua, pink, green, orange, cream,
teal. `AtlasProminentButtonStyle` and `AtlasSegmentedControl` give dark text on
amber (system controls draw white, 2.2:1, and the prominent button goes grey
when inactive); system controls tint with `controlTint`, `#a88754`. Comments and
ANSI bright black use the dim foreground (the theme's are 4.3 and 3.0:1). The
site was pushed at the user's request (`6404fbf`; checked from outside: assets
answer 200, logo, card and icons match the commit, the download answers 200), so
it shows the new logo before an app release does. The app's commits aren't
pushed. RC11 was built before this and keeps the old look. Debug build, ten UI suites
(`test_file_viewer` now checks theme contrast), Terminal 38 (exit 0); review:
four majors (selected terminal text black on brown, the letter under a block
caret, white on amber in two pickers and one sheet button), then one in the
repair (VoiceOver heard every segment as the group), all repaired and confirmed
PASS, the last by reading the tree from a separate process. No suite covers
that: SwiftUI builds the tree only for a real accessibility client, which needs
a second process and trust. Minors: icon-mode tabs differ 4 pt in height; a
click that opens a sheet can leave the button's hover colour until the pointer
moves; Agent 4's orange sits near amber; OSC 112 resets the caret to SwiftTerm's
colour; the app icon is still a PNG set, not an Icon Composer file. Visual check
pending (checklist "Noon's look"). Logs `build/Brand/`. Model: Claude Opus 5.5.

**MD1, large repositories map in seconds (the user's request, November 2):**
the planned fix (publish the structure tier at the deadline) wouldn't have
helped: the structure tier takes 64–98 % of a run, the most on the largest
repositories (SM27's data). Sampling the worker on 250,000 files showed
the time in the inventory's system calls: every file reopened each folder
on its path three times, and files were read one at a time. Now each pass
keeps the folders it opened for neighbouring paths (`Parents`; each still
opened from its parent without following links, and again for the
re-check) and files are read and hashed on up to four threads, the first
error in path order returned. Full map, cold: 250,000 files 53 → 14 s,
Linux 21.6 → 3.8 s, Kubernetes 8.8 → 1.5 s, cal.com 4.0 → 2.3 s. Checks
(exit 0): byte-identical publications against `main`'s worker on 24
repositories; new Rust tests (a folder replaced by a link or a look-alike
during capture is `changing`, and fails without the re-check; 1, 2 and 7
threads give the same inventory; `Parents` opens and fails as
`parent_of`); Rust 447 + 1, fmt, clippy; vectors, oracles, worker 9,
protocol 8, refresh 8, determinism 4, oracle runs 18, coverage gate, files
15; Debug build. Review: one major (folders kept open grew with depth ×
threads, so a repository about 50 folders deep hit the Finder's
256-descriptor limit and failed as `repository_changing`): a pass keeps at
most 16 folders, passes drop theirs, running out of descriptors is an
error; a worker test under a 256 limit on 70 folders fails before the fix.
Rerun (exit 0): 25 repositories byte-identical (with a 70-deep one), Rust
448 + 1, clippy, map suites (worker 10), Debug build. Repair confirmed
PASS (depths 16–400 under 256 descriptors byte-identical to `main`; folder
swaps in the kept and deep parts, 250 runs, never a mixed capture). Logs
`build/MapDeadline/`.

**OS1, macOS 14 or later (the user's decision, November 2):** the Release
target is 14.0 (Debug and every package already were), so Noon, its
Info.plist and `atlas-runtime` (which inherits the target; cargo rebuilds it
and the bundled SQLite when it changes) say 14.0; `atlas-layout` and
Sparkle's (11.0) already ran there. No code changed: the compiler already
checked availability at 14, and the three OS branches are guarded (the
toolbar's glass at 26, the divider cursor at 15, SwiftTerm's mouse-moved
workaround at 26). New `scripts/check-minimum-os.sh <app>`;
`build-runtime.sh` fails if the runtime it linked needs a different macOS.
Help, the user guide, README and the packaging docs say macOS 14 (Sonoma) or
later, tested on 27.0.1. Checks (exit 0): a Developer ID Release build
(check-minimum-os PASS, 8 Mach-O files; no "newer macOS" link warnings;
signatures timestamped; bundled help identical), check-minimum-os fails
on RC11 (27.0), the runtime check across 14.0 → 27.0 → 14.0, `14` and a
stale runtime (fails as it should), `test_make_appcast.sh`, Debug build,
Markdown links, `git diff --check`; no Swift or Rust suites (no code
changed). Review PASS (no blocker or major; it read the binaries' imports:
everything strongly linked exists on 14, the weak ones are guarded; Git
flags used are all in 2.39, Sonoma's, but untested there; P0.10's review
found one that isn't, `check-attr --source`, fixed in OS2). Xcode 27.2 (November 2) needed its Metal Toolchain
(`xcodebuild -downloadComponent MetalToolchain`, installed at the user's
choice) before any build, Play included. Pending: the user's pass on a
second Mac (checklist "Older macOS (14 and 15)"); the site, cask and
releases README change at the next release (Next release). Logs
`build/OS1/`.

**Repository pane rework (the user's report, October 30; `04d8650`, `1fa56b2`):**
Show Task on a removed task's branch opened the details and the next snapshot
closed them (the task is archived, the branch stays, and reconcile clears an
archived selection): those rows no longer offer it. The pane was crowded, so
row actions show under the pointer or with keyboard focus (and in the context
menu and VoiceOver actions); branches group as yours, Tasks, and a collapsed
Removed tasks; Fetch, Pull and Push are one bar, amber for the action the status
calls for; counts show only when non-zero; a success is one row. Debug build,
`test_repository_pane`, Core 445 with 16 runtime-backed tests skipped (no
runtime in that worktree; no protocol or runtime change). Review: two majors
(at opacity 0 a view leaves the key loop, so Tab skipped the actions; VoiceOver
lost the sync state and Switch…'s disabled reason), repaired, confirmed PASS by
`selectNextKeyView` and a separate accessibility client. Neither is in a suite;
SwiftUI's buttons aren't `NSButton`s off screen, and its accessibility tree
needs a client process. Minors: a resting row's 0.01 layer differs by 5/255;
VoiceOver gets no full `atlas/` name or upstream; a checked-out removed task
doesn't say removed. Real Push over HTTPS from this pane worked on October 30
(`d507ff6`, the user's); Fetch, Pull, SSH and Git LFS still pending. Visual check
pending (checklist "Repository pane (GP4)"). Logs `build/RepoPane/`. Model: Claude
Opus 5.5.

**Noon 0.1.0 is published (October 29, on the user's "publish"):**
`noon-releases` is public and release `v0.1.0` is out, holding RC10
(`build/RC10`, from `d054465`). RC10: Developer ID, all three executables
and the five Sparkle items (Downloader.xpc, Installer.xpc, Autoupdate,
Updater.app, the framework) timestamped with the hardened runtime;
SUPublicEDKey is the user's (32 bytes); help identical; every file in the
ZIP extract identical (76; modes and links 149); data from ten older
runtimes (RC9 back to pre-SM12) opens intact; embedded checks pass; full
regression on `d054465` exit 0, 2452 s; notarized (submission `2e6637d6`),
stapled. `Noon.zip` SHA-256
`41a325200b3abd98f35151c03f8c47ce5e8f0405b63ac24eaddbfa1cc9523121`.
Checked from outside without a login: thenoonlight.com's button downloads
that ZIP (Gatekeeper "Notarized Developer ID", ticket stapled), the
`latest/download/appcast.xml` feed is the verified one and its enclosure
answers 200, the license and release pages answer 200. The releases
README now says Noon updates itself. make-appcast's Developer ID check
had refused a real signed app under pipefail (fixed `7da5bab`, review
PASS).

## Release candidates RC6 to RC9

The October 18 release gaps and the performance pass are closed. `main`
has moved past RC6 with product code: LF2 (`9879ca8`) and the October 22
release review fixes, so **release candidate 7** (`2ac639e`, built and
passing) supersedes RC6, and **RC8** (`1c0be96`, notarized) supersedes
RC7, and **RC9** (`eb2b11a`, Noon, notarized) supersedes RC8.
Independent work while waiting: the follow-ups (LF3, merging LFS changes;
ED1's editing follow-ups; the final review's minors). (IS4, publishing iso-code to crates.io, is optional
and the user's to run.) A fix after RC9's commit means a new candidate and
a rerun of its checks (`scripts/release/candidate.sh`, then
`scripts/release/notarize.sh`).

## Performance pass (the user's goal, October 20: 10 agents smooth, before release)

**PF1, the runtime under many agents (October 20):** `scripts/measure_load.py`
drives N stand-in agents (2 echoes, 2 output floods, 3 redraw loops, 3
workspace writers per 10) with the app's request pattern (snapshot 1 s,
open terminal's output 100 ms, every task's Changes 3 s, activity feed,
typing). 95th percentiles at 10 agents: a keystroke back from its agent
34 ms (max 45 ms, polled every 10 ms), snapshot 9 ms, output 9 ms, Changes
0.23 s; runtime 17% CPU, 25 MiB; supervisors 12%, 160 MiB. At 20 (before
the echo measurement): input request 17 ms (max 86 ms), snapshot 42 ms,
Changes 0.27 s, runtime 46%, all started in 12 s. Two fixes: (1) tasks started together
failed with "state lock contention" (1 run in 5 at 8 tasks): workspace
creation holds the project's operation lock for the checkout and others
gave up after iso-code's ~8 s of attempts; creation and launch now retry
for up to 40 s, and the 45 s preparation deadline restarts when the
checkout starts (review: it had counted the wait, killing a queued
checkout partway; repaired). (2) The limit of 8
running tasks is now 20 (a project holds 20 workspaces), refused with a
plain sentence. `verify.sh` runs the load test at 10 agents against its
targets. Logs: `build/FromWorktrees/atlas-rg6/PF1/`. Review: two
majors (a queued checkout could be killed partway; "typing" timed only the
request) repaired in `25a2380` and confirmed (9 tasks with 6 s checkouts:
7 run, 2 fail cleanly at the lock, none killed partway); `d37bb17` makes the
tests wait for a started group as one. Checks on the result: Rust 394 + 1
(six full runs; one earlier run had one failure whose name wasn't
captured), runtime 67, Core 302, Debug build (exit 0). A queued task can
now take up to about 85 s to fail (40 s for the lock, 45 s checkout).

The runtime handles 20 agents with the app's request pattern (PF1). The
app's main thread is unmeasured and is where the October 18 freeze
happened; a read-only map of its per-agent work (October 20) found no
stall diagnostics and these hotspots, worst first. One ticket each, in
order; each defines its measurement first. All done (October 20); RC7
carries them.

**PF2, freeze detector (October 20):** the app pings its main thread
every 100 ms from a queue of its own (`MainThreadWatchdog`); an answer
later than 250 ms is logged to `Logs/runtime.log` with its length and the
innermost `MainThreadActivity` label (refresh, activity, inspection result,
terminal output, map overlays, map agent tokens, save layout/presentation;
also Instruments signposts); a stall over 2 s samples the app into
`Logs/stall-<time>.txt` (one per 10 minutes, newest three, when macOS
allows it). Stalls under 1 s are summed into one line per 10 s; a stall
passing 2 s is logged at once as ongoing. Help says so. Core 308 (6 new),
Terminal 36, Debug build (exit 0). Review: three majors (stall time
included the watchdog queue's delay and sleep; a never-ending freeze left
no line; short stalls could flood the log) repaired in `14aa578`,
confirmed. Hands-on: the user's next long stall
should leave a log line and, from Play, a sample.

**PF3, hidden terminals (October 20): measured, not changed.** Hidden
terminals must keep reading output: their emulator answers the agent's
terminal queries (`send` replies while detached), so pausing would stall a
hidden agent and later type stale replies into it. Measured off-screen
(`build/FromWorktrees/atlas-rg6/PF3/probe-hidden-cost.swift`): parsing costs about
31 ms per MB on the main thread, batching a page into one feed changes
nothing (0.355 vs 0.354 s for 10 MB), and a detached view's display work is
about 4 ms per 10 MB. Realistic agents (tens of KB/s each) cost about 3% of
the main thread at 10; only output floods (a verbose build) are expensive,
which is inherent while hidden agents stay answerable.

**PF4, the map's overlay once per change (October 20):** the overlay (agent
badges, tokens' homes) was rebuilt on every canvas render: in Debug (Play)
5 ms for 10 agents × 100 changed files, 47 ms for 10 × 1,000, 89 ms for
20 × 1,000 (Release 1, 9, 18 ms), several times a second with busy agents.
Now `ArchitectureMapController.overlay` reuses a project's overlay while
its scene and the sessions' files are unchanged and `now` stays inside
`ArchitectureOverlay.validity` (until the next touch's live window ends);
the inputs compare in 0.4 ms (Debug). Changed paths are decoded once per
Changes result (`SessionReviewSnapshot.changedPaths`; decoding 20 × 1,000
IDs per render was 26 ms in Debug), and an architecture read that found
nothing new no longer redraws the window. Probe: `build/PF4/`. Core 309,
Debug build (exit 0); review PASS (its overflow note fixed).

**PF5, terminal accessibility text built once per change (October 20):**
`AccessibleTerminalView` rebuilt the whole visible screen's text (up to 256
× 512 cells) on every accessibility question, while SwiftTerm posts
value-changed notifications on each display update; 2,000 questions (a
client walking a 172 × 56 screen) took 3,334 ms, now 3.1 ms. The text is
cached by a content generation (bumped after each parsed output batch),
size, scroll position and the alternate screen. A strong candidate for the
October 18 freeze while typing (any accessibility client attached:
VoiceOver, text tools, window managers, "work with apps" helpers), not
proven; PF2 would log it. Terminal 37 (1 new), Debug build (exit 0); probe
in `build/PF5/`. Review PASS; its note (a resize and back without output)
fixed: resizing bumps the generation too.

**PF6, settings saved off the main thread (October 20):** layout and
presentation saves wrote and fsync'ed their file on the main thread on
each change (tab, selection, widths, viewport), slow while agents keep the
disk busy, and the sidebar's tab picker set its tab (and saved) during
redraws even when unchanged. Now an unchanged tab publishes nothing,
unchanged settings aren't written, and saves run on a background queue
(`CoalescingWriter`: per file in order, only the newest pending one),
closed when Atlas shuts down (no save starts after it, so Remove All Atlas
Data never races one). Core 312 (3 new), Debug build (exit 0). Review: one
major (a save accepted after the shutdown flush could land in the folder
being deleted) repaired.

**PF7, per-tick work (October 20):** measured each suspect off-screen
(`build/FromWorktrees/atlas-rg6/PF7/`). The shared-file check that
`rebuildAttributions` runs after nearly every inspection result and each
refresh cost 27 ms (Release) / 34 ms (Debug) for 20 agents × 1,000 changed
files, almost always on unchanged data: it now returns at once when its
inputs (projects, each session's Changes by `observedAt`, graph state) are
unchanged, when graphs load on demand (the app). `ActivityTimeline.apply`
costs about 1 ms per page with 512 retained events: left as is. The three
repeating animations per working agent (one animating a background
capsule's padding) are left for a visual pass: changing them needs the
user's eyes. Debug build (exit 0); review PASS.

Note: Play builds Debug, where the app and AtlasCore are unoptimized
(`-Onone`; SwiftTerm is `-O`); judge speed on the Release candidate.


## SH4 — per-computer app connections (November 11)

Implementation `d97a483`, terminal retirement `0e339a6`, review repairs
`3863bb70`, observer-control follow-up `7780d01e`. Each connection owns its
models and queues; merged ownership survives outages and routes operations,
file search/refresh, names, diagnostics and quit to the correct computer.
Private Debug, fast, 584 Core cases and app checks exit 0 (unchanged earlier
app stages reused; repaired store control plus all remaining stages pass,
including 55 Terminal cases). Actual-store two-transport probes and three
real-runtime metadata tests pass. All three review majors and the checker
follow-up confirmed; evidence `build/SH4/review-confirmation.md` and
`repaired-gates.json`. GUI acceptance pending; no production app or user data
operated on. Existing Codex model override honored, exact selection unverified.

## SH5 — Add Project over SSH (November 12)

`6ca83341` adds the SSH picker/config suggestions, authentication terminal,
remote folder protocol/browser, host sections and task labels, quoted Terminal
commands, local path guards, and locked data-preserving helper removal.
`aa6640d2` repairs both fresh-review majors: cancellation before/during persistence
cannot start hidden SSH later, and one functional persistence writer plus per-host
lifecycle queues preserve add/add and add/remove operations. The reviewer confirms
both repairs; no blockers or majors remain. Existing Codex model override honored;
exact model/effort unverified.

All checks exit 0: three folder and five removal backend tests, nine Core SSH
and four terminal-auth tests, actual-store picker/path/removal probes, real Mac
OpenSSH/Linux folder/reconnect/data-preservation/helper-death/key-change probes,
protected-key authentication with no secret logging, and complete installation
removal. Original-source private Debug/fast/full app gates pass; repaired private
Debug, exact picker cancellation/concurrency store probe and fast pass. Reuse the
unchanged full app stages (56 Terminal tests). Evidence:
`build/SH5/{final-gates.json,repaired-gates.json,review-confirmation.md}`. Manual
visual/hands-on acceptance remains pending. No production app, user repository,
real host/key or new release operated on. Next: SH6 resilience.

## SH6 — interruption recovery (November 12)

`d623f2bb` wires saved-host launch restore/offline retry and serial injected
sleep/wake, bounded helper heartbeats, joined-authentication ownership, immediate
explicit reconnect, visible host status and removal task counts. Only a heartbeat
timeout retires an owned master; healthy masters survive ordinary relay EOF.
Duplicate wake, explicit Disconnect and displaced-client ownership remain stopped.
Fresh review finds no blockers or majors. Existing Codex override honored; exact
model/effort unverified.

Private Debug, fast, 589 Core tests, the actual-store cancellation/persistence/
launch/sleep/wake/notification probe and native OpenSSH/Linux checks exit 0.
A 40 s bidirectional forwarding pause recovers in 0.81 s after restore, preserving
running tasks/baselines/output and Changes/map requests. Two clients, fresh
controller restore, helper-crash Resume using a provider stand-in, reboot,
changed-key refusal, protected-key authentication and explicit installation removal
pass. Linux Debug's shortened idle timeout proves busy retention, idle exit and
restart with project/history. Apple container has no netem qdisc, so the fixture
uses a bounded private localhost forwarding proxy; no Mac network settings change.
Initial synthetic retry failure exposed unnecessary master retirement on EOF;
classification repaired with a distinct timeout code. The provider-output assertion
was changed to await its asynchronous PTY output. Evidence `build/SH6/`.
No app launch, real user host/key/repository/data or session interruption. Manual
acceptance and SH7/SH8 remain pending; no release is authorized.

## SH7 — measured SSH latency and scale (November 12)

`c76f7f1a` adds private real-OpenSSH/Linux timing and actual-app-model load
harnesses, bounded calibrated forwarding pipelines, and explicit compression-off
configuration on both master and relay. `a7192b55` repairs both review majors:
measure `project.map.files` to completion (not just publication metadata), and
require completed fresh Changes/output, advancing snapshots/activity and healthy
error-free connections rather than attempted inspection counts. Review confirms;
a disabled-inspection negative control correctly fails. Codex override honored;
exact model/effort unverified.

All positive checks exit0: 200characters per compression mode at80/200msRTT,
20k-file browsing, exact100k-file map payloads, 3host/21writer model load, private
Debug, actual-store lifecycle probe, affected Core tests and fast. Compression
benefits1.49%/-15.67% miss30%, so off remains default. Model CPU5.25% upper-bounds
main-thread CPU, with bounded lag/descriptors; no app/window/compositing measured.
All host tasks survive model shutdown. Three proxy tests cover idle preservation,
byte order and pipelined delays. Initial uncalibrated timer overshoot was measured
and corrected without lowering bars. A stale Rust integration binary referenced
an already-removed worktree; package-cache cleanup and the complete fast rerun
pass. Evidence and exact scope: `build/SH7/{report.md,gates.json}`. SH8 and all
manual/real-agent SSH acceptance remain pending; no release authorized.

## SH8 — idle helper updates and Linux packaging (November 12)

`27f60159` adds negotiated atomic idle-only updates, old-task retention, known-newer
helper preservation and bounded version/count notices. Installer pruning now
compares full executable paths, including spaced HOME. Release build/inspect and
extracted-app wrappers validate exact payload inventory, gzip hashes/budgets,
ELF64 architecture/static/stripped properties and source installer bytes, with
actual SSH execution inside a disposable Linux host. Embedded stages aggregate
failures. Unknown helper ordering/capabilities require explicit Stop.

Fresh review's two majors are repaired in `f5bbf365`: process exit alone can hide
a final replaced frame, so the updater awaits bounded/cancellable stdout EOF after
all queued frames; a deterministic real-process held-reader test forces the unsafe
boundary. The unsupported-host fixture's variable scope is fixed and its exact
oracle runs through the native resource smoke. `d7c1f40b` requires a ready snapshot
before offering Stop with a count. `978bc7fd` fixes shell-guard quoting and waits
for asynchronous task startup before checking disconnect/baseline survival.
The reviewer confirms every follow-up; no blockers or majors remain. Existing
Codex override honored; exact model/effort unknown.

All positive gates exit 0: private Debug, 596 Core cases, actual-store lifecycle
probe, fast, four negative resource oracles, production-profile Linux components
for both architectures, private-app resource/strict-signature/read-only inspection
and real OpenSSH payload probes. Real musl previous/current/newer tests preserve
old active tasks through upload/reconnect, switch only when idle with history and
workspace intact, and never downgrade a known-newer idle helper. Spaced-HOME
retention preserves running binaries/newest alternate and removes an unused old
folder. Terminal's 56-case report skips five gated runtime/UI cases; a CLI-only
real-runtime control case passes separately, with four UI/component cases not
rerun. No visual/real-agent acceptance is claimed.

Evidence `build/SH8/{final-gates.json,integration-gates.json,review-confirmation.md}`;
component payloads carry frozen Runtime source f5bbf365, and final private Debug
tests the unchanged product source through d7c1f40b (978bc7fd is fixture-only).
No new Noon candidate, full release regression, upload/notarization or publish was
performed; RC14's prior signed/notarized resources were inspected read-only.
No production app, user host/key/repository/data or session was operated on. All
private containers plus the owned builder/services are stopped. Manual SSH
acceptance and an explicitly authorized future release remain pending.
