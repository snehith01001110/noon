# Atlas worktable

The resume point: release scope, current state, what's next, what waits on
the user and the known limits. [AGENTS.md](../AGENTS.md) has the working
rules. Keep this file short: finished work goes in a commit message and, in
a line, under State; `git log` is the history. Everything this file held
until November 9, 2026 (finished tickets with their checks and reviews) is
in [HISTORY.md](HISTORY.md).

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. The launch user (the user's answer, November 14): a developer who already runs Claude Code or Codex in a terminal, fluent in Git, wanting several agents at once; the promise is seeing every agent ([LAUNCH_SPRINT.md](LAUNCH_SPRINT.md)). |
| Hardware / OS | Apple Silicon only; macOS 14 (Sonoma) or later from the next release (the user's decision, November 2; 0.1.0 and 0.1.1 need 27.0). Tested on 27.0.1; 14 and 15 are tested by the user on a second Mac before a release claims them. Future macOS versions are maintained as they ship, never claimed in advance. Intel is deferred. The public launch claims macOS 27 only (the user's decision, November 14). |
| Hosts | Linux x86_64/aarch64 over SSH in the next release; macOS and Windows hosts unsupported. Manual SSH/real-agent acceptance pending. |
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`, and new Claude Code releases with `scripts/check_claude_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. The user's decision, November 14: merged workspaces are also freed automatically, under PL13's added rules (on `main` since November 16; off until the user chooses the days). |
| Distribution | Signed, notarized direct download. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. Agents look at the UI through off-screen renders: the map's, and from PL0 the other screens' (the user's decision, November 14). The reference look is Zed and Ghostty. |
| Prompts and transcripts | Today Noon reads neither, so a task row shows no generated title or last message. The user's decision, November 14: Noon reads the title an agent gives its conversation (PL6), and the promise never to read prompts or transcripts is withdrawn from the docs and the site when PL6 lands; nothing else of them is read. |
| After a task | A local merge today. The user's decision, November 14: also a pushed branch with a readable name and its pull request opened in the browser (PL12). |
| Business | Free now, paid later (the user's decision, November 14). The site no longer says so: its buttons read "Download Public Beta" and the free/paid line is gone (the user's request, November 19). No accounts or billing before launch. |
| Feedback | No analytics. Opt-in feedback and crash reports sent only on a click, a public issue tracker and a support address at thenoonlight.com (the user's decision, November 14; PL23). |

## State (November 20, 2026)

- **Agents' tokens keep their size at every zoom** (the user's request,
  November 20: "clear and visible in any level of zoom … aesthetic";
  `403cc626`, repair `a8eb43c2`): a tag (dot and name) where the name is
  10 pt or more, never past its 100 % size (was 88 pt at 400 %, a 7 pt name
  at 64 %); elsewhere a 16 pt mark (the agent's colour in a cream border,
  glow and pulse while working, a second ring when selected, an amber badge
  when it needs you, at every zoom); on a whole-map tile always the mark on
  the tile's middle, taking only that tile's clicks. `render_screens.sh
  --only map-tokens` draws them at five zooms. Core suite, render_map's 21
  gates, every screen, the map, file-card, pulse, pane and shell harnesses
  and private Debug exit 0 (`build/MapTokens/`); verify.sh fast fails only
  on `RuntimeClient.swift` at 1,006 lines, as `main` does (TP5's repair):
  split it next. One fresh review found two majors (a tag floating off its
  system past 100 % with its card far away; a tile mark taking neighbours'
  clicks), repaired and confirmed; minors in FOLLOW_UPS. Opus 5.5 / high
  (SM override; session metadata).

- **The terminal sprint** ([TERMINAL_SPRINT.md](TERMINAL_SPRINT.md), the
  user's slow SSH terminal): TP0 measures the helper's loop
  (`runtime.health`, in Save Diagnostics) and reproduced the report (four
  busy agents and 20 ms commits: echoes of 10 s); TP1 serves output from
  memory and stores it a tick later in one unsynced transaction, with every
  reply through an outbox (a slow reader no longer ends the helper); TP3
  batches the agents' own records, unsynced; TP4 wakes the supervisor on
  each read instead of sleeping 10 ms; TP5 sends up to eight keys at once
  and decodes pages off the main thread. Over SSH (80 ms RTT, four noisy
  agents): echo p95 11.8 s → 92 ms at 20 ms commits, a collapse → 97 ms at
  100 ms; locally 17 → 0.4 ms. Each ticket passed one fresh review after
  its repairs, confirmed. Evidence `build/TP0/`–`build/TP5/`. Opus 5.5 /
  Fable 5.2 at high (session metadata), matching the tag.

- **The blog's first post is ticketed, not started** (the user's request,
  November 20): [BLOG_SPRINT.md](BLOG_SPRINT.md), BL0–BL5, with the
  research behind it (eighteen outside sources read at the source, their
  numbers quoted; what wasn't read is marked). The post is how agents
  learn about each other; the site gets `/blog/`, a post template and a
  feed. Website only; nothing is pushed there without the user's word.
  What the research says Noon could do better is in FOLLOW_UPS.md ("From
  the blog's research", seven candidates). Documentation only: link and
  diff checks. Fable 5.2 / high (session metadata).

- **The task box starts a host's own agent** (the user's report, November
  20: "choose an installed executable using its absolute path" over SSH):
  the Tasks rail's task box took its agent, and so its path, from the
  computer the window showed, so a host's task could carry this Mac's
  Claude Code path. It now reads its agents from its project's computer,
  and `runTask` takes the path from there whatever the caller passed
  (`b9fee965`). Private Debug, `test_store_hosts.sh` (new case; fails
  without the fix), renders, fast, observers and sizes exit 0
  (`build/TaskBoxHost/`); one fresh review, no blockers or majors (its
  minor in FOLLOW_UPS). Reaches the work laptop only in a release.
  Opus 5.5 / high (untagged; session metadata).

- **Follow-ups cleared, November 20** (each with its checks in
  `build/<name>/exits.txt`; reviews for code changes, no blockers or majors
  left): `test_store_hosts.sh` links again and runs in `verify.sh app`
  (StoreHosts; the one-name carry-over's checks ran, pass); `test_mcp.py`
  and `test_task_copies.py` updated to one name per task; `noon_status`
  keeps its answer when a copy can't be read, and the long-path note names
  the task's own workspace (XP10Minors); `RuntimeClient.send` captures its
  frame immutably (FrameCapture); two fixtures close a killed client's
  pipes (ResourceWarnings); `>& file` names its file, `>&2-` doesn't
  (BothStreams; the review's major repaired and confirmed). Opus 5.5.
- **XP11's follow-up: shell edits are told** (`1be04fd8` and its review
  edit): a subshell or `$(…)` no longer drops a shell command's earlier
  writes (`(cd api && node server.js) &` after `sed -i` did), and a shell
  write into a task's copy gets its note, both agents. XP11's "no hook
  edit" was by design (watchers record workspace and copy writes). Unit,
  clippy, fmt, agent facts, activity places, Codex activity, task copies
  (its stale one-name wording repaired) and private Debug exit 0
  (`build/XP11Shell/`); one fresh review, no blockers or majors, its minors
  applied or in FOLLOW_UPS. Opus 5.5 (untagged; session metadata).

- **One name for a task and its agent, no numbers** (the user's request,
  November 19): a task and its agent go by the task's name everywhere (your
  Rename…, else the title the agent gives its conversation, else the
  instruction's first line); one Rename… (row, actions menu, token, the
  header's name); no "Agent N" or slot number anywhere (the slot is only the
  colour); other agents are told “<name>” (Codex); a name given to an agent
  before is carried to its task once. Core 702, runtime unit, agent facts,
  coordination, fast, app and private Debug exit 0 (`build/OneName/`); one
  fresh review found four majors (the old-name carry-over lost names; a
  harness and checklist rows left stale), repaired and confirmed.
  The carry-over's harness checks first ran November 20, passing, once
  `test_store_hosts.sh` linked again (now in `verify.sh app`). Acceptance is the user's
  (checklist, "One name for a task and its agent"). Fable 5.2 then Opus 5.5
  (untagged; session metadata).
- **The task box's model and effort** (the user's report and request,
  November 19): picks in the agent menu stick (`110fe579`: it wrote back a
  stale copy and didn't redraw); the agent button reads "Claude Code · opus ·
  high"; and a `/model` or `/effort` in a task's own terminal becomes the
  project's remembered choice for that agent (`agent_choice.rs`: Claude
  Code's effort and Codex's model from hooks; Claude Code's model and Codex's
  effort from their saved settings, a change credited only to the task typed
  in within the 5 s before the file was written; the provider contract says
  how). Checks in `build/ComposerOptions/` and `build/AgentChoice/` (unit,
  runtime suites, both installed-agent checks, fast, renders, private Debug:
  exit 0); one fresh review each, the second's three majors (credit to every
  task, then to any typed-in task, then a long prompt losing the switch)
  repaired and confirmed. Acceptance is the user's (checklist, Effort row).
  Resume still relaunches a task with the options it started with, not one
  switched to in its terminal.
- **Full screen beside the camera, as a setting** (the user's report,
  November 19: full screen left the strip beside the notch black; their
  choice: Noon's own full screen behind a switch, off by default):
  Settings → Appearance → "Use the area beside the camera in full screen";
  on a display with a notch the main window covers the whole display, the
  toolbar beside the notch, menu bar and Dock auto-hidden, no Space of its
  own (`46f36e00`, repair `1a5800b5`; `Atlas/Views/NotchFullScreen.swift`).
  Private Debug, fast and the Settings render exit 0
  (`build/NotchFullScreen/`); one fresh review found one major (the window
  left off screen when its display goes), repaired and confirmed. Acceptance
  is the user's (checklist, "Full screen beside the camera"). Fable 5.2 then
  Opus 5.5 (untagged; session metadata).
- **Noon 0.4.3 / build 8 / RC18 is published: 0.4.2 froze at launch on
  every Mac** (the user's report: "it just freezes and says connecting";
  sampled live, `build/Hang-0.4.2/sample-38402.txt`). The polish pass's
  "Show Noon in the menu bar" bound `MenuBarExtra(isInserted:)` to
  `@AppStorage` in the App struct; SwiftUI writes that binding back on every
  scene update, so the scenes re-ran forever. Fix `45981b89`: the item is
  always inserted (as 0.4.1), the switch is gone, and `check_app_scenes.py`
  (fast tier) fails on such a binding; one fresh review, no blockers or
  majors (its correction and minor applied). 0.4.3 frozen at `801a05e3`
  (the user's word: "Only ship 0.4.3"): 17 upgrades, seven embedded stages,
  fast (92 s) and app (1,708 s) tiers exit 0 on the frozen source; runtime
  tiers, Linux and soak reused from RC17 (Runtime, Core, Terminal and
  Helpers unchanged since `11f0f080`). Notarized (`b05f470d`), stapled,
  Gatekeeper accepted; ZIP SHA-256
  `3b2afe038b3a2c7a645f6e8e6724ba584e596ca7300047f1014ba76710756ec1`; the
  anonymous ZIP and feed are identical and the Ed25519 signature checks
  out. Site `78d9c53` (live HTML identical) and tap `43eae7e` pushed. The
  feed's notes carry 0.4.2's too (0.4.1 copies skip it). Copies on 0.4.2
  can't update themselves (frozen before Sparkle runs): the notes say to
  download by hand. No gate opens the app, so a launch was never checked
  (Waiting on the user).
- **The site has no map picture** (the user, November 19: "just remove
  that pic", after a redrawn one): `map.png`, its figure and its CSS are gone
  (site `3a438a6`, Pages built, live HTML identical, `/map.png` 404); the Map
  section keeps its interactive illustration. `render_map.sh --site` (one
  picture for the website, reviewed, gate renders unchanged) stays on `main`.
- **Noon 0.4.2 / build 7 / RC17 is published** (November 19, the user's
  word: "update the release notes and release 0.4.whatever is next"), frozen
  product `11f0f080` (everything since 0.4.1, the UI polish pass included).
  Apple notarized it (submission `690537c4`), stapled; Gatekeeper accepts it.
  ZIP SHA-256 `49f71226c95223acd2a989d0a9c951b9425fb4a45ac2fc77418e4b64903ec231`
  (40,812,752 bytes); the anonymous ZIP and feed downloads are identical to
  it and the Ed25519 signature checks out against the app's key. Site
  `3cdebb2` (Pages built, live HTML identical) and tap `c5a6938` are pushed.
  Gates (`build/RC17/gates.txt`), all first runs: 16 upgrades, seven
  embedded stages, full regression exit 0 (5,152 s), Linux tier on Debian 12
  / Git 2.39.5 exit 0 (all 44 suites, cleanup included; 12 GB VM and empty
  `/Applications` as RC16), realistic soak exit 0 (worst-task overlay p95
  4.45 s, 0 errors/timeouts/restarts, converged in 0.3 s). One fresh review
  of the notes and evidence: no blockers or majors. Manual acceptance stays
  pending.
- **UI polish pass** (the user's request, November 19: "remove any
  unnecessary elements … make sentences less wordy … warnings or errors …
  improve the settings panel"; `dfff1d7d`, repair `13133039`): Settings is
  four tabs (General, Appearance, Notifications, Workspaces) with new
  settings (menu bar icon, automatic update checks and Check Now, wrap long
  lines, changes side by side, free the workspace after merging); the
  toolbar's Layout menu, the Tasks rail's title and +, the task pane's eye
  icon, text-size menu, 80-column hint and files-changed banner, the row's
  hand glyph, the map header's statistics (now in Map coverage), the
  "Connected" line and the welcome screen's duplicate guide card are gone;
  Help's logs, diagnostics and performance items are under Help →
  Troubleshooting; every message in the views, models and Core is shortened
  (rules in `build/Polish/STYLE.md`; runtime-matched strings and text sent
  to agents unchanged). Checks (`build/Polish/exits.txt`): Core 702, app and
  fast tiers, renders before/after (`build/Polish/before`, `after`) and
  private Debug exit 0; one fresh review found one major (three harnesses
  pinned removed text), repaired and confirmed. Visual acceptance is the
  user's.
  Opus 5.5 (untagged), four copy subagents on disjoint files.
- **PL18c, the last of PL18** (`6b21e2b6`, repair `0e714093`): the title
  bar and toolbar are one compact row; the minimum window is 760 × 600 (was
  1120 × 720); below 852 pt with a task's details open the sidebar closes
  itself, saved layout unchanged, and every way of showing it (⌘0, its
  button, All Tasks, Reveal in Explorer, the guide) makes room by hiding the
  details; New Task's fields and Workspace Cleanup fit the smallest window.
  Core pane tests (13), renders at three sizes and `--accessibility`,
  test_panes, test_workbench, test_layout_workspace, spacing, sizes and
  private Debug exit 0 (`build/PL18c/`); one fresh review found two majors
  (focus modes, other show paths) and a borderline (New Task's cap),
  repaired and confirmed; minors in FOLLOW_UPS.md. Visual acceptance is the
  user's (checklist, PL18c row). Opus 5.5 (untagged).
- **PL18b, the window edge to edge, part two** (`ceb37c3c`, repair
  `044f5082`): a task's header keeps its agent's colour as a top edge (no
  wash); the details pane's blocks and the suggested merge order are
  hairline sections, not cards; Increase Contrast strengthens hairlines,
  secondary text and the selection; Reduce Transparency makes the surfaces
  floating over the map solid; `render_screens.sh --accessibility`. Renders,
  test_panes, map gate, spacing, sizes and private Debug exit 0
  (`build/PL18b/`); one fresh review found two majors (rows' click area; the
  live switch untested), repaired and confirmed. The live switches are the
  user's (checklist, PL18b row). Opus 5.5 (untagged).
- **Workspace Cleanup frees workspaces holding Xcode's package clones**
  (the user's report, November 19: "too many worktrees" with everything
  cleaned that could be). The project sat at iso-code's fixed 20 worktrees,
  and Cleanup kept every workspace whose ignored folder held another Git
  repository outside `.build`/`node_modules`: each build of the app leaves
  `build/…/SourcePackages/checkouts/Sparkle/.git`. `SourcePackages` is now
  a package-manager cache too, for the check and the removal. Automatic
  freeing widens only for a recognised ignored `DerivedData/` holding such
  clones (the review's note; within PL13's rules). Also removed: the
  leftover `~/Developer/atlas-rc` worktree (evidence in
  `build/FromWorktrees/atlas-rc/`). Checks (`build/CleanupPackages/exits.txt`):
  the unit tests, the four cleanup suites, fast and private Debug exit 0;
  one fresh review, no blockers or majors. Fable 5.2 (untagged; session
  metadata), reviewer Opus 5.5 at high effort.

- **Effort, skills in the task box, shorter notifications** (the user's
  request, November 17; plan `~/.claude/plans/create-a-plan-to-proud-cat.md`):
  **EF1** Effort beside Model and Mode (New Task and the composer's agent
  menu; Claude Code `--effort`, Codex `model_reasoning_effort`; remembered,
  kept on Resume; chosen twice refused). **NT2** a banner is
  "Agent 2 needs approval" over "<task name, 60 characters at a word> —
  <project>". **SK0** a skill named in the first message runs, checked for
  both agents against the local stand-in model in the installed-agent
  checks. **SK1** `agent.skills` lists an agent's skills (the project's at
  HEAD, the user's folders, Claude plugins; bounded, `truncated`).
  **SK2** the completion rules (Core). **SK3** the box lists matching skills
  as `/name` or `$name` is typed. Each passed one fresh review after its
  repairs, confirmed by the same reviewer; minors in FOLLOW_UPS.md. Checks:
  per-ticket in the commits and `build/EF1/`, `build/NT2/`, `build/SK0/`–
  `build/SK3/`; app tier, runtime suites (one timing flake, rerun:
  FOLLOW_UPS), fast and private Debug exit 0. Not added to the Linux suites
  (`test_agent_skills.py` until it passes there). Executor: Fable 5.2 /
  xhigh, then Opus 5.5 (session metadata).

- **A tile an agent stands on shows its connections (AL1)** (the user's
  request, November 17): on the whole map, each agent's file shows its
  imports and importers as a pointed-at file's do, quieter (70 %, 30 % while
  one is pointed at), at most 120 lines for all agents together; Settings →
  Map, "Show connections of agents' files", on by default. The lines look
  softer: rounded corners on routes and bundles, a gentle arc for direct
  lines (imports one way, importers the other), dots on the exact ends of
  the file pointed at, a ring on its own tile (`1395373f`, `91679d05`).
  Map harness, render gate, tile probe, screens and private Debug exit 0
  (`build/AL1/`); one fresh review found two majors (draw cost doubled by a
  halo; agents' moves skipped a failure's backoff), repaired and confirmed.
  The 200-line case is about 1.5 ms over the parent on a loaded machine;
  bundles at fit about +1 ms. Opus 5.5 (untagged). Visual acceptance is the user's.
- **No lines between agents on the map** (the user's request, November 17:
  the lines linking tokens of tasks that changed the same files were
  distracting): removed with `CoordinationLink`; the task row, the hover
  card and the tiles' amber rings still say what tasks share. Core
  coordination tests and private Debug exit 0 (`build/MapLinks/`); one
  fresh review, its three doc findings repaired and confirmed. Visual
  acceptance is the user's.
- **Noon 0.4.1 / build 6 / RC16 is published** (November 17, the user's word:
  "do pl19 and then drop new release 0.4.1"), frozen product `ea5f28ff`
  (the launch sprint through PL19). Apple notarized and stapled it; Gatekeeper
  accepts it. ZIP SHA-256 `1f32da43ffd8431538685a2f351ce9e3ec421d0e6b8f8116104e1152d0e2c8b8`
  (40,650,779 bytes); the anonymous ZIP and feed downloads match it, and the
  Ed25519 signature checks out against the app's key. Site `854eefb`
  (Pages built, live HTML identical) and tap `e1be306` are pushed. Gates
  (`build/RC16/gates.txt`): 15 upgrades, seven embedded stages (first run exit
  1, container service stopped; rerun 0), full regression exit 0, realistic
  soak exit 0 (worst-task overlay p95 4.45 s, 0 errors/timeouts/restarts,
  converged in 0.2 s). The Linux tier on Debian 12 / Git 2.39.5 (`linux-result.txt`)
  is under RC15's qualification. The default 1 GB VM stalled, so it was
  rerun with 12 GB. The one failure is the Mach-O-only pre-SM12 archive;
  the workspace-cleanup suite passes there. A fresh review found two majors (a release note
  claiming folder trust as new; the first embedded failure unrecorded),
  both repaired (`52dd82b4`) and confirmed. Manual acceptance stays pending.
- **The task composer is repaired and restyled** (the user's request, November
  17): its height now changes in the same update as the text (a line added
  or deleted made the sidebar jump for a frame, classic scroll bars too), and
  it is a panel-filled card in 13 pt with a truncating placeholder and chips
  that sit together (`0242ce0c`, `c8d6f058`). The editor test, private Debug
  and renders (`build/Composer/`) exit 0; one fresh review found two majors,
  repaired and confirmed. Visual acceptance pending (checklist, "The composer").
- **The public launch sprint is executed, but not all of it** (the user's
  request, November 16: "run the tickets on the backlog. complete them. end
  to end and tested"; [LAUNCH_SPRINT.md](LAUNCH_SPRINT.md), its Status per
  ticket). On `main`: PL0–PL18 (PL18 in part), PL21–PL26, and PL27 (the
  site, pushed on the user's word November 16; Pages built `79aba29`, live
  page checked). Each ticket passed
  one fresh Opus review after its repairs, confirmed by the same reviewer;
  minors in FOLLOW_UPS.md. Final gates on the tip: fast, app and runtime exit
  0 (`build/Chain2/`; earlier tips' in `build/Chain/`), private Debug exit 0;
  per-ticket evidence in `build/PL7/`–`build/PL25/`. Not done or held:
  **PL19** (one row everywhere) is on `main` (`7c730b0b`…`40743e88`) and in
  0.4.1; **PL20** and **PL18** (PL18b, PL18c) are on `main` (November 19);
  **PL28** is the user's. **PL26** was redesigned after its first review (the
  next index copied into the served one by SQLite's online backup in one
  transaction, no rename; deltas kept on the served index; stamps from the next
  one; queued projects marked updating), reviewed again with one major
  repaired (overlays copied by column name); `build/PL26/`. **PL25** ran
  natively (the user's permission, November 16): a debug runtime on Git 2.39.5
  built from source passes the cleanup suites and PL13's, and 2.34.8 is named
  too old (`build/PL25/native-git.md`); on a Debian 12 host (Git 2.39.5)
  the cleanup suite passes in RC16's Linux tier. Real-agent runs (the user's own logins, a few cents
  each): PL22's Stop tests before and after, PL24's Claude Code run. Executor
  and reviewers: Opus 5.5 at high effort (the user's override for the sprint).

- **The map-at-any-zoom sprint is complete** (the user's request, November
  13: "execute all these tickets end to end"; [MAP_ZOOM_SPRINT.md](MAP_ZOOM_SPRINT.md),
  MZ0–MZ12 on `main`, its Status per ticket). Measured by
  `render_map.sh --check` on Noon's own map, excalidraw and cal.com at twelve
  zooms with six made-up agents: Fit covers 82–93 % of the pane (was
  39–54 %); every system of 56 × 23 pt or more is named at every zoom at
  rest, no name over another or over tiles, names kept through glides; lines
  never blink, join boxes at the level drawn and are all drawn or counted;
  a file's own lines on hover or selection replace the ambient file web;
  agents at least 12 pt (dots far out, four then "+N"); zoom from half of
  Fit to 64 pt tiles; Structure cards by size. 21 gates enforced; the gate
  runs in `verify.sh app` on the committed fixture (median of five draws,
  fails past 24 ms). Every ticket passed one fresh Opus review after its
  repairs, confirmed by the same reviewer; minors in FOLLOW_UPS.md. Final
  checks on the tip: render set, private Debug, `verify.sh fast` and `app`
  (`build/MZ12/exits.txt`); per-ticket logs in `build/MZ0/`–`build/MZ12/`,
  the final renders in `build/MZ12/renders/`. Short of the plan: systems
  cover 60–64 % of the map (target 75 %) and tiles 23–30 % (30 %), the MZ4
  trade-off below; a file's 200 lines draw in about 9 ms against the probe's
  8 ms budget (fit alone 7.3–8.6 ms). Visual acceptance pending (the
  checklist's "The map at any zoom" rows). Executor and reviewers: Opus 5.5
  at high effort (session metadata), matching the sprint's tag.

- **The across-projects sprint is complete** (the user's request,
  November 13: "complete it end to end"; [ACROSS_PROJECTS_SPRINT.md](ACROSS_PROJECTS_SPRINT.md)).
  XP0–XP11 are on `main` (`85136d3c`…`bcc7f958`): the map's scope is a set
  of projects (XP1), ticked in the sidebar and toolbar (XP2) and packed by
  computer (XP3); a touch is a place in any imported project (XP4) and the
  token crosses projects (XP5); a task's copies of other projects, with
  their own records, workspaces and branches, through start, stop, resume,
  merge and cleanup (XP6–XP7), reached by the agent through `--add-dir` and
  `ATLAS_TASK_COPIES` (XP8), started from "Also works in" and shown on the
  task's row, Changes and merge (XP9); agents told about copies and the
  projects' own folders, and `noon_status`/`noon_file` across them (XP10);
  three paid real-agent runs (two Claude Code, one Codex 0.169.0) where
  every edit landed in a copy and both merges completed (XP11, the sprint
  file's "As measured with real agents"). Each ticket passed one fresh
  Opus review after repairs, confirmed by the same reviewer. Final checks
  on the tip `bcc7f958`: private Debug, fast and runtime gates exit 0
  (`build/XP11/exits.txt`); per-ticket checks in each commit and
  `build/XP0/`–`build/XP11/`. Visual acceptance (checklist XP2, XP3, XP5,
  XP9, XP10 rows) is pending. Executor and reviewers: Opus 5.5 at high
  effort (session metadata), matching XP4–XP8's tag.
  **Incident (XP0, November 13):** a measurement run accepted Codex's own
  "Update now" prompt and upgraded the globally installed Codex from
  0.167.0 to 0.169.0 (`npm install -g`); not reverted
  (`npm install -g @openai/codex@0.167.0` restores it). The scripts now turn
  Codex's update check off and put refusing package managers first on
  the agents' PATH; XP11's Codex run stayed on 0.169.0.
  `check_codex_hooks_installed.py` passes on 0.169.0 (`build/Codex-0.169/`);
  the upstream review from 0.162.1 is still to do.

- **Folder-import wording is updated:** app pickers, setup/permission errors,
  README, bundled help and next-release guide explain eligible local/SSH folders,
  explicit setup consent, protected/access/size limits and main/Play versus
  published 0.4.0. Mac-only shared text is corrected for host ownership, recovery
  and undo. Website FAQ/start/merge wording is live at `e61263b`; Pages and exact
  live HTML verified, with release version/checksum/requirements/links unchanged.
  App/docs implementation `8eda9809`, docs clarification `51ae1cd6`; final private
  Debug and 16 affected Core tests exit 0. Links/diff/size checks pass, fresh
  review confirms no blockers/majors (`build/FolderCopy/`). Manual UI acceptance
  remains pending. Untagged copy task; model/effort unverified, existing Codex
  override honored. No new app release or production launch was performed.

- **SSH plain-folder setup fix is complete:** implementation `0c7b14a2`. The remote picker now uses remote inspect/setup
  and the shared consent form for plain folders/unborn repositories; paths and
  mutations stay on that host. Cancel returns to browsing; failed browsing
  clears the previous selection. Final private Debug and expanded headless host/store
  integration exit 0; backend setup reports 13 cases, 12 executed and one
  optional 300,000-file stress skip, exit 0. Observer/size/diff checks exit 0;
  fresh review finds no blockers/majors (`build/SSHFolder/review.md`). Manual
  UI acceptance remains pending. No real user host/repository/data/session or
  production app was used. Untagged corrective work; model/effort unverified,
  existing Codex continuation override honored. This is not a new release.

- **Noon 0.4.0 / build 5 / RC15 is published**, November 13, at the user's
  release instruction; frozen product `732fc75c`. SH3–SH8 SSH UI/routing/recovery
  ships. Apple accepted `c95c4c51-01e0-4f37-a325-e2fb95f1413a` after the agreement
  was resolved. Final stapled ZIP, signatures, Gatekeeper and signed updater
  feed pass fresh review. Anonymous ZIP/feed downloads match final bytes and
  Ed25519 signature; fresh extraction passes inventory/signature/staple/Gatekeeper.
  ZIP SHA-256 `a3034f04914216e17929fb89f2fb0ba79034ef4b53efc681aef1946b9cdf1d8f`
  (38,231,841 bytes). Website `7550e66` and independent tap `2ae1c0e` are pushed;
  Pages build and exact live homepage/cask bytes are verified. Release/private
  Debug, 14 upgrades, seven embedded stages, latest provider probes, reviewed
  qualified Mac/Linux regression and realistic packaged-runtime soak pass.
  Soak: 20,000 files/three agents/15 minutes; worst-task overlay p95 4.257 s,
  zero errors/timeouts/restarts; convergence 0.3 s. Original failures, reviewed
  test-only fixture repair/prefix reuse/init reruns/platform skips remain explicit
  in `build/RC15/` aggregates and [HISTORY.md](HISTORY.md). Git 2.39 cleanup is
  explicitly deferred by the user (Known limits), disclosed in release notes.
  Manual UI/real-agent/install/update/performance and macOS14/15 acceptance remain
  pending; public scope remains Apple silicon/macOS27. No production app/user
  session was launched/interrupted. Owned fixture services stopped. Existing
  Codex override honored; exact model/effort unverified.
- **Previous release:** Noon 0.3.0 / build 4 / RC14, frozen `4bc1f6f385`,
  November 10 release instruction; accepted notarization and validation in
  `build/RC14/` and HISTORY.md. Its artifacts remain unchanged.
- **Claude's folders and speed implementation is on `main` through
  `7b429a36`:** FD1–FD3, SP0–SP7 and their repair commits. The old
  "planned" entry was stale. Folder setup, terminal typing and decoding,
  pane drags, row/store observation, task switching, launch and the shared
  animation clock are implemented; the user's Release performance reports
  and hands-on acceptance remain pending. Per-ticket evidence is in
  [FOLDERS_SPEED_SPRINT.md](FOLDERS_SPEED_SPRINT.md) and commit messages.
- **Claude's validation handoff is closed (November 10):** test-only
  repair `a399e8e` fixes SP6's fake-Claude crash on a valid coordination
  note. Fast and runtime gates exit 0 (58 runtime suites, 892 cases
  reported, 26 optional skips; synthetic oracles 18 passed, 12 corpus
  cases skipped). Fresh reviews of SP7's combined repairs and the fixture
  repair found no blockers or majors. Product/build source is unchanged;
  SP7's passing app tier and private Debug evidence were reused. Details
  in HISTORY.md; logs/reviews in `build/Resume-20261110/`. Model/effort is
  unverified; the user's explicit November 10 Codex override was honored.
- **SSH SH3–SH8 implementation is complete, repaired and reviewed.**
  Main now has host authentication/install/recovery, per-computer routing,
  Add Project over SSH, guarded file actions/removal, launch/sleep/wake recovery,
  measured latency/compression and idle-only helper updates. Latest product
  commits: `27f60159`, EOF/fixture repair `f5bbf365`, safe Stop availability
  `d7c1f40b`, fixture follow-up `978bc7fd`. Fresh reviews confirm every repair;
  no blockers/majors remain. Private Debug, 596 Core cases, affected Terminal/
  store/real-OpenSSH probes and fast exit 0. Real Linux proves previous musl
  tasks survive upload/reconnect, update only when idle with baseline/history/
  workspace retained, newer helpers stay running, and spaced-HOME pruning keeps
  running binaries. Both production-profile Linux components pass inventory,
  checksums, size and static/stripped ELF checks; the private app passes strict
  signatures, read-only inspection and real SSH payload smoke. SH7's complete
  100,000-file/80–200 ms report and 3-host/21-task load pass; compression stays off.
  Evidence: `build/SH3/` through `build/SH8/`, especially SH8's
  `final-gates.json`, `integration-gates.json` and `review-confirmation.md`.
  Terminal reports 56 cases with five gated runtime/UI cases skipped; one CLI
  control case then passes separately. Four UI/component cases and all visual/
  real-agent acceptance remain unperformed. RC15 / public 0.4.0 now ships SSH; automated evidence is above.
  No production app or user host/key/repository/data/session was operated on.
  Fixture containers and the owned builder/services are stopped. The existing
  Codex override was honored; exact model/effort unverified.
- **Published:** [Noon 0.4.3](https://github.com/snehith01001110/noon-releases/releases/tag/v0.4.3)
  (RC18, from `801a05e3`, November 19; above), replacing 0.4.2 (RC17, from
  `11f0f080`, the same day; freezes at launch); before them 0.4.1 (RC16, from
  `ea5f28ff`, November 17), 0.4.0
  (RC15, from `732fc75c`, November 13), notarized, with the signed updater
  feed, Homebrew tap and public website; evidence in `build/RC15/` and
  HISTORY.md. Previous public releases: 0.3.0 (RC14, from `4bc1f6f385`), 0.2.0 (RC13, from `05436ed`,
  November 8) and 0.1.0 (RC10, from `d054465`, October 29). Superseded:
  0.1.1 (RC11) and RC12 (its worktree `~/Developer/atlas-rc` was removed
  November 19; the source is `7e682b81`, in `main`).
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
  and AC6 (researched; the user accepted its conclusion: no AC7, no ND2);
  N6 (cal.com's TypeScript configurations: 17,659 → 6,204 unresolved imports, exact edges kept; the
  user accepted the result over the <6,000 target); DB1, AF1, N7–N11; the
  map's polish sprint (UI1–UI11c, FB1–FB3; visual acceptance pending);
  NT1 (notifications); the SSH sprint's runtime side (SH0–SH2 and SH7's
  runtime half); FD1–FD3 and SP0–SP7 (above).
- **The gates:** frozen RC14 source `4bc1f6f385` passes full regression
  and the realistic packaged-runtime soak (November 10), alongside Release,
  private Debug, upgrade, embedded, provider and packaging checks above.
  No hands-on acceptance is inferred. Details in HISTORY.md and `build/RC14/`.
- **CI:** the hosted fast gate runs on pull requests and by hand only (the
  user's decision); GitHub refuses hosted runs until billing is fixed
  (Waiting on the user). The local gate runs before every merge.
- **Pushed as we go** (AGENTS.md): `origin/main` equals `main`.
- **`main` is protected on GitHub** (the user's request, November 16, before
  adding a contributor): ruleset "main protection" (id 27432917) requires a
  pull request approved by the code owner (`.github/CODEOWNERS`, the user),
  re-approval after a new push, and refuses force-pushes and deletion. The
  repository admin (the user, and agents pushing as them) bypasses it, so
  the push-as-you-go workflow is unchanged. Needs GitHub Pro (upgraded).

## Next

**Release decision, November 13:** the user explicitly deferred Git 2.39
cleanup compatibility; 0.4.0 is now published with that limitation disclosed.
**Follow-up:** fix Git 2.39 Workspace Cleanup (Known limits). A unified release
CI pipeline was discussed; implementation was not requested.

Opus 5.5 at high effort is the standing executor/reviewer selection
(November 6). The user explicitly overrode it for this Codex continuation
on November 10, including implementation and fresh review; the active
model/effort is unverified. Each item goes as AGENTS.md says: in a
Noon task, the task's own workspace (outside Noon, a worktree from
`main`), checks, one fresh review (the model selection or its explicit
override), merge, push, then update the Play checkout without launching it.

**The blog's first post** ([BLOG_SPRINT.md](BLOG_SPRINT.md), the user's
request of November 20; **[Opus 5.5 or Fable 5.2, high+]**): ready to
execute, beside the list below, since it touches only the website
(`snehith01001110/theNoonLight`, in a worktree at `~/Developer/noon-site-blog`).
Read its "For the executor", then BL0 (the site holds a blog) and BL1 (the
ledger of every number), in either order; then BL2 (the text), BL3 (the
page), BL4 (one fresh fact-check) and BL5 (the user reads it; the push
waits for their word).

0. **The terminal sprint** ([TERMINAL_SPRINT.md](TERMINAL_SPRINT.md),
   approved November 19; **[Opus 5.5 or Fable 5.2, high+]**): typing and
   output that never wait for a disk, after the user's slow SSH terminal.
   **Done** (`7e51226d`): TP0, TP1, TP3, TP4, TP5 and their repairs, each
   reviewed and confirmed (the closing gates' partial runs found two more,
   repaired: the client's reader on its own thread, held input for agents
   reading slowly); TP2, TP6, TP7 not built (the sprint's Status); TP8
   waits for a Release report. The full regression (runtime, app, Linux
   tiers) was stopped at the user's word ("why is this taking so long")
   and runs with the next release candidate, as AGENTS.md's release
   checkpoint: add `test_runtime_health.py` and `test_output_ring.py` to
   `scripts/linux/suites.txt` once they pass there (they passed in the one
   Linux run that reached them). `server.rs` is at 3,303 of 3,310 lines and
   `RuntimeClient.swift` at its 1,000: split before adding.
1. **The rest of the public launch** ([LAUNCH_SPRINT.md](LAUNCH_SPRINT.md)'s
   Status): every agent ticket is on `main` (PL18 complete with PL18b and
   PL18c, November 19); visual and keyboard acceptance of PL18–PL20 is the
   user's. Any release waits for the user's word; PL28 is the
   user's own walk-through.
2. **Codex's upstream review is done through 0.169.0** (November 19:
   nothing Noon reads changed; `build/CodexUpstream/review.md`). Next, the follow-ups the across-projects sprint left
   in FOLLOW_UPS.md (XP11's combined shell command is done, November 20). The sprint itself is done; its acceptance is the user's.
3. **The SSH sprint, SH3 onward** ([SSH_SPRINT.md](SSH_SPRINT.md): read its
   Status, then the ticket; **[Opus 5.5 or Fable 5.1, high+]**, covered by
   the standing override): SH3–SH8 implementation and reviews are complete.
   The user performs SSH visual/real-agent acceptance from Play (the checklist's
   Hosts over SSH rows). Agents do not repeat implementation or launch the app;
   RC15 / 0.4.0 is published; hands-on acceptance remains pending.
4. **Folders and speed acceptance**
   ([FOLDERS_SPEED_SPRINT.md](FOLDERS_SPEED_SPRINT.md)): FD1–FD3 and
   SP0–SP7 are implemented on `main`. The user checks the folder setup
   sheet and supplies the Release reports from Play before performance
   targets or visual acceptance can be marked passed. Remaining review
   minors are in FOLLOW_UPS.md; do not repeat the implementation tickets.
5. **Left of the map's polish sprint, waiting on the user** (TICKETS.md):
   UI11 item 4 is answered by MZ8 as shipped (delete its section when the
   user accepts decision 1), and one trade-off from UI10 in FOLLOW_UPS.md (free collapsed
   projects' whole-map state; the other two, Changes polls off screen and
   concurrent decoding, are SP4 and SP2 of item 3).

App files sit at their size limits (N9): split before adding (new Swift
files need entries in `atlas.xcodeproj/project.pbxproj`; the last ids used
are `F…090`/`B…090` for files and `A…021` for groups and phases), and stage
`scripts/file_sizes.txt` lowerings only for the files being committed.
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
  engine for every language (the map sprint, N6 and N7–N8 landed),
  truthful under load (landed). CG5 stays out.
- **How agents learn about each other** (AC_SPRINT.md): agents never
  message each other; Noon tells each agent what the others do, from
  observed facts, through the hooks it already has (a brief at session
  start, a delta at each prompt, a one-line note when it touches a
  contested file), and answers three read-only MCP tools on demand. Facts
  first and only: the user accepted AC6's conclusion (November 6,
  `build/Agents/ac6-research/CONCLUSION.md`): no intents or claims (AC7), no
  holding or denying edits (ND2); the facts stay information, made
  accurate (AF1).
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
  subagent; the standing override above covers TICKETS.md and
  SSH_SPRINT.md. ACROSS_PROJECTS_SPRINT.md's tag also lists Fable 5.2 (its
  author's suggestion; the user can narrow it).
- **Across projects** (ACROSS_PROJECTS_SPRINT.md, November 13): the map's
  scope is a set of projects; a touch is a place (project, which checkout,
  file); a task's copy of another project is a task record of its own with
  its own workspace and branch, declared when the task starts; `iso-code`
  and the ownership checks don't change; Noon shows and tells, never
  blocks, when an agent edits a project's own folder.

- **The public launch** (LAUNCH_SPRINT.md, November 14): the launch is for
  developers already running agents in a terminal, and leads with the map;
  Noon does itself what is mechanical and certain in Git and hands the
  agent what needs judgement as a message the user sends (pasted, never
  sent for them); a setup command is the user's own and never read from
  the repository; one cleanup proof, which automatic freeing only narrows;
  Noon never stops an agent to free its workspace; a task's local branch
  stays `atlas/<id>` and the readable name is the pushed one; no GitHub
  API, token or `gh`; internal names that tools read stay.

- **The map at any zoom** (MAP_ZOOM_SPRINT.md, November 13): each box
  decides what it draws from its size on screen (far, systems, frames,
  files); text is 10 pt or absent and never over tiles; what is too small
  is drawn as part of its container; connections are drawn at the level
  the boxes are; the check is an off-screen render, never a screenshot.

**Future releases still need explicit instruction.** RC18 / 0.4.3 build 8
is published (November 19), after RC17 / 0.4.2 build 7; before it RC16 / 0.4.1 build 6 (the default Linux-tier VM needs `-m 12G`; see `build/RC16/`).
Before it, RC15 / 0.4.0 build 5
is published. Raise the build for the next candidate (Sparkle compares it).
Use `scripts/release/` and `docs/RELEASE_PACKAGING.md`, preserve the old
runtime upgrade probes, freeze/check/notarize, publish ZIP and signed feed
as the latest release, then update the website and matching tap checksum.
Site is `snehith01001110/theNoonLight`, tap is
`snehith01001110/homebrew-noon`. Verify anonymous download/signature and
Pages/live content. Pending manual acceptance stays recorded, never assumed
passed. Do not expand macOS claims to 14/15 before second-Mac acceptance.
The app carries the Linux host runtimes from 0.3.0: the release
Mac needs zig and cargo-zigbuild (a Release build fails without them), and
SH8's `scripts/release/` checks validate both Linux payloads and exercise their
extracted-resource SSH smoke when a container runtime is installed. Preserve
all new-candidate checks and manual pending items when a release is authorized.

## Waiting on the user

- **Agents' tokens, acceptance:** from Play, the checklist's "Agents' tokens
  at any zoom" row: zoom from half of Fit to the closest with a few agents
  working and one waiting; say if the mark (16 pt, cream border) or the tag
  should look different. The off-screen gallery is
  `build/MapTokens/screens/map-tokens.png`.

- **The blog (BLOG_SPRINT.md), yours to decide; none of it blocks BL0–BL4:**
  - **The post can't say Noon's notes prevent conflicts.** Noon's own runs
    didn't show it (8 of 17 conflicted with the notes on, 4 of 7 without).
    As ticketed it argues this is the best trade among the alternatives,
    with the numbers, that result included. Say if you want another angle.
  - **Decisions taken for you** (its "Decisions taken for the user"): the
    first post's subject; the series' name, "Design notes"; Claude Code
    and Codex named with their measured behaviour; no roadmap in the post;
    one "Blog" link on the home page; an Atom feed and nothing else.
  - **Whether an agent may render the blog pages off screen** (a headless
    browser, no window) to check the layout. Until you say, the looks are
    yours from the local preview.
  - **At the end (BL5):** read the preview, pick the title, and say
    "publish".
  - **Noon itself:** seven candidates the research suggests are in
    FOLLOW_UPS.md ("From the blog's research"). The strongest: tell
    running tasks what a merged task changed. Say which to ticket.

- **One name per task, acceptance:** from Play, the checklist's "One name
  for a task and its agent" row: no "Agent N" anywhere, Rename… changes the
  name everywhere, empty goes back to the agent's own title.

In the order that unblocks the most:

- **The slow terminal over SSH, fixed on `main` (the terminal sprint):**
  reproduced on the SSH fixture (20 ms commits and four busy agents: 10 s
  echoes) and fixed (92 ms; locally 17 → 0.4 ms). It reaches the work
  computer only in a release, on your word, and its helper updates when
  that computer runs no task. From Play: type in a local task (it should
  feel instant). Decisions taken for you (say if any should change): a
  power cut on a computer can lose about the last five seconds of terminal
  output and activity records; no typing prediction; no warning about a
  slow disk (TP7: the disk no longer reaches typing).
- **Full screen beside the camera, acceptance:** from Play, turn on
  Settings → Appearance → "Use the area beside the camera in full screen"
  and press the green button on the built-in display (the checklist's row):
  no black strip, no toolbar button under the notch, Exit puts the window
  back. Say if it should become the default.
- **0.4.3's launch:** press Play (it builds 0.4.3's fix) and confirm the
  window gets past "Connecting…" and the menu bar icon shows; nothing
  automated starts the app.
- **A launch check in the release gates (decision):** 0.4.2's freeze passed
  every gate because none opens the app. Proposed: start the signed
  candidate with throwaway data, confirm it gets past "Connecting…" with
  the CPU settled, then quit, about two minutes. AGENTS.md denies agents
  launching the app, so it needs your permission. Also proposed (asked
  November 19, "why does releasing take so long"): reuse a gate when what
  it tests is unchanged, run the full regression and soak on `main` ahead
  of a release, run the soak beside the regression, and profile the
  86-minute regression.
- **UI polish, acceptance:** from Play, open Noon → Settings… (its four
  tabs and the new switches) and look over the main window, sheets and
  messages for anything now too terse or missing; say what to bring back.
- **Agents' files on the map (AL1), acceptance:** from Play, with an agent
  working, its token's tile shows that file's lines; pointing at another
  file brings that one forward; Settings → Map turns it off. Say if the
  new line look (arcs, rounded corners, dots, the ring) or the defaults
  (on, 70 %, 120 lines) should change.
- **The public launch, yours to do or decide** (LAUNCH_SPRINT.md):
  - **Optional for the launch:** issue templates in `noon-releases`, a
    recording of sixty to ninety seconds for the site (PL27). Support mail
    goes to the user's own Gmail for now (the user's decision, November 16;
    the app, Help, the install guide and the site); a mailbox at
    thenoonlight.com would need the domain's DNS (GoDaddy).
  - **Decisions taken for you in the tickets; say if any should change:**
    Noon pastes a prepared message into the agent's input and never sends
    it (PL11); Commit and Merge… reaches merged in two clicks, freeing the
    workspace is off until ticked and then adds a third (PL10); automatic
    freeing is off until you choose, then waits the days you choose, never
    stops an agent, and keeps any workspace holding an ignored file Noon
    doesn't recognise, a program working in it, or no commits of its own
    (PL13); pull requests open in the browser with no GitHub sign-in in Noon
    (PL12); a project's setup command is never taken from the repository
    (PL3); the spacing scale's starting values (PL17); Stop keeps shared
    servers an agent started (ssh, watchman, gpg-agent, tmux…) and names
    them (PL22); an editor outside Noon holding unsaved text without the
    file open can't be seen before an automatic freeing (PL13).
  - **At the end:** the launch walk-through (PL28), about ninety minutes
    on the candidate build.
- **The map at any zoom, acceptance** (MZ0–MZ12 on `main`; Play builds
  them): the checklist's "The map at any zoom" rows (far, systems and frames,
  tiles and names, lines, a file's lines, agents, zoom, Structure with
  VoiceOver), on this repository and cal.com. The renders of what each zoom
  should look like are in `build/MZ12/renders/`.
- **The map at any zoom, one trade-off for you (MZ4):** the whole map fills
  the window (82–93 % of the pane at fit, was 39–54 %), but connected systems
  sit further apart (+41 % on Noon's own map, +19 % excalidraw, +47 %
  cal.com, weighted distance over the map's size); packing in rows keeps
  them closer but fills only 59–75 %. With the room MZ5a adds, systems cover
  60–64 % of the map against the ticket's 75 %, and tiles 23–30 % against
  30 % (reported by the render gate, not enforced). Kept: the filled window.
  Say if close neighbours matter more, or if the room should shrink.
- **The map at any zoom, five decisions taken for you, as shipped**
  (MAP_ZOOM_SPRINT.md, "The decision"): file-to-file lines only for the file
  you point at or select (MZ8; also UI11's open question); likely
  connections told apart by a second colour, not faintness (MZ2); a system
  holding one frame is one box with one name (MZ3); far out a small system
  is a plain block (MZ5); zooming out stops at half the fitted size (MZ10).
  Say if any should change.
- **Across projects acceptance** (XP1–XP11 are on `main`; Play builds
  them): the checklist's XP2, XP3, XP5, XP9 and XP10 rows: tick projects
  on the map, several projects packed, a token crossing projects, a task
  started with "Also works in" (its copies on the row, in Changes and
  merged), and what a task with copies is told. The four decisions taken
  for you (ACROSS_PROJECTS_SPRINT.md, "Decisions taken here") are what
  shipped: copies ticked at the start and remembered per project; copies
  as separate folders, not arranged like the originals (`../backend`
  doesn't reach one; the agent is told where they are); Claude Code loads
  the copies' `CLAUDE.md`; Noon tells, never blocks, an edit in a
  project's own folder. Say if any should change.
- **Folders and speed acceptance:** the folder-setup checklist and the
  Release performance reports from Play (FOLDERS_SPEED_SPRINT.md, the
  two-minute routine and bars). All FD/SP implementation is on `main`;
  offline harness numbers do not prove the user's on-screen performance.
- **SSH hands-on acceptance:** SH3–SH8 are implemented and reviewed. From Play,
  add a real Linux host through SSH's own prompts; run Claude Code/Codex there;
  check Changes, Merge, Files, Git, maps, reconnect/quit/relaunch and helper-update
  words, using the checklist's Hosts over SSH rows. Automated evidence uses private
  Linux hosts and shell/provider stand-ins. No visual or real-agent pass is inferred.
  The seven product decisions in SSH_SPRINT.md were implemented as planned.
- **Effort, notifications' wording, skill suggestions (EF1, NT2, SK3):** from
  Play, the checklist's Effort (EF1), notification (NT1/NT2) and "Skills in
  the task box (SK3)" rows: a task at high and xhigh effort; a banner reads
  "Agent N needs approval" over the task's short name and project; typing
  `/` (Claude Code) or `$r` (Codex) lists your skills, Return uses one, the
  task runs it. Decisions taken for you, as shipped (say if any should
  change): Effort lists low to max for both agents, Codex's `ultra` through
  Other options; Noon reads your skills' names and descriptions where the
  task runs and keeps none; not listed (typing still works): built-in
  commands, Codex's plugin skills, Claude Code's project-scoped plugins,
  skills only in "Also works in" projects; map systems chosen for a task
  are added after your text, so they become a skill's arguments.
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
     Resume, Changes, Merge, the shared tiles and the forecast. Also yours:
     whether Noon records Claude's folder trust for its own task workspaces
     (AG-R4b says what to press).
  4. **The rest of the [checklist](UI_ACCEPTANCE_CHECKLIST.md)**, including
     several agents typing at once, Resume, Workspace Cleanup, Noon's look,
     and the rows not yet seen: map progress and Cancel (P0.8), Save
     Diagnostics (P0.9), the map's status lines (P0.4, SF1, P0.12), each
     task's changed files lit and agents' tokens on tiles (LM9a, LM9b), the
     coordination line and the hover card's warnings (CO4a), the amber
     rings and frames (CO4b), and the forecasts and the Coordination
     popover (CO5).
  5. **Install:** the notarized ZIP on a clean Mac (Gatekeeper, no Command
     Line Tools: Install Command Line Tools and Rescan; no agents
     installed), then add a project and run a task; install and upgrade
     keeping project and task history; the first real Sparkle update from
     0.1.0, 0.2.0, 0.4.0 or 0.4.1 to the now-published 0.4.3 (0.4.2 can't update itself). Remove an old Atlas.app first (one bundle id).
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
- **P1.14c, removing the rest of the legacy graph:** still a decision (you
  accepted P1.14b on November 16 and PL5 removed New Task's area picker). It
  removes the legacy area inspector; the legacy graph's types are shared with
  the canvas's connection filter.
- **Rust pinning (P0.10):** whether to pin Rust locally with
  `rust-toolchain.toml` (rustup would download 1.94.1 beside `stable`
  before the next build, Play's included).
- **The 20-worktree limit (decision only):** the stale workspaces are gone
  (November 20, below), so the project holds 5 worktrees. The limit of 20 is
  fixed inside iso-code and counts every worktree of the project, yours
  included; raising it means a change in ISO-Framework and a push there,
  which waits for your word.
- **Stale task workspaces removed by hand** (the user's request, November
  20): 13 archived Atlas tasks' worktrees and 2 tigermonkey ones were
  removed with `git worktree remove` (about 105 GB), and dead entries
  pruned in paloma and snehithnayak.github.io. Nothing was lost: branches
  are kept; uncommitted edits (`8a4aefe2`, `ce8dcbb0`, `cb6b8682`,
  tigermonkey `2ea34982`) are commits under
  `refs/backup/worktree-cleanup/<id>` (each verified against its working
  tree) and patches in `build/FromWorkspaces/`; `7135591b`'s unmerged
  `003ac30` (named capsules) keeps its branch and a backup ref; `8eb0ff31`'s
  two commits were already in `main`; tigermonkey `2d8221f5`'s commit is on
  its `origin/main`. Each workspace's `build/` logs (not derived data or
  fixtures) are in `build/FromWorkspaces/<id>/`. Noon still lists these
  archived tasks, but their folders are gone: Workspace Cleanup can't
  clean them, and they block Remove All Atlas Data (Known limits).

## Known limits

- **Skill suggestions (SK1–SK3, November 18):** listed only from a runtime
  with `agent_skills_v1` (an older host helper lists none); a project's skills
  as committed at HEAD (an uncommitted skill isn't in a new workspace, so it
  isn't offered); at most 300 skills, 1 MiB of project files and 2 s, past
  which the list is cut; answers kept 30 s, so a skill added meanwhile shows
  late; Codex's `$` needs a letter after it, and Claude Code's `/` only at the
  very start (where Claude Code runs it). Whether Escape still cancels New
  Task with no list showing isn't checkable headless (the shortcut is the
  same as before).

- **Git 2.39 cleanup (PL25, November 16):** a Git before 2.42 gets Noon's own
  superset of the configuration and attribute files Git reads (the safeguards
  unchanged); tested by forcing that path on this Mac's Git and natively with a
  runtime on Git 2.39.5 built from source (the workspaces themselves made by
  this Mac's Git); and in RC16's Linux tier on Debian 12's Git 2.39.5. A computer whose Git is older than
  2.39 is told so when it connects (`git_too_old`); Ubuntu 22.04's 2.34 is
  below it. Shipped in 0.4.1; 0.4.0 refuses on 2.39.
- **A task's copies (XP6–XP8, November 13):** a copy's Git activity (the
  status sampler, Trace2) isn't observed, only its writes and the agent's
  hook-reported reads and edits; copies are prepared one after another, so
  a task with several large projects starts later; a copy has no process
  of its own (requests only a process takes are refused for it).
- **Work in other projects (XP4, November 13):** a runtime or app from
  before XP4 can't read the activity of a runtime that recorded work in
  another imported project (an `outside` record now names a file), as with
  N10 and N11: run older builds on their own data folder. Outside the task's
  workspace only what a hook names is seen (Claude Code's file tools, both
  agents' plainly written shell reads and redirects, Codex's patches), only
  in imported projects, and a shell command only in projects' own folders
  and Noon's task workspaces; terminal providers aren't seen there. Measured with real agents (XP11): Claude Code in auto mode made
  its edits in one shell command that also ran the server; since November 20
  the edits before a subshell or substitution count (they were dropped), so
  in a project's own folder they get their note and `outside` record (in
  the task's workspace and its copies the watchers see every write).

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

- **Hosts over SSH:** Linux x86_64/aarch64 support is implemented in main, with
  real aarch64/OpenSSH fixtures and both cross-built payloads checked. Manual
  UI/real-agent acceptance remains pending; 0.4.0 is published. Owned
  Apple-container test services are stopped; restart them for future SSH fixtures.
  Debug without zig/cargo-zigbuild warns and carries an empty host manifest;
  a signed Release requires both tools. The 13 Linux-suite skips in
  `scripts/linux/skips.txt` and their reasons still stand; RC15 Linux/runtime/app regression and packaged-runtime soak are complete
  with the reviewed qualifications in State.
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
- **Full screen beside the camera (November 19, opt-in):** Noon's own full
  screen stays on the current desktop (no Space, no Split View); dragging
  the window's edge while in it resizes it without leaving it; the green
  button's hover menu (tiling) is still macOS's.
- **Appearance:** dark only (`AtlasApp.swift`, `preferredColorScheme`).
  The window needs 760 × 600 pt (PL18c; was 1120 × 720).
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
- **Stop and what the agent started (PL22, November 16):** Stop ends what was
  in the agent's tree and session at Stop, and any other process the
  supervisor recorded (each fork on macOS, the tree every 500 ms, the task's
  marker descriptor, the environment on Linux) only when it works in the
  task's workspace or copies and isn't a shared server (ssh, watchman,
  gpg-agent, tmux…), which are kept and named on the task. Missed: a daemon
  whose middle process exits the instant it forks. Measured with real agents
  (`build/PL22/`): Claude Code's detached command outlived Stop before, ends
  after. Not run: the SSH fixture.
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
- **Output storage (TP1):** a helper killed outright can lose its last
  200 ms of terminal output; a power cut on its computer, about the last
  five seconds of output and relaxed records (a synced write follows them
  within 5 s). TP3: work records reach other connections (the MCP server,
  the hooks' notes) up to 200 ms after the loop saw them. Task
  records, workspaces, merges and cleanups keep full durability.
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
  A Back fit that pans far can start its pan fast. SP3 holds the map's
  size during divider drags and refits at rest (hands-on acceptance pending).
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
- Recovery copies, deleting unmerged work (automatic cleanup of merged
  work is no longer deferred: PL13).
- Running local agents after Atlas fully quits (tasks on an SSH host keep
  running: SSH_SPRINT.md), macOS and Windows hosts, automatic task
  decomposition, test-result ingestion.
- Accounts, billing.
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md; check the branch and `git status`, and
   preserve edits you didn't make.
2. Do the user's newer request, else the first open item in **Next**.
   Check the model (AGENTS.md's model check) against the item's tag. Define
   the result and its checks, implement on a task branch, run the affected
   checks and a private Debug build, get one fresh review, then
   fast-forward and push `main`.
3. Update the Xcode Play folder (CLAUDE.md), then **State**, **Next**,
   **Waiting on the user** and **Known limits** here: replace what
   changed, move finished detail to HISTORY.md, don't append history.
