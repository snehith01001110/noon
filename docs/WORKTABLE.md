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

## State (November 6, 2026)

- **Published:** Noon 0.1.0 (RC10, from `d054465`, October 29), notarized,
  with the Homebrew tap and the site.
- **Built, waiting for "go":** 0.1.1 (RC11, from `31f01a9`; the temporary
  worktree `~/Developer/atlas-rc` holds its source). `main` has moved well
  past it, so a release now means a new candidate from `main`.
- **On `main`** (each ticket's result, checks and review are in
  HISTORY.md): the systems map (SM00–SM27, AM, MR1–MR2, MD1); the workbench
  (WB0–3, ED0–1, HL0–1, FC1); Files and the Git panel (FV1–3, GP1–5);
  cleanup (CL0–CL8, LF1–LF2); the release gaps (RG1–RG6); the performance
  pass (PF1–PF7); updates (U1); Noon's name and brand; macOS 14 or later
  (OS1, OS2); the map platform plan's Phase 0 (SF1, P0.2–P0.18), Phase 1,
  the live whole map (LM1–LM11, LMF1), Phase 5, the platform (EN1–EN3,
  FU1–FU3, P1.13f, P1.14a) and Phase 2, coordination (CO1–CO7, RB1–RB3,
  ND1, ND4); RID1 (projects survive a new device number); CI1; the
  roadmap's real agents and truthful presence (AG-R1–AG-R4) and truthful
  under load (SK1, SK2b, TR1); the map sprint (MS0–MS11, its measurements
  in HISTORY.md, "The map sprint"); and N2 (the whole map says what it
  waits for); N3 (the sprint's visible follow-ups: a token on a tile takes
  clicks on its dot, agents' places, the legend, sibling counts, rings,
  drawing passes; two majors repaired and confirmed); and the map's
  controls: Follow and Fit (the Outline
  and zoom buttons removed; Follow keeps every agent in view, zoomed onto
  where it works; November 6, visual acceptance pending).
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
- **CI:** the hosted fast gate runs on pull requests and by hand only (the
  user's decision); GitHub refuses hosted runs until billing is fixed
  (Waiting on the user). The local gate runs before every merge.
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
- **Pushed as we go** (AGENTS.md): `origin/main` equals `main`.

## Next

Opus 5.5 at high effort executes and reviews everything here (the user's
standing override, November 6). Each item goes as AGENTS.md says: in a
Noon task, the task's own workspace (outside Noon, a worktree from
`main`), checks, one fresh Opus review (`Agent` with `model: opus`),
merge, push, Play.

0. **A runtime exit under concurrent reads** (found in AC6's research,
   `build/Agents/ac6-research/runs/H-claude-codex-3.log`): once in 31 runs
   the runtime exited with "database is locked: Error code 5" while a merge
   ran beside two agents whose hooks and Noon servers read the database.
   Reproduce it (merges under hook/MCP read load), then fix; it may
   threaten running sessions.
1. **N1's last step:** the realistic soak's quiet rerun (`verify.sh soak`,
   nothing else building on the Mac for its 15 minutes); record it in State.
2. **The agents' coordination sprint, [AC_SPRINT.md](AC_SPRINT.md):
   AC6's research is done** (AC0–AC5 landed). Its conclusion waits for the
   user's decision (Waiting on the user); don't start AC7, ND2 or the
   accuracy fixes until they choose.
3. **N7–N9** in [TICKETS.md](TICKETS.md): Java, Kotlin, the file-size
   ratchet. N6 landed with the user's acceptance of its measured result.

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
  first, intents only if AC6's measurement shows they're needed. Holding or
  denying an edit stays a separate decision (ND2, back to the user with
  AC6's evidence; ND3 follows).
- **The release gate is the realistic soak** (`verify.sh soak`). The stress
  profile (`--profile stress`: 100,000 files × 8 agents × 30 minutes) is
  reported, never required for v1.
- **Model tags** (AGENTS.md's model check): tickets marked **[Opus 5.5 or
  Fable 5.1, high+]** need that model, reviewed by an opus-or-stronger
  subagent; the standing override above covers TICKETS.md and AC_SPRINT.md.

**Next release** (only on the user's "go"): raise `CURRENT_PROJECT_VERSION`
(Sparkle compares it; 0.1.0 is build 1; a build of `main` is still 0.1.1
(2), like RC11) and `MARKETING_VERSION`. Make the source a temporary
worktree at the candidate commit (`git worktree add ~/Developer/atlas-rc
<commit>`, removed afterwards; RC11's is there now), copy the previous candidate's
`old-runtimes/` into `build/RC<n>/` and add the last release's runtime, and
build with `scripts/release/candidate.sh --rc <n> --source
~/Developer/atlas-rc` (P0.11). Then the regression, notarization,
`scripts/make-appcast.sh` (its appcast holds one item, the new one), a new
GitHub release with `Noon.zip` and `appcast.xml` as its only assets, the
site's version and checksum, and the cask (thenoonlight README). Installed
copies find it through `releases/latest/download/appcast.xml`. Run
`scripts/check-minimum-os.sh <app>` on the candidate (exit 0 at 14.0). The
first release with macOS 14 (OS1) also changes, on the user's "publish":
the site (`index.html`: the JSON-LD `operatingSystem`, the version line,
the "Why macOS 27?" FAQ, the "macOS 27+" chip), the cask
(`tools/homebrew-noon/Casks/noon.rb` `depends_on macos: ">= :sonoma"` and
its README) and the `noon-releases` README; its release notes say macOS 14
or later.

## Waiting on the user

- **AC6's decision** (research done November 6; 31 paid runs, a silent
  control, one fresh Opus review whose 10 majors were corrected:
  `build/Agents/ac6-research/CONCLUSION.md`). Agents read what Noon tells
  them and ask its tools every time (46/46), and Claude reports the other
  task (22/22; Codex 0/24). But conflicts weren't rarer with Noon on (8 of 17
  runs against 4 of 7 silent): where to edit follows each agent's habits,
  fresh facts about the other's change moved an agent 4 times in 8, facts
  arrive seconds late or after the edit, and Claude's shell edits skip the
  edit hook (15 of 22 tasks). A hold-once deny changed course 1 in 3.
  Recommended: no AC7 claims, no ND2 hold; keep the facts and tools as
  information (about +30 % input tokens a task, mostly cached); three
  accuracy fixes (shell edits as edits, recent edits from the journal, no
  "no changes" all-clear); maybe drop the brief's "Ask noon_… before
  editing" sentence after measuring. The research harness is branch
  `ac6-research` (never for `main`).
- **The agents' hands-on in Play** (AC2–AC5): two tasks on one file: the
  brief and notes in the agents' terminals, "Recently, Noon and the agent"
  on the card and popover, "Noon told it N× recently" on the row, an agent
  calling `noon_status` with no dialog, and the Settings switch
  (UI_ACCEPTANCE_CHECKLIST.md, "What agents are told and can ask").
- **A quiet Mac for 15 minutes** for N1's soak rerun (nothing running,
  Noon from Play included); the agent runs it then.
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
- **The hands-on.** Nothing since November 5 has been seen by a person,
  and no authenticated Claude Code or Codex task has ever run through Noon
  (all provider evidence is from fixtures, a stand-in model and
  `verify.sh agents`). In order of value; each finding becomes a ticket:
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
  2. **One real Claude Code task and one real Codex task** in a disposable
     repository, editing the same file at once: whether Claude Code asks
     "Do you trust the files in this folder?" in the new workspace and what
     Noon shows meanwhile, Codex's "Hooks need review", approvals, Stop,
     Resume, Changes, Merge, the amber link and the forecast. Also yours:
     whether Noon records Claude's folder trust for its own task workspaces
     (AG-R4b says what to press).
  3. **The rest of the [checklist](UI_ACCEPTANCE_CHECKLIST.md)**, including
     several agents typing at once, Resume, Workspace Cleanup, Noon's look,
     and the rows not yet seen: map progress and Cancel (P0.8), Save
     Diagnostics (P0.9), the map's status lines (P0.4, SF1, P0.12), each
     task's changed files lit and agents' tokens on tiles (LM9a, LM9b), the
     coordination line and the hover card's warnings (CO4a), the amber
     links, rings and frames (CO4b), and the forecasts and the Coordination
     popover (CO5).
  4. **Install:** the notarized ZIP on a clean Mac (Gatekeeper, no Command
     Line Tools: Install Command Line Tools and Rescan; no agents
     installed), then add a project and run a task; install and upgrade
     keeping project and task history; the first real update once 0.1.1
     exists. Remove an old Atlas.app first (one bundle id).
  5. **macOS 14 and 15 (OS1):** a Developer ID Release build on the second
     Mac (the latest 14.x or 15.x), the checklist's "Older macOS (14 and
     15)" with its `git --version`, and the Git row's LFS and sparse cases
     (OS2). Until it passes, the docs say tested on 27.0.1 only.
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

- **Connections on the map (measured November 6, after the map sprint):**
  most connections outside TypeScript are likely, not proved: here 114 of
  1,912 are exact (Rust `mod` declarations and unique Swift type names);
  Go's are all likely (the strict rules prove nothing on real modules);
  cal.com's exact edges are 469 of 6,789. Likely connections are drawn
  lighter and counted apart, never passed off as exact; an ambiguous name
  is counted, not guessed. Python's imports of third-party and standard
  modules stay unresolved by design. The whole map draws connections among
  frames in view at 10 pt or more, and bundles between frames at fit (the
  100 heaviest). Java, Kotlin, C#, C++, Ruby, PHP and Dart get folders and
  a name only (N7–N8 in TICKETS.md for Java and Kotlin).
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
- **Running in background:** a command holds only the reply that left it
  running (a dev server holds no later reply). Claude sends counts, so a
  command from a held reply that ends during the user's next turn makes
  that turn read as Claude's wake, so its reply stays held by the rest (a
  dev server) until the next prompt; a new command started in a turn that
  ended another isn't held. Codex: an interrupted turn doesn't settle the
  commands it started, so the next reply is held once by a dev server. A
  runtime from before AC2 (0.1.0, RC11, an older Play build) can't read the
  activity journal while it holds `advice` or `asked` records (the agents'
  notes and questions). An older runtime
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
    the workspace aren't seen, so an agent that moves its work to another
    worktree of the repository (AC0's executor did, told to by
    AC_SPRINT.md, November 6) keeps its token on the file it last touched
    inside, with no sign of it (N10);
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
- Running agents after Atlas fully quits, remote execution, automatic task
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
