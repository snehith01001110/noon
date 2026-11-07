# Queued tickets (November 6, 2026)

Written by Fable 5.1 on the night of November 5–6 at the user's request
("create tickets to hand off to opus so there can be a bunch of work done,
prioritized properly, while I'm asleep; not busy work"). The worktable's
Next holds their order (reordered November 6 for the release: N10, N9,
then N7–N8); each is one branch, one observable
result, its checks, one fresh review, a merge into `main`, a push, and the
Play folder updated (CLAUDE.md). Remove a ticket here when it lands and put
its line in the worktable's State.

## Who executes, and the rules

- **Executor and reviewer: Opus 5.5 at high effort** (the user's "hand
  off to opus", November 6, raised to high the same afternoon; AC_SPRINT.md
  says the same). This is the user's override of
  the roadmap's "[Opus 5.5 or Fable 5.1, high+]" tags for N1–N9, as the map
  sprint's was. Reviews run on a fresh Opus subagent (`Agent` with
  `model: opus`), blockers and majors only; repairs confirmed by the same
  reviewer before the merge.
- AGENTS.md's rules hold: never release, never touch the user's data folder
  or Play beyond `checkout --detach main`, push `main` after each merge
  (`noon-sparkle-key.txt` untracked), one implementation at a time (the
  next may start in its own worktree while one is in review).
- **Stop and report only when blocked** by something the user owns: a
  product decision, credentials, a human's eyes. Otherwise go on to the
  next ticket. A ticket that misses its bar after two honest attempts is
  recorded with its numbers and reasons, not forced.
- Review minors go to [FOLLOW_UPS.md](FOLLOW_UPS.md) or Known limits the
  same day.

## Why these, in this order

The product's three pillars are running agents in parallel (done, published),
seeing where agents are and whether they will collide (built, never seen by a
person), and the map they are drawn on (just rebuilt by the map sprint:
1,912 connections on this repository, 3 before). The user's hands-on look at
the new map is the next real test, so what the user will see first comes
first: that `main` passes its gates after a week of engine changes (N1), and
that the whole map's first minutes don't look broken (N2, N3). Then the
one unblocked step toward the control room: finding out whether the agents
accept Noon's MCP server without a prompt (N4), and building its read-only
tools if they do (N5), because agents that can ask the map who else is
working where is the product's reason to exist. Then breadth, where it is
measured to matter most: cal.com's 12,852 unresolved imports (N6), and the
user's chosen next languages, Java and Kotlin (N7, N8). N9 is small
maintenance that stops the hot files growing.

Not chosen: the stress soak (`--profile stress`, 813 markers late; the user
set the realistic profile as the gate); CG5 (out by the user's decision);
P1.14b–c (the user's decision); the hosted CI (billing, the user's);
anything touching a release.

---

## N1: `main` passes its gates after the sprint

**Why.** The sprint changed every analyzer, the overlay resolution for
three languages, the whole map's layout and default, and the inspector.
Each ticket ran its own suites; the full regression and the release gate
(the realistic soak) last ran on `main` before MS4 (`build/Soak/sk2c-realistic-2/`).
The user's hands-on and any release stand on them.

**Result.** `scripts/verify.sh full` exits 0 on `main`, and
`scripts/verify.sh soak` (the realistic profile) passes with its report in
`build/Soak/n1-realistic/`. Every failure is fixed on its own branch with a
review, or recorded in Known limits with its cause. A flaky test is one that
fails once in three runs with no code change: fix the flake or record it
under FOLLOW_UPS "Flaky tests".

**Checks.** The two commands' exit status and logs (`build/N1/`). Compare
the soak's numbers with sk2c-realistic-2 (overlay p95 4.3 s, runtime
24 MiB, indexer 98 MiB, no restarts) and say what moved. Also run
`scripts/check_claude_hooks_installed.py` and
`scripts/check_codex_hooks_installed.py` once (the installed agents may have
updated).

**Size.** S–M (mostly machine time; run the soak in the background while
N2 is implemented). **Docs:** the worktable's State (the numbers).

## N5: superseded by the agents' coordination sprint

N5 (the read-only MCP server, AG1 + AG2) was reviewed on November 6 at the
user's request and replaced by [AC_SPRINT.md](AC_SPRINT.md): the research,
the decision (agents don't message each other; Noon tells each one what
the others do through the hooks it already has, and answers through three
read-only tools) and tickets AC0–AC6. Take that sprint after N4's merge
and before N6.

## N6: cal.com's unresolved imports (TypeScript configurations)

Landed November 6 (`febaceb` and its repairs; the result, checks and review
are in the worktable's State and HISTORY.md). Cal.com: 17,659 → 6,204
unresolved; the user accepted that over the <6,000 target.

## N7: Java on the map (JV1)

**Why.** The user's chosen next language (November 5); the roadmap's item
2. Java repositories today get folders and a name.

**Result.**
1. `atlas-syntax`: the `tree-sitter-java` grammar, a `filetypes` row,
   `tags.scm` definitions (classes, interfaces, enums, records, methods,
   fields) for the symbols (LM10a) and CO6's definitions.
2. The structure tier: Gradle (`settings.gradle(.kts)` `include`, module
   `build.gradle(.kts)`) and Maven (`pom.xml` `<modules>`) modules as
   systems, through `FULL_TIER`'s table and `names.rs` (regenerate the
   app's names: `generate_analyzer_names.py`); declared dependencies between
   modules as the manifests' relations. Publications of repositories
   without Java stay byte-identical (the 56 oracle dumps); a new oracle case
   for spring-petclinic (clone into `build/SM17/repos/`), with its vectors.
   A new adapter changes publications of Java repositories only, so the
   publication version's rule (EN2) applies as the oracle check demands.
3. The code graph: `package` and `import` statements against a file index
   of declared packages and top-level types: an import of a type whose file
   is unique in the repository is exact; a wildcard import (`a.b.*`) and a
   same-package reference are likely; overlay edges for changed files
   (LM5c's context form). Budgets as the other languages'.
**Bar:** spring-petclinic: 80 % of Java files with an edge; the code graph
under 10 s; one more Java repository of the executor's choice (a
multi-module Gradle build) measured and recorded.

**Checks.** `cargo test` (parsing, resolution, panics as FU1 tests them),
`test_codegraph_job.py` and `test_codegraph_overlay.py` on a Java fixture,
the oracle check, the density script (`build/Density/N7/`), binary size
noted (the grammar adds to the runtime). **Docs:** MAP_GUIDE, PROTOCOL
(filetypes), the support matrix. **Size.** L.

## N8: Kotlin on the map (KT1)

As N7, for Kotlin: `tree-sitter-kotlin`, Gradle KTS modules (shared with
N7's Gradle reading), `package`/`import` resolution where a file's
top-level declarations are indexed (Kotlin files don't map to one type:
exact only when the imported name is declared in exactly one file, likely
otherwise), symbols and definitions, overlay edges. **Bar:** nowinandroid
(clone into `build/SM17/repos/`): 70 % of Kotlin files with an edge; the
code graph under 20 s. Same checks and docs. **Size.** L.

## N9: the hot files stop growing (MT1)

**Why.** `worker.rs` (5,230 lines), `server.rs` (3,700+),
`WorkspaceCanvasView.swift` (2,000+), `InspectionCoordinator.swift`
(1,700+), `ArchitectureMapController.swift` (1,200+) grew through the
sprint. A ratchet costs nothing and makes the next split happen when a
ticket touches them.

**Result.** `verify.sh fast` fails when a Rust or Swift source file is
longer than its recorded size in `scripts/file_sizes.txt` (today's sizes),
with a one-line message naming the file and how to lower the record after a
split (never raise it). The hosted fast gate runs it too. **Checks.** The
fast gate; a deliberate overflow fails it. **Size.** S.

---

## N10: an agent working outside its workspace is said so

**Why.** On November 6 the AC0 executor, following AC_SPRINT.md, moved its
work to `~/Developer/atlas-ac0`. Its hooks kept reporting (182 tool calls,
3 writes in 20 minutes), but `file_identity` (`Runtime/src/provider.rs`)
drops every path outside the task's workspace, so the token stayed on
`docs/AC_SPRINT.md`, the one file it had searched inside, for an hour, and
the map read as a quiet agent. The instructions changed (AGENTS.md, "Work
where Noon can see you"); Noon should still say when it happens, because
an agent can be sent anywhere.

**Result.** A hook read, search or edit whose path is a regular file
outside the task's workspace counts as "outside": the runtime keeps a count
and the newest time per task (no path is stored; `presence.rs` is the
model), the snapshot sends them, and the task's hover card and
coordination line say "Working outside its workspace (3 edits, 1 min
ago)"; the token stays at its last place inside and shows the state (a
hollow ring, the user's visual acceptance). Nothing else changes: outside
files never light tiles or enter forecasts. **Checks.** Runtime unit tests
for the count and the snapshot; a `verify.sh agents` fixture whose hook
events name a file outside the workspace; the app's overlay test for the
state. **Size.** S–M.

---

# The map's polish sprint (N11, UI1–UI10, November 6)

Written by Fable 5.1 on November 6 from a code review the user asked for
("review what needs work and create the tickets; do not fix them yet; I
will use Opus to fix the actual tickets"), with the user's three reports
from Play: after `/clear` in a Claude Code task its token stopped moving;
on the whole map, zooming in and out makes some connections disappear; and
some tiles are yellow with nothing saying why. The user's bar: "the small
things done well", a map that stays responsive and works with a lot going
on. The order below is the order to take them: what the user saw first,
then what the user will hit next in Play. Two fresh reviewers (Fable 5.1
subagents) swept the views for polish and the canvas for load; their
findings are folded into UI3–UI10 with their line numbers (spot-checked, not
all re-read: the executor confirms each before changing it). UI7–UI10 are
the "a lot going on" tickets: their bar is measured, with the numbers in
`build/UI/`, on this repository and on `build/SM17/repos/calcom` with the
realistic soak's agents (`verify.sh soak` makes them) or `verify.sh
agents`' fixtures.

## N11: a task follows its agent through `/clear` (and Codex's `/new`)

**Why.** The user, in Play, November 6: "now that I ran /clear the agent
token on the map isn't moving." Noon launches Claude Code with
`--session-id <task id>` and its hooks drop every event whose payload
`session_id` differs from it (`Runtime/src/provider.rs` line 836 in the
forwarder, line 304 in the observer). `/clear` starts a new conversation
with a new session id in the same process, so from then on every hook
(reads, edits, Stop, PermissionRequest, the AC2 notes' `SessionStart`
brief) is thrown away: the token stays where it was, the row's state
freezes at its last value (a "Working" that never ends, or an idle one
while the agent works), approvals aren't shown, Resume
(`resume_args`, line 278) would reopen the old conversation, and the
agent's work no longer counts for coordination. The same session running
this review is unseen since its `/clear`. Codex's observer keeps a
`thread` from the payload and treats another thread as a lost event
(`codex.rs` lines 545–613); the executor checks what `/new` in the Codex
TUI does to it.

**Result.** Claude Code's `SessionStart` hook carries `source`
(`startup`, `resume`, `clear`, `compact`). A `SessionStart` with source
`clear` (or `resume`, when the user resumes another conversation inside
the task's terminal) from the task's own hook process adopts the new
session id: the forwarder lets `SessionStart` through regardless of the id
(the plugin directory and socket are private to the task, so only its
process tree, or a `claude` started inside it, can reach them; a nested
`claude` says `startup` and keeps being dropped), the observer switches
`self.id`, the duplicate and tool tracking reset as on a resume, and the
runtime persists the current id so Resume continues the conversation the
user is in. The activity journal records the change ("Started a new
conversation (/clear)") so the card and row can say it. Codex: the same
for `/new` if its thread id changes, else recorded as already handled.

**Checks.** Runtime unit tests: a `clear` SessionStart from the task's id
switches the observer; a `startup` one with a foreign id is still dropped;
tool events after the switch count; Resume uses the new id. A `verify.sh
agents` fixture whose hook stream changes session id mid-task.
`check_claude_hooks_installed.py` extended with the `source` field's
presence on the installed Claude Code (2.1.319). The app's activity
validation accepts the new record kind (N10's trap, FOLLOW_UPS). **Size.**
S–M. **Docs:** PROVIDER_RELEASE_CONTRACT.md (the session id rule),
UI_ACCEPTANCE_CHECKLIST.md (a row: `/clear` in a task, then a Read moves
the token).

**Executor and reviewer: Opus 5.5 at high effort** (the user's standing
override). Every ticket here is UI work the user accepts by hand in Play, so
each ends with its checklist rows added to UI_ACCEPTANCE_CHECKLIST.md and
"visual acceptance pending" in the worktable; the automated checks are the
app harness (`scripts/test_architecture_map.swift`, run by `verify.sh
app`), Core's `ArchitectureMapTests`, the render probe
(`scripts/measure_tile_render.swift`, 8 ms at fit) and a Debug build.
Nothing here needs a runtime protocol change unless the ticket says so.

## UI1: connections never vanish while zooming the whole map

**Why.** The user: "when I zoom in and out I see some connections but some
disappear." The whole map draws two kinds of connection and hands over
between them badly. Found in `WorkspaceCanvasView.swift` and the runtime:

1. **All or nothing.** Bundles between frames are drawn only while no
   file-to-file edges are held (`drawBlock`, line 935: `edges.isEmpty ??
   true`). File edges are asked for the **four** most visible frames whose
   tiles are 10 pt or more (`wantEdgesSoon`, lines 1112–1118, `edgeTile`).
   So the moment one reply with edges arrives, every bundle on the map goes,
   including those between frames not among the four: every other frame in
   view loses all its connections at once.
2. **Only edges inside the set.** `project.map.edges` returns edges whose
   two ends are both among the owners asked (`codegraph/query.rs`
   `edges_among`, lines 548–588). A shown frame's connections to any frame
   outside the four, or off screen, are neither fetched nor bundled.
3. **Frame by frame.** Each frame's tiles have their own pitch
   (`ArchitectureTileGrid.side` fits the frame's bin), so as the camera
   zooms, frames cross the 10 pt request threshold and the 6 pt drawing
   filter (`drawFileEdges` `center`, line 1154) one at a time: a frame's
   lines appear or go while its neighbour's don't, which reads as
   connections disappearing at random.
4. **The 64-owner cap skips frames silently** (`wantEdges`,
   `ArchitectureMapController.swift` line 1161): a frame whose owners don't
   fit is left out with no bundle and no line.
5. **The 2,000-edge cap is silent.** The runtime sorts by count and
   truncates (`MAX_EDGES`), and `WholeMapEdges.truncated` is decoded but
   never shown (only the summary's `truncated` is used, `ArchitectureMapViews.swift`
   line 786), so at a dense zoom the weaker connections in view are missing
   with nothing said.
6. **The 100 heaviest bundles only** (`WholeMapBundleSet.limit`). The
   legend's "+N weaker connections not drawn" is the last part of a line
   drawn with `layoutPriority(-1)` and `lineLimit(1)`, so it is the first
   text cut: the user sees frames with no line at fit, then lines between
   their files zoomed in, and never the note.
7. **The gap between replies.** A new frame set is asked 250 ms after the
   camera rests plus the runtime's time (0.24 s from a 200,000-file owner,
   FOLLOW_UPS); until the reply, the newly visible frames have no lines
   and the bundles are hidden. When the camera leaves the last frame over
   10 pt, the edges are dropped at once (`wantEdges`, line 1166) and the
   bundles come back in one step.

**Result.** Zooming from fit to file names on this repository and on
`build/SM17/repos/excalidraw`, no connection disappears: it is either a
bundle between two frames or the file lines that stand for it, never
neither.
- A bundle is hidden only for a frame pair whose file lines are drawn
  (both frames in the edge set with a reply held); every other bundle stays,
  at its usual weight, under the file lines. Edges toward frames outside
  the set stay bundles (this also covers point 2 without a protocol change).
- The edge set is every frame in view over the threshold, batched into as
  many `project.map.edges` requests as the 64-owner cap needs (most visible
  first; the reply for each batch is kept by its owners, so a batch
  arriving later adds lines rather than replacing them). If batching costs
  too much on cal.com or kubernetes (measure: requests per rest, p95
  reply time), cap the batches and say so in the legend, never drop
  frames silently.
- One threshold per frame with hysteresis: lines are asked at 10 pt and
  kept until the frame falls under 7 pt, so zoom jitter doesn't flip them;
  the switch for a pair happens when both frames qualify.
- While a request is in flight the previous lines stay and the bundles for
  pairs not yet covered stay (no blank interval).
- Truncation is said: the legend adds "the 2,000 strongest file
  connections in view" when any held reply is `truncated`, and the
  "+N weaker connections not drawn" note is its own chip that survives
  the one-line truncation (the legend's counts can be cut before it).
- The render probe keeps its 8 ms at fit with bundles and lines drawn
  together (add the zoom where both are drawn to its zooms).

**Checks.** The app harness's edge cases (lines 857–884) extended: two
frames in the set, one out, the bundle between the out frame and a set
frame kept; hysteresis at 10 → 7 pt; a truncated reply flagged; batches
over 64 owners; a camera leaving the threshold keeps lines until the new
reply. `measure_tile_render` under budget at fit and at the handover zoom.
Debug build. Visual acceptance: the checklist's MS6 row rewritten ("zooming
in, the file lines replace the bundles pair by pair; nothing goes dark")
and a new row for the legend's truncation chip. **Size.** M.

## UI2: what a coloured tile means (the yellow squares)

**Why.** The user: "what does the yellow mean? some of the squares are
yellow." Amber (`AtlasTheme.accent`, the brand's selection colour, also the
warning colour) is painted on tiles by five rules, none explained anywhere
on the map:

1. **A changed file whose task has no agent identity is filled amber**
   (`WorkspaceCanvasView.swift` `drawTiles`, line 1040: `store.agent(…) ??
   AtlasTheme.accent`). The roster keeps identities only for tasks that are
   listed and not archived (`AgentRoster.reconcile`, `AtlasStore.reconcileAgents`
   line 701), while `project.map.live` returns the overlay of **every**
   session the runtime's database still holds for the project
   (`server.rs` lines 2352–2358), so the files an archived task changed
   stay lit in amber, with no token on the map and nothing to hover. A
   roster that failed to load (`configureAgents`, line 694) makes every
   task's marks amber. This is the likeliest answer to the user's question.
2. The selected file's 2 pt amber outline (line 1082).
3. The dashed amber ring of a file two tasks changed (line 1061).
4. With the palette lens, communities ranked 2 and 5 are tinted orange and
   yellow (`communityColor` hues 0.08 and 0.15, `ArchitectureMapController.swift`
   line 1286), the colours of amber and ember, over whole frames.
5. Agent slot 4 is orange and slot 5 cream (`agentPalette`), which read as
   yellow at tile size.

The tile's hover says the file's name, folder, language and size
(`tileDetails`, line 1354), never who changed it; MAP_GUIDE and NOON_HELP
say changed files light "in the agent's colour", which isn't true for an
archived task's.

**Result.**
- A mark is never amber. Recommended: marks are drawn only for tasks the
  roster holds (listed, not archived), since an archived task has no token,
  no row and no Changes to open; its overlay stays the runtime's business.
  If the user prefers to keep archived tasks' marks, they are drawn in
  `muted` and their hover says "changed by a task no longer listed".
- The tile hover names the mark: "Changed by Agent 2", "Deleted by Agent 1",
  "Changed by Agent 1 and Agent 3 (both)", "Selected"; several lines when
  several apply.
- A legend for the whole map, reachable from the header (the ⓘ coverage
  popover gets a "What the colours mean" section, or a hover on the legend
  line): a square in an agent's colour is a file that task changed, a
  dashed outline a file it deleted, a dashed amber ring a file two tasks
  changed, a solid amber outline the selected file, a glow the file an
  agent is on now, bands a shade apart the folders.
- Community tints avoid amber and ember: replace hues 0.08 and 0.15 (and
  0.0, red, which is the error colour) with hues that stay apart from the
  theme's semantic colours, keeping 12 distinct tints.
- MAP_GUIDE.md ("Agents on the map") and NOON_HELP.md say what is drawn
  and for which tasks.

**Checks.** The app harness's mark cases (lines 900–944) extended: a
session absent from the roster draws no mark (or a muted one); the hover
text for a changed, a deleted, a shared and a selected tile. A Core test
that no community hue lies within 0.04 of amber's (0.10), ember's (0.065)
or red's (0.0). Debug build. Visual acceptance: a checklist row under "Whole map"
for the hover texts and the legend. **Size.** S–M.

## UI3: one meaning per colour

**Why.** Amber is the brand's accent and the theme's warning colour, and
the app uses it for both at once, so a user can't tell "selected" from
"needs you" at a glance (the polish review's findings 2–6, 20):

- The selected Tasks row is filled accent at 16 % (`AgentPresenceViews.swift`
  line 652) while the same rows' attention dot (643), raised hand (600) and
  coordination warning (612) are amber; the navigator does the same
  (`ContentView.swift` 574 selected vs 555 missing-folder warning).
- Failures are amber in `AtlasIssueView` (`AtlasTheme.swift` 302–315),
  `RepositoryInspector.swift` (62, 165, 388), `CommitControls.swift` (220)
  and `LiveChangesView.swift` (116, 279, 394), but `danger` in
  `LiveSessionsView.swift` 714, `SessionInspector.swift` 145 and the agent
  status: a failed merge check and an agent waiting for approval look alike.
- Agent 4's colour is `ember` byte for byte (`agentPalette[3]` = `0xe78a4e`,
  the accent's hover colour): its token, ring and marks read as a hovered
  accent element. Agent 5's cream is near `text` (the Explorer's "Task ·
  Agent 5" title, `ExplorerView.swift` 193, is unreadable as a colour).
- `EmptyState`'s 34 pt icon is accent (`AtlasTheme.swift` 134), so "No file
  open", "Task unavailable" and "Binary file" look like warnings.
- Links are three colours: `link` aqua (`RepositoryInspector.swift` 302,
  356, 371, 818), `.buttonStyle(.link)` in the amber `controlTint`
  (`LiveChangesView.swift` 456, `ArchitectureMapViews.swift` 892–894, 1083,
  `ProjectInspector.swift` 80) and "+N more" in accent
  (`ArchitectureMapViews.swift` 102, `ArchitectureFileViews.swift` 70);
  aqua is also `working`.

**Result.** A written rule in BRAND.md and `AtlasTheme`'s comments, then
applied everywhere: amber only for what waits on the user (questions,
approvals, attention, modified files, the primary action); `danger` for
failures; selection a neutral fill (`raised`, or `text` at low alpha, as
the project-scope rows already do) with the amber outline kept only on the
map's selected frame and tile where it is the only amber; `muted` icons on
informational empty states; one link colour that isn't `working`; an agent
palette without `ember` and without cream (two hues apart from the theme's
semantic colours in their place; existing slots keep their numbers, so
colours change for slots 4 and 5 only), with the title text in `text`
and the colour on the dot; UI2's community hues. **Checks.** A Core test
over `AtlasTheme`'s palette: no agent colour equals or sits within 0.04 hue
of accent, ember, danger, success or link; a grep in `verify.sh fast` (or
a test) that no view paints `AtlasTheme.amber` on a string containing
"fail", "error" or "couldn't". Debug build. Visual acceptance: the
checklist's colour rows (lines 29–40) rewritten to the rule. **Size.** M.

## UI4: controls that work where they are drawn

**Why.** Findings 1, 7, 8, 15, 16, 19 and 21 of the polish review:

- The toolbar's Attention button is a `Label("Attention (N)", …)` and
  Reconnect a `Label("Reconnecting…")` in a `.toolbarRole(.editor)` toolbar
  (`ContentView.swift` 215–222), which draws labels icon-only, so the count
  and the reconnecting state never show (the checklist expects "the bell
  counts two", line 141).
- Invisible controls take clicks and focus: an inactive tab's × at
  `opacity(0)` (`DocumentArea.swift` 128) closes the tab when its right end
  is clicked (with unsaved text, an unexpected alert); the map header's ⓘ
  at opacity 0 (`ArchitectureMapViews.swift` 370) is in the Tab order.
  `RepositoryInspector.swift` 677–678 has the right pattern (0.01 plus
  `allowsHitTesting`).
- Escape doesn't close the map inspector after a click on the map: it uses
  `.onExitCommand` (`ArchitectureMapViews.swift` 726, 1031), which needs
  focus inside the inspector, while selecting a card moves focus to the
  canvas (`mapKeyFocusRequest`), whose `keyDown` beeps on Escape; the legacy
  `GraphInspector.swift` 42 instead binds `.cancelAction` window-wide, so
  Escape in the Tasks search field hides the details whenever a legacy
  area is selected. The checklist says Escape works (line 679).
- Follow and Fit (`WorkspaceCanvasView.swift` 1685–1694) get their 30 pt
  `.frame` outside the plain `Button`, so only the glyph and text take
  clicks.
- The amber "new" dot and the hover-only Remove × share one 30 pt column
  (`AgentPresenceViews.swift` 633–647): aiming at the dot of an unseen
  finished task lands on Remove (the confirmation saves the data; still a
  trap).
- The toolbar's `ellipsis.circle` menu has no `.help` (`ContentView.swift`
  243); New Task's tooltip omits "(⌘N)" while Add Project's says "(⌘O)".

**Result.** Each fixed as named: `AtlasToolbarLabel` (or a numeric badge)
for Attention and Reconnect; `opacity(0.01)` + `allowsHitTesting(false)`
+ `accessibilityHidden` for hidden controls; Escape handled once, in
`CanvasGestureView.keyDown` → hide details, and the legacy `.cancelAction`
removed; the frame and `contentShape` inside Follow's and Fit's labels; the
dot kept visible beside the hover actions with Remove outermost; the two
tooltips. **Checks.** The app harness where it can (the tab × hit test,
the Escape path through the gesture view's key handling); the rest is the
Debug build and visual acceptance (checklist rows 141, 679 and a new row
for the hidden controls). **Size.** S.

## UI5: text that is right

**Why.** Findings 12–14 and 22: "Changes, 1 files" (`SessionInspector.swift`
119), "1 files changed" (`AgentPresenceViews.swift` 690), "Checking 1
workspaces…" and "Checking 0 workspaces…" (`LiveSessionsView.swift` 694),
"1 items" (`ArchitectureMapViews.swift` 620); the canvas's VoiceOver help
ends "The Files tab lists every file." (`WorkspaceCanvasView.swift` 1873;
the Files tab went in WB2), the Codex note names "atlas-runtime
codex-event, named by ATLAS_CODEX_HOOK" (`LiveSessionsView.swift` 78), the
send button's VoiceOver label is "Start agent" while its tooltip says
"Start the task" (`ContentView.swift` 792); the card's "Working outside its
workspace (… 1 min ago)" (`AgentPresenceViews.swift` 286–291) and the
row's "working outside its workspace" (675) are computed once at render
and don't tick or expire until something else redraws, and commit rows'
"2 min ago" (`RepositoryInspector.swift` 554) update only on refresh; the
document header's middle-truncated path (`DocumentView.swift` 143–144) and
the Changes preview path (`LiveChangesView.swift` 237, `lineLimit(2)`
without a truncation mode) have no full-path tooltip.

**Result.** Every count pluralised (one helper in Core, used by all; a
test over its cases); the three strings reworded in the product's words
(Explorer, Noon, "Start the task"); relative times drawn with `Text(date,
style: .relative)` or a `TimelineView` as the repository header does
(line 150), and the outside-workspace line expiring on its own at 10
minutes; `.help(path)` on both paths. **Checks.** Core tests for the
plural helper and the outside line's expiry; a grep in `verify.sh fast`
for `" files"` and `" items"` interpolations without a plural branch; Debug
build; visual acceptance of the ticking times. **Size.** S.

## UI6: the layout at the minimum window and under many items

**Why.** Findings 9–11, 17, 18:

- The agent's terminal is about 54 columns at the default details width
  (440 pt, minimum 340: `WorkspacePresentation.swift` 85–86, less the 8 pt
  padding at 13 pt mono), about 41 at the minimum; Claude Code's and
  Codex's TUIs assume 80 and wrap their boxes and status lines; the
  `cols × rows` badge shows only while dragging.
- The New Task sheet is `frame(width: 520)` with no height cap
  (`ContentView.swift` 1094–1183): with Systems expanded (140 pt) plus the
  130 pt prompt, hints, agent summary and buttons it is about 700 pt, more
  than a 720 pt window leaves a sheet.
- The three sidebar rails' headers differ (Tasks: `.headline`, no top
  padding, field inset 12, list inset 10, `ContentView.swift` 368–375,
  440; Projects: 12 pt semibold, top 14, inset 12, 506–509, 581; Explorer:
  12 pt semibold, top 2, `ExplorerView.swift` 128–136); "Drafts" has no
  count while "Running · N" and "Recent · N" do (421, 465).
- The focus group's activity badge is `fixedSize()` then offset to
  `point.x - 120` in a 120 pt frame (`WorkspaceCanvasView.swift` 550–551);
  with four dots, an overlap count, read and edit counts and the scope
  glyph it is about 150 pt and pokes past the group's right edge.
- The map inspector's lists are plain `VStack`s in a `ScrollView`: identity
  lines and every owned path (`ArchitectureMapViews.swift` 771–772),
  "Connects (N)" with one Button per relation (823–831), every proof item
  (882–911): a hub system with hundreds of relations builds them all at
  once (`GraphInspector` uses `LazyVStack`; `details.children` caps at
  817).

**Result.** A hint under the terminal when it has fewer than 80 columns
("Focus Details (⌘⇧Return) for a wider terminal"), or a wider default and
minimum for the details pane while the Terminal tab is active (the
executor measures which keeps the map's 300 pt and the sidebar's 200 pt
at 1120 pt); the New Task sheet in a `ScrollView` with a height cap and a
shrinking systems list; one header style, inset and count for the three
rails; the badge trailing-aligned from the group's right edge by its
measured width; `LazyVStack` or a "Show all N" cap for the three lists.
**Checks.** The app harness for the badge's placement and the lists' caps
where it reaches them; Debug build at `minimumTestWindow` (1120 × 720);
visual acceptance at the minimum window with the inspector open and a
task's terminal running. **Size.** M.

## UI7: a pan or zoom redraws the canvas, not the window

**Why.** Each trackpad tick of a pan or zoom goes `setViewport`
(`WorkspaceCanvasView.swift` 1738) → `move` → `WorkspaceModel.setViewport`,
which writes the `@Published state` (`WorkspaceModel.swift` 402), which
`AtlasStore` forwards as its own `objectWillChange` (`AtlasStore.swift`
266). So at 60–120 Hz every view holding `@EnvironmentObject store` (the
Tasks rows, the inspector, the Explorer, the header, every card, badge and
token on the map) re-evaluates, and the canvas body repacks its blocks,
rebuilds every project's overlay sessions (base64-decoding up to 512
observations each, `WorkspaceCanvasView.swift` 120–135), places tokens
(`tilePlace` with an O(runs) reverse scan per agent,
`ArchitectureMapController.swift` 994) and diffs hundreds of `ForEach`
children (452–631). The same body runs on every store publication under
load: each 1 s activity poll with events, each session's 3 s Changes poll
that moved, each 5 s repository status, each whole-map page, every
`liveMarks`/`sharedTiles`/`footprints`/`coordination` change. Related
waste: `worldBounds` (308–310) rebuilds overlays and tokens from scratch,
and a resize tick calls it up to three times (766, 772 → 1769, 1764);
`trace` (391–406) spawns a `Task` with two sleeps and three `trails`
writes per moved agent, each a body pass; the tile hover label's guard
re-hit-tests tiles on every body pass (641–644); the badge's help text
runs `ListFormatter` twice per badge per pass (`ArchitectureMapViews.swift`
215). Symptom: pan stutter that grows with the number of agents and
projects, not with what is drawn (the load review's findings 1, 4, 15,
19, 20, 22).

**Result.** The live camera lives in the canvas (`@State`, or a small
`ObservableObject` of its own) and `workspace.state.viewportByScope` is
written once at the gesture's end (and on the 250 ms save), so a pan
redraws the canvas layer alone. The canvas reads a narrow model (sessions,
observations, touches, map state) or memoizes `overlaySessions`,
`agentTokens` and `worldBounds` on their inputs so a store publication
that changes none of them costs one equality check. Trails fade from one
`TimelineView` with start times, not per-trail tasks. The hover's hit is
resolved once in `restOnTile`. **Bar.** On this repository with 8 fixture
agents writing (the soak's realistic profile), a 5 s pan at 120 Hz:
body passes of views outside the canvas 0; canvas body passes ≤ 2 per
second from publications (count them with a Debug counter as
`MapDrawingLayer.drawPasses`); PF2's freeze detector logs no stall.
Measure before and after and put both in `build/UI/ui7-*`. **Checks.**
The app harness's camera cases unchanged; a new harness case counting
body passes for a scripted pan; the soak's map p95 not worse than
`build/Soak/n1-realistic/` (4.50 s); Debug build; the user's hands-on pan.
**Size.** M–L.

## UI8: what a frame of the glide costs follows what is on screen

**Why.** While a camera glide runs (Fit, drill, Back), `MapDrawingLayer`
draws every frame, and several passes do work the view doesn't need (the
load review's findings 2, 5, 6, 14, 16, 18):

- Frame titles and counts are `Text` layouts on every pass: one or two per
  visible group and frame (`drawFrameTitle`, 1234–1247, from 873–875 and
  919–920). At fit on cal.com (hundreds of frames) that is 300–600 text
  layouts a frame, 11–22 ms at the 36 µs the code itself measured for
  labels (1215): the 8 ms budget is blown on every glide, and the render
  probe (`scripts/measure_tile_render.swift` 25–26) says it doesn't draw
  titles, labels or marks, so the gate can't see it. Tile labels add up to
  120 × 36 µs; systems-map edge labels the same per route at 0.45×.
- A project block entirely off screen (All projects, zoomed into one) still
  walks every group and frame, resolves its "Indexing files…" text, strokes
  all 100 bundles, binary-searches and strokes up to 2,000 file edges
  (`drawFileEdges` culls by tile size, never by view, 1153–1166) and builds
  every systems-map route's path, arrowhead and label (946–990): there is
  no block-level visibility guard in `drawBlock` (841–991).
- Live marks and shared rings loop every mark of the frame before the
  `intersects(view)` check (1023–1062); `project.map.live` carries up to
  50,000 paths, so a big refactor task zoomed into its frame costs tens of
  thousands of rect computations and one huge path fill per glide frame.
- Every `mouseMoved` calls `map.hit`, which rebuilds a node-kind dictionary
  from all `scene.input.nodes` and measures the distance to every edge
  section (`ArchitectureMap.swift` 643–658), plus `tileHit` over every
  frame of every block under the point and an AppKit `hitTest` per move
  (`isFrontmost`, 1915–1918): at 120 Hz on a 500-node, 1,000-edge scene
  about a million distance checks a second.
- `selectedTile` (`ArchitectureMapController.swift` 1367–1374) uses
  `WholeMapFileSet.index(ofPath:)`, an O(files) string scan on the main
  actor at every selection or `tilesSerial` change, while the O(1)
  `tileLocators[projectID]` sits beside it; `applyWholeFiles` compares two
  100,000-file sets by value on the main actor (916, 878).

**Result.** Titles, tile labels and edge labels are skipped while `camera
!= nil` (as hover already is, 1400–1407) and drawn once at rest, or move
to a SwiftUI layer under `CameraTransform`; `drawBlock` computes its view
rect once and returns when it misses the view, and routes are culled by
bounding box; marks iterate the visible rows through `grid.span` (or are
bucketed by row at build time), and under 3 pt draw as per-row strips;
`ArchitectureLaidOutScene` precomputes `kindByNode`, edges are indexed by
a coarse grid, and `isFrontmost` runs only when the hit changes;
`selectedTile` uses the locator and the set comparisons check
`revision`/count first. The render probe gets cases with titles and labels
at fit and at the handover zoom, and with 50,000 marks. **Bar.** The probe
under 8 ms at every zoom on the cal.com fixture with titles drawn; a
mouse move's hit test under 1 ms on a 500-node scene (a Core test times
it). **Checks.** `measure_tile_render` (its new cases), Core tests for
`kindByNode` and the edge index, the app harness's hover and selection
cases, Debug build. **Size.** M.

## UI9: many agents cost what they draw

**Why.** The load review's findings 3, 12 and 13:

- The agents' overlay is rebuilt on the main thread whenever any session's
  inputs change (`ArchitectureMapController.overlay`, 1455–1467, misses
  its cache whenever `sessions` differ: every activity page with a new
  read or edit, every Changes poll that moved, about once a second per
  active agent). `ArchitectureOverlay.build` resolves every changed, read
  and edited path of every session through the ownership index, allocating
  and hashing a `[UInt8]` per path segment (`ArchitectureProjection.swift`
  1109–1120): 8 agents × 5,000 changed files × depth 6 is about 240,000
  allocations, 20–40 ms on the main actor per rebuild. And `laidOut`'s
  `didSet` clears the whole cache (277), so one project's relayout (every
  fresh edge summary, MS7; every complete file-set read) makes every
  project rebuild on the next pass.
- Each busy agent runs two repeating keyframe animators and a shadow
  (`AgentPresenceViews.swift` 75–108 `WorkingCapsulePulse`, 254–256
  `.shadow(radius: 5)`, the pulsing `AgentDot`), and the Tasks rows animate
  the same agents again: 20 busy agents are 40+ animators and offscreen
  passes at display rate while the user does nothing.
- A token's identity includes its block's origin (`sceneKey`, 196–199;
  `AgentToken.id`, 162), and blocks pack side by side, so when one
  project's block grows every later block's tokens get new IDs: no spring,
  `onDisappear` fires `hover(false)` for each, the open card closes
  (657–660) and trails drop (394).

**Result.** The overlay is built off the main actor with a token as
`rebuildLiveMarks` is, with a per-session path → node cache kept across
rebuilds (only the touches change each second), and a relayout clears only
its project's entry. One shared pulse layer (a `TimelineView` or the
canvas) animates every busy token and row dot, with the shadow
pre-rendered or dropped. Tokens are keyed on session and the project's
scene `viewKey`, their offset animated apart. **Bar.** 20 fixture agents
on cal.com, each writing: main-actor time per overlay rebuild under 2 ms
(measured with `MainThreadActivity`), idle CPU of the app under 5 % with
no pointer movement (Activity Monitor, 30 s), a relayout of one project
closing no card and dropping no trail in All projects. Numbers in
`build/UI/ui9-*`. **Checks.** Core tests for the path cache and the token
key; the app harness's overlay cases; Debug build; visual acceptance of
the pulse with Reduce Motion on and off. **Size.** M.

## UI10: the map's reads arrive, and say when they can't

**Why.** The load review's findings 7, 10, 11, 17 and 21:

- A failed `project.map.edges` request (a 25 s timeout, a busy runtime)
  sets `failed` and nothing asks again (`failWholeEdges`, 1189–1194): the
  only triggers are the camera, the size and the tiles (792–794). Files,
  live, summaries and communities all retry with backoff; edges don't.
  Zoomed in and still, frames stay bare indefinitely.
- While a new edge request is in flight the old frames' lines stay wherever
  both tiles are over 6 pt (1169–1173, 1154): panning to neighbouring
  frames shows the old frames' lines and nothing on the new ones until the
  reply (seconds under load). UI1 keeps the bundles meanwhile; this ticket
  dims or drops lines whose `shownFor.owners` differ from the pending
  request.
- One 2-slot inspection queue (`InspectionQueue.swift` 385) carries the
  map's reads behind every session's 3 s Changes poll
  (`InspectionCoordinator.swift` 898–900): 20 sessions on large workspaces
  (a `git status` of 5,000 files about 0.5 s) saturate it, `pendingCount`
  reaches `maximumPending`, and `scheduleLookups` refuses whole-map edges,
  live, summaries and communities (950–986) until it drains. Tokens and
  marks lag the agents by seconds.
- Whole-map memory is kept for every project ever shown: `wholeFiles`,
  `tileFiles`, `tiles`, `tileLocators`, `laidOut`, `wholeEdges`, `bundles`,
  `communities` and the overlay cache are freed only on project removal
  (`retain`, 472–491); a 100,000-file set is about 10 MB plus a comparable
  locator, doubled during a re-read (903–909). Ten large projects, nine
  collapsed, hold about 200 MB that nothing draws.
- Every runtime reply is JSON-decoded on the client's one serial queue
  (`RuntimeClient.swift` 197–225): `project.map.live` (50,000 paths),
  every session's `session.changes` (5,000 files × N every 3 s) and 2 MiB
  `files.read` replies decode ahead of terminal output frames and the 1 s
  snapshot (FOLLOW_UPS knows the whole-map pages; the rest is the same
  queue). With many sessions this is what makes typing in a terminal lag.

**Result.** Edges retry with the same backoff as files (`retryLater`,
948–962) and the header says "Connections unavailable, retrying" while
they fail; stale lines are dimmed until the reply; map reads get a slot
of their own (or cheap reads a higher concurrency) and Changes polls of
sessions not on screen back off; tiles, locators, bundles and edges of
collapsed or out-of-scope projects are dropped and rebuilt on show;
replies decode concurrently and resume their continuations on the client's
queue. **Bar.** With 20 fixture sessions polling, a whole-map edges
request lands within 2 s of the camera resting (p95, 20 rests); a
terminal's echo stays under 100 ms while `session.changes` of 20 sessions
decode (the soak's `typing` marker, or a new one); nine collapsed
cal.com-sized projects hold under 30 MB of whole-map state (the Debug
memory counter). Numbers in `build/UI/ui10-*`. **Checks.** The app
harness's edge cases (a failure retried; stale lines dimmed), Core tests
for the queue's slots and the decode path, the soak not worse than
`build/Soak/n1-realistic/`, Debug build. **Size.** M–L.

---

## When the queue is empty

Return to the roadmap (`~/.claude/plans/abstract-sleeping-dragonfly.md`)
and FOLLOW_UPS.md, and record in the worktable what the next decision for
the user is. Do not start a release.
