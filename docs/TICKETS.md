# Queued tickets (November 7, 2026)

Written by Fable 5.1 on the night of November 6–7 at the user's request
("create tickets to hand off to opus so there can be a bunch of work done,
prioritized properly, while I'm asleep; not busy work"). The worktable's
Next points here. Take them in order; each is one branch, one observable
result, its checks, one fresh review, a merge into `main`, a push, and the
Play folder updated (CLAUDE.md). Remove a ticket here when it lands and put
its line in the worktable's State.

## Who executes, and the rules

- **Executor and reviewer: Opus 5.5 at medium effort or higher** (the
  user's "hand off to opus", November 7). This is the user's override of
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

## N2: the whole map's first minutes, and its help

**Why.** A project opens on the whole map now (MS8). Its frames come from
the map publication within seconds, but its tiles, bundles, communities and
connections need the code graph's base, which the indexer builds afterwards
(seconds for this repository, minutes for a large one, and again after an
extractor bump, which every sprint ticket made: the user's first launch of
this build rebuilds every project's base). During that time the whole map
is frames with titles and counts and nothing inside, and nothing says why.
MS8's review also found that a project whose code graph has no files opens
on an empty whole map, and that the in-app help still describes only the
card overview.

**Result.**
1. While a shown project's base is building or its files are being read,
   the whole map says so where the tiles will be and in the header: the
   phase and progress from `activity.read`'s `codegraph` status
   ("Indexing 12,400 of 31,435 files…") and from the files read
   ("Reading 31,435 files…", MS8's minor), ending without a flash when the
   tiles arrive. A base that failed says so once, with the reason, as the
   map's own status lines do (P0.4). An interrupted indexer child (RB1
   recycles it) shows the same line again, never an error.
2. A project whose code graph has no files (an empty repository, every file
   unmapped) says that instead of blank frames, and the Structure lens is
   offered.
3. The in-app help (`docs/NOON_HELP.md`, "The systems map") describes the
   whole map: every file a tile in its system's frame, the connections
   between frames (bright for proved, lighter for likely, and what likely
   means), the grid button (Structure: what the manifests declare), the
   palette button (communities: where imports cluster, not teams), the
   details panel's connections and most imported files, and the agents'
   tokens on tiles. Help → What the Map Understands gets the same for the
   code graph's languages and their confidence (`docs/MAP_GUIDE.md` is the
   source; keep them agreeing).

**Where.** `Atlas/Models/ArchitectureMapController.swift` (it has the file
listings and their states), `Atlas/Views/WorkspaceCanvasView.swift` and
`ArchitectureMapViews.swift` (the header's status line), `AtlasStore.swift`
(the `codegraph` status is already read for the activity feed), the help
files.

**Checks.** `scripts/test_architecture_map.swift` (the status for each
state: building, reading, complete, failed, no files); the Debug build;
`verify.sh app`; the checklist (a new row under MS8's: "a newly added large
project shows what the whole map is doing until its tiles arrive").

**Size.** S–M. **Not in scope:** changing when the base builds.

## N3: what the user will see first (the sprint's visible follow-ups), time-boxed

**Why.** The reviews left small things a person will notice in the hands-on
before anything else. Fixing them now saves a round of findings. One day at
most; what isn't done by then stays in FOLLOW_UPS.

**Result.** In this order, each confirmed by the existing harness or a new
check:
1. LM9b: an agent's token on a tile rises over the tile above its own and
   takes its clicks. The token must not steal the neighbouring tile's click
   (hit-test the tile first when the pointer is inside the tile's rect, or
   shrink the token's hit area to its disc).
2. LM9b: a file in a frame that isn't a system's own reads "… in +3 more"
   or "… in Files in App"; say the system and the folder ("App › Files").
3. MS10: the legend names a community after its first owner with a frame
   title; name it after its largest system by files, and keep the bundle
   legend's totals visible while communities are shown.
4. MS9: a frame's imports of a sibling in its own group count that group as
   "1 system"; leave the selection's own group out of the system counts.
5. CO4b: under about 6 pt the selection's square covers a shared tile's
   ring; draw the ring outside the square at small sizes.
6. P1.13f: `overlaySessions` and `liveTiles` rebuilt every canvas pass
   (about 0.35 ms); memoize on their inputs' revisions.

**Checks.** The map harness and `test_inspection_coordinator.swift` where
they apply; the render probe (`verify.sh app`) for 6; the Debug build.
**Size.** S each.

## N4: the MCP trust spike (AG0), through the real-agents tier

**Why.** Phase 3 (agents asking the map who is working where) waits on one
fact: whether Claude Code and Codex accept an MCP server Noon declares
without prompting the user on every task. The roadmap left it to the user by
hand; the real-agents tier (AG-R1, `scripts/test_real_agents.py`,
`ATLAS_REAL_AGENTS=1`) already runs both installed agents on the user's
login in disposable repositories with private app data (the user's
permission of November 5), so the spike can be run and recorded without the
user.

**Result.** A stand-in MCP server (a few lines of Python speaking stdio
MCP: `initialize`, `tools/list` with one `ping` tool) declared to
- Claude Code through an `.mcp.json` in the `--plugin-dir` Noon already
  passes (`Runtime/src/provider.rs` `Observer::args`), and, if that
  prompts, through `--mcp-config`;
- Codex through `-c mcp_servers.noon.command/args` beside the hooks
  configuration (`Runtime/src/codex.rs`).
For each: whether a prompt appears (its exact text, from the transcript),
whether it appears again on a second task, and whether the agent lists the
tool when asked "what tools do you have?" (one prompt, one reply). The
transcripts go to `build/Agents/ag0/`, the finding to the worktable (a
"Decisions" line) and `docs/PROVIDER_RELEASE_CONTRACT.md`.

**Then.** If at least one declaration per provider works with no prompt, or
with a one-time prompt (like the hooks' trust), N5 goes ahead with it. If
every declaration prompts on every task, stop after N4's record and report:
how to install becomes the user's decision.

**Size.** S (an hour, a few cents of agent time). **Caution:** AG-R1's
guards against the agents changing the machine stay in force (stand-in
package managers, prompts only on a quiet screen).

## N5: the read-only map for agents (AG1 + AG2)

**Why.** This is the control room's first real feature: an agent working in
a task can ask Noon who else is working on the file it is about to change,
what changed near it, and whether its work conflicts, instead of finding out
at merge time. Everything it answers already exists in the runtime
(`project.map.*`, `project.coordination.read`, `session.footprint`); this
ticket exposes it to the agents, read-only.

**Result.** `atlas-runtime mcp --data-dir D --project P --session S`: a
stdio MCP server (JSON-RPC, `initialize`, `tools/list`, `tools/call`),
read-only (it opens the stores read-only and never writes a file), bounded
(each reply under 64 KiB, each tool under 2 s, a cut said in the reply),
with these tools:
- `where_am_i`: the task's project, its systems (the footprint, ND4), its
  changed files, its warnings (CO4a's), its forecast (CO5's);
- `who_is_working_on(path)`: the other live tasks that changed the file or
  its system, from their overlays, with their last touch;
- `changes_near_me(path, depth = 1)`: files other live tasks changed that
  import or are imported by `path` (the code graph's edges, the task's own
  view), with the chains;
- `conflicts`: the task's predicted conflicts and shared files
  (`project.coordination.read` for this task's pairs);
- `find(name)`, `neighbors(path)`, `systems`: the graph at file grain
  (`project.map.*`), as the plan's AG1 lists them.
Each reply says its freshness (the overlay's listed time, the forecast's
age) so an agent never takes a stale answer as current. The task's agent
gets the server declared the way N4 found works, and one sentence in the
task-context block (`Runtime/src/task_context.rs`) says the tools exist.
Capability `mcp_v1` (and P1.13a: this is the first ticket adding a
capability, so the capability list becomes one table generating the
runtime's strings and the Swift list, as EN3d did for analyzer names).

**Checks.** `scripts/test_mcp.py`: speaks the protocol over stdio; each
tool against `test_coordination.py`'s fixture, answers equal to
`project.coordination.read` and `project.map.edges`; the bounds; the server
writes nothing (the data folder's hash before and after); a killed client
leaves no process. `cargo test`; the fast gate. One real run through the
real-agents tier (`ATLAS_REAL_AGENTS=1`): a Claude task asked "who else is
working on hello.txt?" while a second task holds it, the reply naming that
task (recorded, not asserted on wording). **Docs:** PROTOCOL (the server
and its tools), the provider contract (the declaration, the trust), Help
(one paragraph: what agents can ask Noon, and that Noon never reads
prompts). Checklist: "an agent asked who else is working on a file names
the other task".

**Size.** L. **Risks:** the agents' MCP client quirks (test both); reply
size on large footprints (cut and say). **Not in scope:** AG3's intents and
writes of any kind; ND2 holds.

## N6: cal.com's unresolved imports (TypeScript configurations)

**Why.** The sprint's final measurement (`build/Density/MS11/`): cal.com
has 17,659 unresolved imports, 12,852 of them `web_configuration_unsupported`
and 2,204 `web_configuration_unavailable`, against 6,789 resolved. It is the
largest unresolved count in the corpus by far, and TypeScript monorepos are
the most common open-source shape. Likely connections are allowed (dashed,
counted apart); never resolve an ambiguous name to one candidate.

**Result.** Find what in cal.com's `tsconfig` files the resolver refuses
(`Runtime/syntax/src/web_resolve.rs`: `paths` patterns, `baseUrl`
variants, `references`, `extends` chains, JS configs), support what is
well-defined as exact and the rest as likely with its own reason, and
measure. **Bar:** cal.com's unresolved below 6,000 with exact edges never
fewer than today's 469, and excalidraw and full-stack-fastapi-template
byte-identical in the oracle dumps (`run_architecture_oracles.py --ticket
SM27` parity; publications don't change: the code graph only).

**Checks.** `cargo test` (new cases per configuration shape), the density
script before and after on cal.com, excalidraw and the template
(`build/Density/N6/`), the code graph's time on cal.com not above 72 s.
**Docs:** MAP_GUIDE (what TypeScript resolves and how), Known limits.
**Size.** M.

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

## When the queue is empty

Return to the roadmap (`~/.claude/plans/abstract-sleeping-dragonfly.md`)
and FOLLOW_UPS.md, and record in the worktable what the next decision for
the user is. Do not start a release.
