# Atlas worktable — release first

This is the authoritative backlog and resume point. It replaces the old all-features campaign queue. [AGENTS.md](../AGENTS.md) defines execution rules; [release status](RELEASE_STATUS.md) separates available behavior from release acceptance. Historical tasks/evidence remain in the [campaign archive](WORKTABLE_CAMPAIGN_ARCHIVE.md), original handoffs and [work log](WORKTABLE_LOG.md). Do not replay their old next actions.

## Confirmed release scope

The sequential scope interview is complete. Target: a public, limited-feature release, likely used by friends first. Release as soon as the required gates below pass; no unsupported readiness percentage or date.

| Decision | User answer / scope |
| --- | --- |
| Audience | Q1 B: public release; unfinished optional features can wait. |
| Cleanup | Q2 B: safe manual cleanup of finished agent workspaces must ship. |
| Providers | Q3 B: officially support Claude Code and Codex. Gemini CLI/OpenCode remain experimental terminal options. |
| Agent versions | October 14: "we should always support the latest codex and claude version", then "i want us to support the latest versions as they get released". Version checks are minimums, never exact lists. Codex: 0.160.0 or later while its help keeps the options Atlas passes, with hooks (structured activity) whenever `features list` reports them stable; hooks are trusted once, not per task. Claude Code has no launch gate. New Codex releases are checked with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`. Integrated `74e61ec` and `0accf56`. |
| Hardware | Q4 A: Apple Silicon only. Intel is deferred. |
| Deletion | Q5 B: permanent workspace deletion after explicit confirmation; no recovery copy. Refuse running agents, unmerged changes and unsaved files. |
| Distribution | Q6 A: signed, notarized direct download. Mac App Store is deferred. |
| Signing access | Q7 A: user reports Apple Developer membership and working signing/notarization on this Mac. Final artifact is not yet verified. |
| macOS | Q8 A + future versions: current Mac baseline, observed `27.0.1` via `sw_vers`; maintain compatibility with future versions as they become available. Older releases are deferred. Future versions are not pre-verified. |
| Responsibilities | Agent owns backend development/builds. October 12 user authorized a bounded agent release/UI test pass, handing blocked checks to them; no GUI test-framework work or production interruption. |
| UI quality (overnight) | October 14, later: the user asked to "make sure the entire UI for the application is as good as it can be". Agents review the application and keep making iterative improvements and fixes that do not need immediate oversight. This widens the earlier blockers-only choice to include UI polish. Each change is still bounded, tested, built and given one light fresh review. Screenshots and app automation are denied in this environment, so visual acceptance stays with the user. No push, publication, production launch or notarization. Plan: [UI_PLAN.md](UI_PLAN.md). |
| Agent activity on the map | October 14, after the user's own test run: show reads made with shell commands for **both** Claude Code and Codex, and briefly highlight the system being read ("Commands + live highlight"). Only plain, literal commands count; the command is never stored. One card per agent. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| Release polish | October 14: **blockers only** before the final build. That means the task-start timeout, missing Git, Claude and Codex detection with Rescan, replacing developer-only error text, license notices, curated bundled docs and a simple app icon. A unified provider picker, terminal text size, a first-run checklist, support diagnostics and About/Help wait until after release. |
| Systems map | October 12 second review: the map is redesigned in place (no old/new toggle); the legacy area editor and declared roles are removed at SM13 after confirmation; agent overlay ships in Checkpoint A; priority stacks are Python + Compose, TypeScript/Node and Swift + Rust; **v1 release waits for map Checkpoint C**; SM tickets are implemented and independently reviewed by Claude Opus 5.5 / high. |

Keep the existing project/task/terminal/diff/merge/map features. The October 12 user request now authorizes a thorough UI revision, including layout, typography, map/keyboard interactions and actionable errors; it supersedes the earlier visual-polish deferral. The subsequent October 12 interview authorizes thorough local systems-map research and planning, superseding the earlier diagram-planning deferral; implementation has not started. Keep additional provider features outside v1. Fix actual blockers and the user's reported UI defects. Preserve the native app, Rust runtime, ISO, terminal and existing identities/baselines.

## Now
- **October 16, iso-code is a pinned dependency on the ISO repository (IS1–IS3, IS5): integrated.**
  - **The user's request:** finish the iso-code agent's unfinished work and
    put everything on origin/main; the user chose "Push ISO, finish IS2".
  - **IS1 (by the Atlas agent, checked here):** ISO `cargo test --workspace`
    296 pass (4 ignored), clippy `-D warnings` and fmt clean. Its source
    differs from the vendored copy only by the planned renames
    (`create_atlas` → `create_owned`), feature gates and about 13 reworded
    error messages that nothing in Atlas matches; some can surface as
    runtime errors (for example "Owned worktree branch already exists…"). Pushed `owned-worktrees-0.2.0`
    and tag `v0.2.0` to github.com/snehith01001110/ISO-Framework.
  - **IS2:** `Runtime/Cargo.toml` pins
    `rev = "f93cdd16939094baab5fb91669ce5744b4adc26d"` with default features
    off; the lock records the Git source. `Runtime/vendor/iso-code` and
    `Runtime/vendor/provenance` are deleted; two call sites renamed;
    `verify.sh` no longer tests the vendored crate; notices regenerated
    (iso-code 0.2.0). The agent's uncommitted attempt pointed at a local path
    and was redone; its docs were kept.
  - **Model check:** Opus 5.5 (session metadata), effort not reported. No tag.
  - **Checks:** Rust 365 + 1 before the merge with main and 368 + 1 after
    (`--locked --offline`), clippy, fmt; runtime 58, ownership 15, reconciliation 47, adoption 58,
    incomplete 39, cleanup preview 29, commit 8, full 15, integration 41,
    operation lock 2 (skips as before), run before the merge with main;
    the Debug build and codesign after it. Logs: `build/IS2/logs/`.
  - **Review:** one fresh light review: PASS (`build/IS2/review.md`). A
    first build on a new machine fetches iso-code from GitHub.
  - **Waiting on the user:** merge ISO's `owned-worktrees-0.2.0` into ISO's
    `main` (merge commit or fast-forward, not squash), so the pinned commit
    stays reachable if the branch is ever deleted.
  - **RC1 must be rebuilt:** the runtime's dependency changed.
- **October 16, terminals stay responsive with several agents: integrated.**
  - **The user's report:** with four agents running, no terminal took typing,
    though the rest of the app worked. They want several agents on different
    projects at once.
  - **The cause:** `atlas-runtime serve` sat at 99% CPU; 2,578 of 2,610
    main-thread samples were in `append_output`, whose retention query
    summed the session's whole retained history on every chunk (~18 ms at
    Codex's 19,000 tiny chunks). Keystrokes share the control loop's queue,
    so they waited behind those writes and the app's local timeouts gave up.
  - **What changed:** retention keeps a running total per session in
    memory (no schema change, so older builds still open the data); the
    supervisor merges reads drained together (32 KiB, under the frame
    limit); the server stores a task's output every 40 ms or 64 KiB, and
    always before its next state change, a read of its output, and requests
    that change or remove tasks; `session.output` pages carry up to 256 KiB
    with a `more` flag. A runtime killed outright can lose up to 40 ms of a
    task's output.
  - **Model check:** Opus 5.5 / Fable 5.1 (session metadata); effort not
    reported. No tag.
  - **Checks:** Rust 368 + 1 (3 new: retention vs the old rule across
    reopen and deletion; flat cost over 20,000 appends, where the old query
    took 15.8 s for the last 1,000; paging), clippy; runtime 59 with a new
    live test (four streaming tasks while typing: fails on main's runtime at
    p95 1.1 s, passes with the fix), integration 41 (2 skipped), Core 264,
    Terminal 31; the Debug build and codesign. Logs: `build/OutputBatching/`.
  - **Review:** one fresh light review: PASS (`build/OutputBatching/review.md`);
    two minor notes applied (resume-failure flush, protocol wording).
  - **User-owned (pending):** run several Claude Code and Codex tasks at once
    and type in each terminal while they stream.
  - **RC1 must be rebuilt:** the runtime changed.
- **October 16, every agent sharing a map system keeps its own token: integrated.**
  - **The user's report:** a second agent on the same system became a
    numbered circle; they want both visible.
  - **What changed:** every agent gets its own capsule in one row along the
    system's top edge, in agent-number order, sharing its width. Below 180 pt
    the file name goes, below 56 pt the name (tooltip and VoiceOver keep it),
    leaving the colored dot; capsules are at least 24 pt, and an overfull row
    extends evenly past the system's sides (about six or more agents on a
    160 pt port). No numbered discs or `+N`. Written by an Atlas agent
    (`003ac30`), finished in this session. [Handoff](AGENT_TOKEN_LABELS_HANDOFF.md).
  - **Model check:** the agent's parent model was unverified; the repair is
    Opus 5.5 (session metadata), effort not reported. No tag.
  - **Checks:** focused presence tests 10 (including 1–8 agents on 160, 220
    and 280 pt systems never rising above the edge line); the map controller
    harness; the Debug build and codesign. Logs: `build/Capsules/`.
  - **Review:** FAIL with 1 major (wrapped rows rose up to 195 pt and covered
    the system above, edge labels or the project title), repaired by keeping
    one row (`cfa4c52`); confirmation PASS (`build/Capsules/review.md`).
  - **User-owned (pending):** seeing two to four agents on one system. Review
    notes for that check: names truncate between about 56 and 85 pt next to a
    state glyph; the approval and error glyphs hide below 56 pt (the Tasks
    list and badges still show attention); capsules resize when an agent
    joins or leaves.
- **October 16, Codex map token activity: repaired and reviewed; integrated.**
  - **User report:** Codex's token neither moves nor glows during tasks;
    Claude Code's does. The running Codex tasks' read-only metadata showed
    `codex_terminal`, with no agent activity state. No transcript was read.
  - **Reproduced:** three successful 200 ms startup probes exceed the old
    450 ms shared budget, selecting the terminal fallback that the app caches.
    Historical startup timing is unknown; installed Codex 0.162.1 supports hooks.
  - **Changed:** a bounded two-second hooks check; managed terminal fallback
    is rechecked at submission in both launch paths. The selected integration
    stays fixed through pending-launch retries. A changed observation-off/custom
    choice is rejected while a prior launch is pending, preserving explicit intent.
    Existing running tasks and
    explicit unobserved/custom launches are preserved; hook trust stays normal.
  - **Source:** `ca1a7f6`, retry repairs `ba0d438` and `38bd112`;
    reviewed and integrated into local main by fast-forward.
    Standing campaign GPT-6.1 Sol / High override applies; parent selection
    unverified. Fresh GPT-6.1 Sol / High reviewer requested with no inherited chat.
  - **Checks:** Rust Codex 21; Python Codex 16 pass + one absent archive skip;
    installed Codex local-model hook/trust/working/read/review check; Core 29
    plus five final launch/choice checks (including the observation-off repair);
    Clippy, fmt; private Debug build
    and deep/strict signature verification. See [handoff](CODEX_MAP_ACTIVITY_HANDOFF.md)
    and `build/CodexMapActivity/` for exact commands and retained limitations.
  - **Review:** fresh independent GPT-6.1 Sol / High PASS at `38bd112`.
    One P2 (observation-off retry silently retaining hooks) repaired and confirmed;
    initial finding and final PASS retained in `build/CodexMapActivity/review.md`.
    No app launch, production interruption, push or publication.
  - **User-owned (pending):** in the updated build, start a new Codex task,
    trust Atlas's hooks if Codex asks, and check the pulse and file movement.
    Existing terminal-only tasks cannot acquire hooks while running.
    The release candidate must be rebuilt for the runtime change.
- **October 16, background subagents keep a task Working: integrated.**
  - **The user's report:** when an agent starts a subagent that works in the
    background, Atlas said "Response finished" while the subagent still ran.
  - **The cause:** "Response finished" came only from Claude's root `Stop`
    hook, which fires when the main agent's reply ends, including "I started
    a background agent". The subagent's events never brought the task back
    to Working.
  - **What changed:** a hook probe on Claude Code 2.1.301 showed the root
    Stop lists running work in `background_tasks`. The hook now sends only
    the count of background subagents and workflows; shells such as dev
    servers don't count. With any left, the task stays Working, with no
    attention or notification, and their approvals and questions still
    show. The first reply ending with none left gives "Response finished".
    No new hooks; older versions behave as before.
  - **Codex: not covered (follow-up).** Its Stop lists no background work.
    Codex 0.162.1 has SubagentStart/SubagentStop, but using them changes
    Atlas's hook definitions (one more trust prompt) and needs checks of its
    real payloads. Recorded in the provider contract.
  - **Model check:** Fable 5.1, then Opus 5.5 (session metadata); effort not
    reported. The work carries no tag.
  - **Checks:** Rust 365 + 1 (5 new), clippy; runtime 58, with a live
    background-agent case; identity 17, task scope 7, task context 5,
    ownership 15; the Debug build and codesign on the merge with `main`.
    The Resume test's fixture read the terminal size into a 4-byte buffer
    and failed on Python 3.14; it now uses 8. Logs: `build/BackgroundSubagent/`.
  - **Review:** one fresh light review: PASS; its doc notes were applied.
    [Plan and handoff](BACKGROUND_SUBAGENT_PLAN.md).
  - **User-owned (pending):** the checklist's "Background subagents", with a
    real Claude Code task.
  - **RC1 must be rebuilt:** the runtime changed.
- **October 16, shared-file notices leave the agent list: integrated `daa0b16`.**
  - **User decision:** remove routine shared-file warnings from the Tasks
    rows; keep context in Changes and conflict guidance during merging.
  - **Changed:** removed the visible and accessibility overlap notice and
    unused overlap locals/parameters from `AgentTaskRow`. File-level Changes
    details, merge guidance, overlap calculations and map behavior remain.
  - **Model check:** standing campaign GPT-6.1 Sol / High override applies;
    parent model/effort are unverified. This bounded UI tweak has no separate
    model tag; review uses a fresh GPT-6.1 Sol / High subagent.
  - **Checks:** two existing focused Core overlap tests passed (no skips);
    private Debug build and deep/strict codesign passed; diff check clean.
    All commands exited 0. Exact commands and logs:
    `build/TaskRowOverlap/verification.md`.
  - **Review:** fresh independent GPT-6.1 Sol / High source review PASS,
    no findings (`build/TaskRowOverlap/review.md`); integrated local main
    by fast-forward after review. Documentation-only status updates reuse
    these checks; runtime/backend source is unchanged.
  - **Pending:** user visual/VoiceOver acceptance on the next app build.
    No app launch, UI automation, session interruption, push or publication.
    Release queue otherwise unchanged.
- **October 16, Workspace Cleanup is one number and one button: integrated.**
  - **The user's report:** the window was wordy and not intuitive; they want
    to free old workspaces with one click, and it must stay safe.
  - **What changed:**
    - The window opens on "N GB can be freed" and one **Free N GB…** button.
    - Rows are grouped as Can be freed (largest first) and Kept (each with a
      short reason, `WorkspaceCleanupText.shortReason`). Running and removed
      tasks aren't listed.
    - The details pane leads with one verdict sentence; the path and branch
      checks are under Details.
    - Check Older Tasks and Delete History moved to a … menu.
    - The editors-closed box moved from the window into the confirmation
      (`AlertAcknowledgement`); Delete stays disabled until it is ticked.
    - After a completed merge of a stopped task, the Changes tab offers "Free
      This Workspace…", which opens the window on it.
  - **Safety, unchanged:** the runtime still decides and rechecks
    eligibility. The button sends only `cleanable` (ready and unfinished), and
    only the snapshot the confirmation showed. Interrupted cleanups retry
    alone, and the button is disabled while checking.
  - **Model check:** Opus 5.5 (session metadata); effort not reported. The
    work carries no tag.
  - **Checks:** focused Core cleanup tests 18 (1 new); the private Debug
    build (`build/CleanupUX`) and codesign.
  - **Review:** one fresh light review: PASS (`build/CleanupUX/review.md`).
    Minor note applied: a count is shown when no size is known.
  - **Limits (review notes, not fixed):**
    - "Free This Workspace…" still shows after that workspace was cleaned.
    - Cleaned rows leave the list.
  - **Deferred:** an always-visible "N GB of finished workspaces" notice. It
    needs background previews on the shared inspection lane.
  - **User-owned (pending):** the checklist's "Workspace Cleanup".
- **October 16, Resume a task after Atlas closes: integrated.**
  - **The user's report:** after closing and relaunching Atlas, the terminal
    of earlier agent sessions took no typing and didn't resize.
  - **The cause:** quitting Atlas, or Xcode stopping it for Play, ends every
    agent. On relaunch those tasks are "interrupted" and the terminal only
    replays old output; nothing is left to type into.
  - **User decision:** a Resume button (over keeping agents alive after quit).
  - **What changed:**
    - Runtime `session.resume` (`session_resume_v1`): an ended (stopped,
      exited or interrupted) Claude Code or Codex task starts again in its
      workspace, continuing its conversation: `claude --resume <id>` (Atlas
      already sets the id) or `codex resume --last` (Codex filters by folder,
      and each task has its own). The workspace identity and ISO ownership are
      proven again first. It is refused during a merge, reconciliation or
      pending cleanup, and for removed or other tasks. The history gets a
      terminal reset and a "Resumed" line. Tasks count `resumes`.
    - The Codex hook accepts SessionStart `resume` as a root start.
    - The app: a "… stopped when Atlas closed. Resume …" banner and Task
      actions → Resume Agent. A resumed task gets a fresh emulator that
      replays its history, takes input and sizes the PTY. The quit and stop
      alerts mention Resume.
  - **Model check:** Opus 5.5 (session metadata); effort not reported. The
    work carries no tag.
  - **Checks:** Rust 360 + 1, clippy; runtime 58 (1 new live resume test:
    kill, restart, resume, arguments, input, resize, stop, resume again);
    Codex 16 (1 skipped); Terminal 31 (1 new); Core 262; the Debug build.
    Logs: `build/Resume/`.
  - **Review:** one fresh light review: PASS
    (`build/Resume/review.md`).
  - **Limits (review notes, not fixed):**
    - A supervisor that fails after it starts marks the task `failed`, which
      can't be resumed (cleanup still works).
    - A late "lost" message from the old supervisor isn't tagged by
      generation; it is queued before a resume can happen in practice.
    - Resuming a task whose draft started a newer task leaves that draft
      with two tasks.
    - An ended task's old output still reflows at a new width; only a
      resumed agent redraws.
    - Codex resumes the newest Codex conversation in that workspace.
  - **User-owned (pending):** the checklist's "Resume after Atlas closes",
    with real Claude Code and Codex tasks.
  - **RC1 must be rebuilt:** the runtime changed.
- **October 16, Tasks rows: agent color as a bar, no first-message line: integrated.**
  - **The user's request:** the row's subtext was the first message sent;
    use a generated title, the last message, or nothing. The agent's yellow
    dot looked like the yellow new-attention dot; use something else.
  - **Titles:** Atlas's provider contract excludes prompts and transcripts, so
    neither a Claude/Codex generated title nor the last message is available
    without reading transcripts (a privacy-contract change, not made). The row
    shows nothing there; the first message stays in the tooltip, the
    accessibility label and Find.
  - **What changed:** the dot is replaced by a 3 pt bar down the row's left
    edge (dashed for the hollow colors) and a faint wash fading right, in the
    agent's color, in front of the hover and selected fill. A working agent's
    bar breathes (still with Reduce Motion). Dots elsewhere (map, task header,
    lists) are unchanged.
  - **Model check:** Sonnet 5.5 / high, the user's selection; no tag.
  - **Checks:** the Debug build. One fresh light review: PASS (no blockers or
    majors); the hollow bar's rendering, the draw order and two stale docs
    were fixed.
  - **User-owned (pending):** seeing it, with two agents, one waiting.
- **October 16, the project header is a plain title: integrated.**
  - **The user's report:** the per-project header looked like a rectangle
    that didn't fit the map; its dots and edit icons made no sense to them.
  - **What changed:**
    - The full-width dark box is gone. The title sits on the project's
      panel like a group title, on a tight backing that only masks the panel's
      edge where they cross.
    - The agent dots and pencil counts (agent activity on files the view
      doesn't draw) are removed from the header. Activity still shows on
      tokens, cards and the Tasks list. `ArchitectureOverlay.outside` is
      still computed and now unused.
    - The ⓘ coverage button sits beside the title and shows on hover, always
      when the map is partial or failed.
    - Zoomed in (0.75× or more) the title is inside the panel's top. Zoomed
      out it sits just above the panel's edge with its status on the same row,
      so it fits the gap between projects.
  - **Model check:** Sonnet 5.5 / high, the user's selection; no tag.
  - **Checks:** the Debug build; the map controller harness. One fresh light
    review: FAIL with 2 majors (the panel's edge crossing the title; the
    status landing on the previous project when zoomed out), repaired as
    above. The repair was checked by build and harness, not re-reviewed.
  - **User-owned (pending):** seeing it on screen at several zoom levels;
    whether drags starting beside the title still pan the map; the title
    jumping where it moves at 0.75×.
- **October 16, the "working" animation is easier to see: integrated.**
  - **The user's report:** the pulse on an agent's token wasn't clear enough,
    especially on a smaller screen.
  - **What changed:** the dot's pulse is a stronger disc and ring on a 1.5 s
    loop, drawn at least 7 pt wide so it survives a zoomed-out map. A working
    map token also gets a steady glow and an outline that grows from its edge
    and fades. Reduce Motion keeps still rings. Layout and hit targets are
    unchanged.
  - **Model check:** Sonnet 5.5 / high, the user's selection; no tag.
  - **Checks:** the Debug build. One fresh light review: FAIL with 1 major (the
    numbered disc's larger pulse pushed its rings off the disc), repaired by
    drawing the pulse in a background and confirmed by diff and build. The
    shadow now applies only while working.
  - **User-owned (pending):** seeing it on screen, at a small window and
    zoomed out; the pulse behind names in lists and headers.
- **October 16, a new task's terminal says it is starting: integrated.**
  - **The user's report:** right after sending a task, the terminal was a blank
    box that looked hung.
  - **What changed:** a centered spinner notice ("Starting Claude Code…", or
    "Setting up the workspace…" while preparing) covers the terminal until the
    agent prints its first visible text. It never comes back over a cleared
    screen, never shows for an ended or stopping task, and lets clicks and
    typing through. The status pill's wording is unchanged (documented).
  - **Model check:** Sonnet 5.5 / high, the user's selection; no tag.
  - **Checks:** Terminal 30 (2 new); the Debug build. One fresh light review:
    PASS; two minor notes applied (not while stopping; NUL cells aren't text).
  - **Not covered:** a slow runtime can show the notice briefly on an
    already-running task whose first output page hasn't arrived.
  - **User-owned (pending):** seeing it on screen.
- **October 16 iso-code dependency plan — delivered; IS1 is the next
  backlog task.** The user asked whether the copied iso-code can leave the
  repo. Finding: the copy is ahead of the ISO repo by about 2,300 lines of
  generic safety work and the owned-worktree profile, all of which can move
  back; nothing forces the copy. Decision: ISO stays open source and becomes
  the source of truth; Atlas depends on a pinned commit, later the published
  crate. Split into IS1–IS5 in [ISO_DEPENDENCY_PLAN.md](ISO_DEPENDENCY_PLAN.md)
  and the backlog table. Documentation only; nothing moved yet.
- **October 16 panel tweaks: integrated `9355271`.**
  - **The user's request:** remove the blue outline around the terminal,
    make the focused agent's color more apparent in the agent panel header,
    and remove the "Find in Workspace" bar from the toolbar.
  - **What changed:** no focus border on the terminal; the task panel header
    has a bar and a fading wash in the agent's color; the toolbar button is
    gone (Edit menu item and ⌘F stay).
  - **Model check:** Sonnet 5.5 / high, the user's selection; these tweaks
    carry no tag.
  - **Checks:** Terminal 28; the Debug build. Fresh light review PASS.
  - **User-owned (pending):** seeing it on screen.
- **October 16, the git panel speaks `git status`: integrated.**
  - **The user's report:** after main was pushed, the Changes tab still
    showed changes. It was wordy and needed manual refreshes. They asked for
    git's own terms only.
  - **The cause:** it listed everything since the task's starting commit.
  - **What changed:** see the [handoff](GIT_PANEL_HANDOFF.md).
    - `session.changes` reports the project's branch with ahead/behind and
      lists files against the merge base with it.
    - The panel reads "On branch …", git status's comparison line and
      headings, and short codes.
    - The merge check runs by itself, once per pair of commits.
    - No Refresh or Check buttons.
  - **Model check:** Fable 5.1 by override, then Opus 5.5 (effort not
    reported).
  - **Checks:** Rust 358 + 1; runtime 57; integration; Core 257; both
    harnesses; the Debug build and codesign.
  - **Review:** FAIL with 2 majors, repaired; confirmation PASS.
  - **User-owned (pending):** the checklist's "Changes and merging".
  - **RC1 must be rebuilt:** the runtime changed.
- **October 16 clean cleanup (CL0–CL7) — complete, reviewed, integrated:**
  - **The user's request:** no traces left behind; "cleanup should be proper
    and graceful". Plan, decisions and per-ticket status:
    [CLEANUP_PLAN.md](CLEANUP_PLAN.md) (the user answered "implement
    recommended actions": D1–D7 as recommended).
  - **Model check:** matched. Opus 5.5 / high, the user's selection; the
    plan's tag was updated to it.
  - **What changed:**
    - CL0: `/tmp` observer folders are removed on every exit path and swept
      at runtime start (20 leaked ones on this Mac were swept by a test
      runtime; live ones kept).
    - CL1: full-trace cleanup (request version 2): ignored files,
      `.DS_Store` and `.claude/settings.local.json` go with the workspace,
      then its worktree registration, ISO entry and merged branch.
    - CL2: one Workspace Cleanup window with sizes; one confirmation acts on
      exactly what it showed.
    - CL3: offers when removing a task or project (Remove Only by default;
      deleting needs the editors-closed box); `atlas-iso` and the operation
      lock leave `.git` when no workspace or unfinished cleanup is left.
    - CL4: a removed project's map is deleted; startup sweep.
    - CL5: delete a cleaned task's history (and its draft).
    - CL6: Atlas → Remove All Atlas Data… (runtime `atlas.erase`, with a
      check-only form).
    - CL7: guide ("Uninstalling Atlas"), checklist, PROTOCOL, ISO, README.
  - **Reviews:** one fresh Opus reviewer per ticket. CL0 PASS after a test
    repair; CL4 PASS (notes applied). CL1, CL2, CL3 and CL5–6 FAILED with
    real majors (own branch as target could delete unmerged work; large
    workspaces stuck half-deleted; confirmations not bound to what they
    showed; app and runtime disagreeing on erase; a left-behind draft; a
    sibling cleanup stranding an interrupted one; offers not listing
    ignored files). All were repaired and each confirmation was PASS.
  - **Checks (final source):** Rust 360 + 1, clippy, fmt; iso-code 171;
    cleanup full 15, commit 8, preview 29, boundary 4, temp folders 1;
    architecture refresh 7, protocol 7; runtime 57; Git activity 21; Codex
    activity 16; integration 41; inspection, ownership, reconciliation,
    adoption, incomplete, task context, worker, shutdown, operation lock,
    repository identity; Core 254+; Debug app build. See
    [CLEANUP_PLAN.md](CLEANUP_PLAN.md) §7.
  - **Not done / limits:** a workspace folder deleted by hand (outside
    Atlas) can't be cleaned and keeps blocking Remove All Atlas Data. RC1
    predates this work.
  - **Pre-existing flakes seen while verifying (not caused by this work):**
    - `test_workspace_cleanup_preview.py`
      `test_significant_source_path_whitespace…`: several previews take
      6–12.5 s on this Mac against the test client's 12 s limit, with
      `main`'s runtime too, so it fails intermittently.
    - Terminal `controlsRacingAnObservedExitReconcileWithoutGlobalErrors`
      fails 4 of 5 filtered runs against `main`'s runtime after the terminal
      panel change (`93dbf4d`); the full Terminal suite passes 2 of 3.
  - **User-owned (pending):** the checklist's "Workspace Cleanup", then
    cleaning up this Mac's stopped workspaces from the app. Two tigermonkey
    workspaces hold real work (`2d8221f5` unmerged commit, `2ea34982`
    uncommitted edits) and stay until the user decides.
  - **Found outside the app:** about 80 preference files and 17
    Application Support folders from earlier agents' private test builds
    (`dev.thenoonlight.atlas.<fixture>`); deleting them is the user's call.
- **October 16, terminal panel, one agent list, composer and notifications:
  integrated.**
  - **The user's request:**
    - a more responsive terminal on the right (resizing glitched);
    - a new task composer;
    - one list instead of the map roster beside the Tasks list;
    - notifications that clear when a task is opened;
    - a minimal "working" animation on the agent token;
    - anything else the app needs.
  - **Model check:** the effort couldn't be verified; the user chose
    "Continue (override)".
  - **What changed:** see the [handoff](TERMINAL_PANEL_HANDOFF.md).
    - **Notifications:** opening a task acknowledges it everywhere, including
      a new Dock badge. Waiting agents keep their state.
    - **Resizing:** the dividers save on release; the terminal holds its grid
      while resizing and settles once into grid and PTY, with a size badge.
    - **Tasks rows:** the map roster is merged into them.
    - **The panel:** a compact header, tabs, banners and a status bar.
    - **The composer:** it grows with the text and has chips.
    - **Also:** a working pulse; Next and Previous Task.
  - **Checks:** Terminal 28 and Core 253; the session-inspector,
    prompt-editor, map and coordinator harnesses; the Debug build and
    codesign, also on the merge with `main`.
  - **Review:** round 1 FAIL (1 major: Locate); repaired and confirmed PASS.
  - **User-owned (pending):** the checklist's "Terminal, Tasks and composer".
- **October 15 parallel agents on the map (T1–T8):**
  - **The user's request:** see what each agent is looking at, with the agents
    in their own colors from the Noonlight theme. The old agent panel becomes
    much smaller, numbered "Agent 1, 2, 3" and renameable, and a colored token
    moves as each agent reads and edits.
  - **User decisions:** remove the lane; number agents across all projects;
    include the roster, overlap warnings and colors everywhere.
  - **Model check:** matched. The user switched to Opus 5.5, with effort
    xhigh.
  - **Result: integrated.** Each task is a numbered, colored "Agent N" in the
    Noonlight palette, renameable and saved in `agent-identities-v1.json`.
    - **On the map:** a small token stands on the system holding the file it
      last read, searched, edited or changed, names the file, and springs with
      a trail when a live touch moves it. The lane cards are gone.
    - **The roster** shows each agent's activity, its changes, its overlaps
      and Locate.
    - **Shared files** are named by agent in Changes, the merge check and the
      badges.
  - **Reviews:**
    - T1–T2 PASS; T3 PASS;
    - T4 FAIL (a drag opened the task; scene changes animated);
    - T5 FAIL (a rename could land on another task);
    - T6–T7 PASS;
    - the repairs' confirmation PASS. All notes were applied.
  - **Checks:** the full Core suite (251), the focused Core tests (26), the
    map, coordinator and inspector harnesses, and the Debug build with
    codesign. [Handoff](AGENT_PRESENCE_HANDOFF.md).
  - **Not affected:** the runtime and protocol are unchanged. RC1 predates
    this work.
  - **User-owned (pending):** the checklist's "Agents on the map".
- **October 15 text rendering refinement — complete, reviewed and pushed:** implementation `eea4c2f` and repair `761ac2b` render system/port/agent text at displayed zoom; the project picker, Find and New Task share centered labels and regular control sizing. User explicitly overrode the unknown parent model/effort check ("override. use this model and effort. make the fix") and will test the UI. Core viewport/scene 3 and map/navigation harness pass; private Debug build and signature pass. Fresh GPT-6.1 Sol / High review found one P2 (enlarged cards expanding canvas layout/input); pane-sized stack/native-input frames and a hit-test shape repair it. Incremental Debug rebuild and independent repair confirmation PASS. Integrated local main and pushed `origin/main` through `761ac2b` (exit 0) per the user's request, including the previously integrated local-main history. Parent model/effort remain unverified; the user's override covers this fix/review. Visual acceptance pending; rebuild from main for the user's test. No app launch, session interruption or release publication. [Handoff](TEXT_RENDERING_REFINEMENT_HANDOFF.md).
- **October 15 map text blur — source diagnosis:** user reports some text softens during map zoom. System cards, boundary ports and agent cards use fixed-size text inside whole-view `scaleEffect(viewport.scale)` transforms (`WorkspaceCanvasView.swift`); project headers remain unscaled, while Canvas group/edge labels explicitly size fonts with zoom. This makes transformed text the leading explanation for uneven sharpness; 10–13 pt card text also becomes very small when zoomed out. No explicit `drawingGroup`/rasterization setting was found in app sources. Proposed follow-up: render card text/layout at the displayed scale and assess display-pixel alignment; visual reproduction and acceptance remain pending. Investigation only; no implementation, build, app launch or release-queue change.
- **October 14 map-header simplification — complete, reviewed:** implementation `73bb170`; concurrent UI22 agent cards preserved by merge `313b41e`. The header now keeps navigation, activity and coverage; all connection tabs and the build/deployment selector are removed. Projects open across the whole repository and always use the larger reading profile, ignoring saved opt-outs; the checkbox is replaced by reading limits. Core 235, Rust 341 + 1, protocol 7, refresh 6, map controller, Clippy, formatting and both private Debug builds pass. Worker lifecycle checks passed (8); the outdated file-limit assertion was repaired and its 250,000-file-boundary rerun passed. Fresh GPT-6.1 Sol / High independent source review PASS. User explicitly overrode the unknown parent model/effort check with "continue here". Local main integration includes the reviewed change and UI22; existing release candidate predates this source. Visual acceptance remains user-owned; no app launch, push or publication. [Handoff](MAP_HEADER_SIMPLIFICATION_HANDOFF.md).
- **October 14 repository tour:** explored the systems-map proof chain, generated-client route matching, JavaScriptCore layout host, observed agent overlay and journaled merge recovery for the user's request for interesting repo details. Source inspection only; no app launch or tests. No implementation or release-queue change.
- **UI work overnight (October 14), following [UI_PLAN.md](UI_PLAN.md):**
  - **UI1 — launch containment: integrated `b9f6fc9`.**
    - **The defect:** a slow or busy runtime is no longer stopped by the app,
      which stopped every agent. `session.start`, the session list,
      terminal output and input, merge polls and every other control
      request time out locally. A 120 s watchdog, or an actual exit, still
      disconnects.
    - **Duplicates:** Claude submissions keep their IDs, so a repeat cannot
      start a second agent.
    - **Late launch errors** are reported.
    - **The October 12 timeout** doesn't reproduce: `session.start` replies
      in about 95 ms.
    - **Checks:** Core 215, including the live tests; Terminal 25; the
      Debug build. The light review found 2 majors, then 1 more; both
      rounds' repairs are confirmed PASS.
    - [Handoff](R2_LAUNCH_TIMEOUT_HANDOFF.md).
  - **UI5 — identity, help and notices: integrated `69cedd5`.**
    - **New:** an app icon, About credits, and a Help menu (Atlas Help,
      What the Map Understands, Third-Party Notices).
    - **Notices:** `THIRD_PARTY_NOTICES.md`, 111 components with nested ICU
      and Unicode texts, generated with a `--check` guard in `verify.sh`.
    - **The bundle** carries only the user guide, the new user-facing
      `MAP_GUIDE.md` and the notices.
    - **The guide's provider paragraph** is corrected.
    - **Review:** 3 majors, all repaired; PASS.
    - [Handoff](UI5_IDENTITY_HANDOFF.md).
  - **User-owned (pending):**
    - the icon, About and the Help items;
    - a real launch with a second agent typing meanwhile.
  - **The rest of the plan: integrated `572bb21` (merge of the reviewed stack).**
    - **UI2 tools check and Rescan, UI3 one way to start a task:** Git and
      agent checks with plain fixes, Install Command Line Tools, Rescan, and
      only runnable agents. The Claude Code / Codex picker in the composer and
      New Task makes Return and Run the same.
    - **UI4 plain copy:** one vocabulary (tasks and agents), title-case
      commands, and no developer text.
    - **UI6:** remembered terminal and diff text size (⌘= / ⌘+ / ⌘−), Back and
      Fit Map in the View menu, themed sheets, theme colors.
    - **UI7 Reconnect:** it never stops running agents, and connection
      attempts are generation-safe.
    - **UI8:** the navigator lists map systems, and picking one returns from a
      focus scene. Compiler evidence is in the map's ⓘ popover.
    - **UI9:** about 600 lines of dead UI removed.
    - **UI10:** a first-run welcome.
    - **Checks:**
      - each change had a light fresh review, repairs, and confirmation PASS;
      - the full `verify.sh` gate passed on the stack. Its first run stopped at
        one test harness's old call, which was fixed, and the remaining steps
        then passed.
      - The private Debug build succeeds.
    - [UI plan](UI_PLAN.md) and the per-ticket handoffs.
  - **UI audit round: integrated `9e99e27`.** A fresh end-to-end audit found 15
    defects, fixed in UI11–UI14 (see [UI_PLAN.md](UI_PLAN.md)):
    - task-loss confirmations and commit guidance;
    - plain errors and names;
    - map header and navigation;
    - a user-only Atlas Help.

    Each change had a light fresh review and confirmations. `verify.sh`
    passed on the batch; the last commit (compact lens accessibility) was
    built and confirmed separately.
  - **Second UI audit: integrated `d4b4289`.** It covered keyboard and
    VoiceOver use, edge states and dead code, and found 10 defects. They were
    fixed in UI15 (the outline, map focus, Open Selected System, Tab, merge
    Return) and UI16 (cleanup advice that never suggests forcing, the cleanup
    list, long titles, missing folders, busy menus, packed headers).
    - **Checks:** each change had a light fresh review, with repairs
      confirmed PASS. Core 225; the five affected Swift harnesses; the Debug
      build.
    - **Release configuration check:** an ad-hoc signed Release build
      (`build/ReleaseCheck`) succeeds:
      - arm64 only, minimum macOS 27.0, no entitlements;
      - only the curated resources;
      - no warnings from Atlas's own code.
  - **Responsiveness audit: integrated `8c9c47c`.** It measured 15 projects,
    300 tasks and a 2,000-file change set, and found 5 majors.
    - **UI17:** no idle redraws (the whole window had redrawn about 7 times
      a second), and a lazy narrow file list (the old menu took 69 ms per
      redraw).
    - **UI18:** legacy area graphs only on demand. Before, every project was
      read every 5 s, including Kubernetes-size repositories that fail after
      3.4 s and occupy the inspection slots.
    - **UI19:** decoding off the main actor, reads paused while hidden, and
      5,000-line scrollback.
    - **Checks:** each change had a light fresh review, and the follow-ups
      were confirmed PASS. The full `verify.sh` passed on the batch
      (exit 0), and the private Debug build succeeds.
  - **UI20: integrated `92e0fad`.** The composer is its own view, so a keystroke
    redraws only it. This was the audit's last open item. Review PASS; the
    Debug build succeeds.
  - **User-owned (pending):** every visual check, gathered in
    [UI_ACCEPTANCE_CHECKLIST.md](UI_ACCEPTANCE_CHECKLIST.md). Screenshots and
    app automation are denied here.
  - **Latest agent versions: integrated `74e61ec`.** Following the user's
    decision, Codex's terminal contract accepts 0.160.0 or later while its
    help lists `--no-daemon` and `[PROMPT]`, and a refused Codex says why
    (older, unreadable, or missing options). Claude Code's PostToolBatch hook
    starts at 2.1.289 instead of exactly 2.1.289. Installed Codex 0.162.1 and
    Claude Code 2.1.299 are discovered with prompt support.
    - **Checks:** Rust 305 + 1, Clippy and fmt; the Codex runtime suite (12,
      plus the archive skip); Core AgentLaunch 5; real discovery with private
      data; the private Debug build. Logs: `build/LatestAgents/`.
    - **Review:** a light fresh review PASS; two wording notes were applied.
  - **Codex hooks on every version, trusted once: integrated `0accf56`.**
    - **The change:** Codex's structured activity now works from 0.160.0
      onward whenever its hooks are stable, so installed 0.162.1 gets it.
    - **Upstream source:** Codex's own source shows the hook payloads,
      configuration, trust and runner unchanged from 0.160.0 to 0.162.1.
    - **Trust once:** every task's hook definitions are now identical, with
      the task's details in `ATLAS_CODEX_*` variables. Codex keys trust to
      the definition's hash, so the user trusts Atlas's hooks once instead of
      on every task.
    - **Unreadable events:** the hook reads payloads as a stream, keeping
      only what Atlas uses (a 2 MiB MCP result is ordinary). A change of form
      sends a notice: Atlas then shows "Waiting for Codex status" until the
      next prompt, never a stale "Working" or "Response finished".
    - **New checks:** two scripts check each new Codex release:
      `check_codex_hooks_upstream.py` and `check_codex_hooks_installed.py`.
      The installed check uses a private `CODEX_HOME` and a stand-in model
      on 127.0.0.1, and passes all eight steps on 0.162.1.
    - **Tests:** Rust 307 + 1; the Codex suite 15, plus the archive skip;
      identity 16 + 1; runtime 57; Core 226. Logs: `build/CodexHooksLatest/`.
    - **Review:** a light fresh review found 2 majors (release-note claims;
      a dropped event could leave a stale status). The confirmation found one
      more (size alone was treated as unreadable). All were fixed, and the
      final confirmation was PASS.
  - **UI21, opened systems as a grid: integrated `e87188c`.**
    - **The user's report:** opening a system showed its unconnected
      children as one tall column.
    - **The fix:** ELK layout profile 2 lays out a group's unconnected cards
      as one grid block, near a 1.6 aspect ratio.
    - **Checks:** helper 18, with two new tests; the mixed corpus guarded at
      248/308 (before: 249); Core 226 with the release helper; the layout
      and map harnesses; the Debug build.
    - **Review:** PASS. Its 676-scene probe found no overlaps or bad routes,
      and determinism held.
    - [Handoff](UI21_FOCUS_GRID_HANDOFF.md).
  - **Map coverage review (October 14): delivered, review only.** The user
    asked why their own projects map to one empty card while Atlas maps
    richly, whether both lenses are needed, why Atlas says "Partial map", and
    whether the size limit can go.
    [MAP_COVERAGE_REVIEW_OCT14.md](MAP_COVERAGE_REVIEW_OCT14.md) answers
    each with the analyzer's actual output on all four repositories and
    defines **SM19–SM27** (Stage 8 of the
    [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)):
    - **SM19** a lone system opens on its inside; previews rank by meaning;
    - **SM20** one connections view, the lens as a filter with counts;
    - **SM21** honest "Partial map" wording; vendored and minified files
      don't count (Atlas's own partial map is one 1.5 MiB vendored bundle);
    - **SM22** Python imports lens; **SM23** Swift references inside a
      module, remote packages, and the compiler-evidence control;
    - **SM24** literal dynamic imports, HTML entries, Cloudflare Workers;
    - **SM25** standalone Dockerfiles and Supabase;
    - **SM26** Atlas's own launch arrow, lost to a refactor;
    - **SM27** raise the limits by measurement, with a per-project override.

    The user said "continue with the implementation of the tickets"; they are
    being implemented in order, each with a light fresh review.
  - **SM19, a lone system opens on its inside: integrated `385e9c0`.**
    - **Counts:** source groups carry file counts (`file_count`,
      `source_file_count`; `structure` adapter version 2), by ownership and
      `contains`.
    - **Previews:** the previews and the inspector's "contains" list rank
      folders by source files; peripheral folders come last.
    - **Opening:** an overview with one card opens on its inside, going
      further in through one-card insides (pixel-pane → `PixelPane/PixelPane`).
      When the folders sit outside the card, as with tigermonkey's tooling-only
      `package.json`, it opens on the repository's inside.
    - **Review:** a light fresh review found 1 major (the repository's inside
      in a context). Its repair caused 1 more (chosen workspace contexts).
      Both were fixed, and the confirmation was PASS.
    - [Handoff](SM19_OPENING_VIEW_HANDOFF.md).
  - **SM20, one connections view: integrated `ac686f2`.**
    - **The control:** All (the default) · Interactions (n) · Dependencies (n).
      Registrations count as interactions, dependency arrows are drawn lighter,
      and an empty filter says so.
    - **Narrow headers:** below 570 pt, the header shows a small Connections
      menu.
    - **Layout:** every All scene of the corpus, cal.com and Kubernetes lays
      out with ELK (slowest 0.50 s).
    - **Review:** 2 majors (uncounted registrations, header width), fixed;
      the confirmation was PASS.
    - [Handoff](SM20_CONNECTIONS_VIEW_HANDOFF.md).
  - **Checks on merged main:** Core 234 with the runtime and helper, and the
    private Debug build.
  - **User-owned (pending):**
    - opening paloma-data, pixel-pane and tigermonkey;
    - the folder counts;
    - the All view and its compact menu.
  - **SM21, "Partial map" says why: integrated `c2353b5`.**
    - **What no longer counts:** minified, bundled, vendored and generated
      code never makes a map partial. That covers names, `vendor`,
      `third_party` and `node_modules` folders, repository-local
      `linguist-vendored` and `linguist-generated` attributes, and lines
      averaging over 1,000 bytes.
    - **Reading order:** when such code is known before reading, it is read
      last.
    - **The status line** names the cause: "1 file over 1 MiB wasn't read
      (path)", or "N files weren't read because the analysis reads at most
      25 MiB in all". Coverage lists up to 16 of them, and the web note names
      its files.
    - **Results:** Atlas maps complete; cal.com shows 1,429 unread (was
      1,565); Kubernetes names its one large file.
    - **Review:** PASS with minor notes, applied: `attr.tree` is
      neutralized, unreadable attributes degrade with a note, and counts have
      separators.
    - [Handoff](SM21_PARTIAL_MAP_HANDOFF.md).
  - **SM22, the Python imports lens: integrated `4234e3d`.**
    - **The adapter:** `python_imports`, from `python_index` in an
      architecture mode, gives `imports` between the owners of Python
      modules.
    - **Results:** paloma-data now has 19 import arrows, and the FastAPI
      backend 20.
    - **Oracle:** the new synthetic case `python-imports`, plus four SM22
      facts in `fastapi-default`. `verify.sh` checks facts through SM22.
    - **Review:** 2 majors (notes with false reasons and wrong units; the raw
      adapter id in Map coverage), fixed; the confirmation was PASS.
    - [Handoff](SM22_PYTHON_IMPORTS_HANDOFF.md).
  - **Checks on main after SM22:** Rust 314 + 1, the corpus oracles 24 pass
    and 1 skipped, Core 234.
  - **SM23, Swift references inside a module: integrated `8ffc52d`.**
    - **The adapter:** `swift_references`, from `swift_index` in a
      same-module architecture mode, gives `references` between folders of
      one target. The proofs cite each use and its declaration.
    - **Remote Swift packages:** SwiftPM `url:` and Xcode remote references
      become external cards, with "uses <product>" arrows from the targets
      that link them.
    - **Opening a card:** a card whose inside is one card opens that card's
      inside instead. Breadcrumbs still enter exactly.
    - **Retired:** the compiler-evidence control. The runtime still accepts
      the old edit.
    - **Results:** pixel-pane shows its four packages, and its app opens onto
      11 folders with 10 arrows.
    - **Review:** 3 majors:
      - credentials in package IDs;
      - Xcode packages in every view;
      - a breadcrumb that did nothing.

      The confirmation found 1 more (a context-cap case that dropped every
      package declaration). All were fixed, and the final confirmation was
      PASS.
    - **Checks:** Rust 319 + 1, the corpus oracles 25 pass and 1 skipped,
      Core 234, the Debug build.
    - [Handoff](SM23_SWIFT_REFERENCES_HANDOFF.md).
  - **SM24, web depth for small apps: integrated `e230d5f`.**
    - **Literal dynamic imports:** `import("./x.js")` is an import for the
      map.
    - **Web pages:** an HTML file that loads a module script is a "Web page"
      component.
    - **Packages:** a module `index.html` or a wrangler file makes a package
      an application, unless it declares `main`, `module` or `exports`.
    - **The new `cloudflare` adapter:** Workers in their own context, and
      Durable Objects under them. Client calls to Workers are deferred, and a
      note says so.
    - **Results:** tigermonkey shows its site and its Worker, with GameRoom
      inside.
    - **Review:** 6 majors, all fixed:
      - libraries with a demo page became applications;
      - a JSONC comment after a trailing comma;
      - hostile Durable Object lookups (139 s);
      - wrong binding citations;
      - comments in `import()`;
      - an untrue calls note.

      The confirmation was PASS. Its minor note (a one-line config's citation
      span) is applied.
    - **Checks:** Rust 325 + 1, the corpus oracles 26 pass and 1 skipped,
      Core 234, the Debug build.
    - [Handoff](SM24_WEB_DEPTH_HANDOFF.md).
  - **SM25, standalone Dockerfiles and Supabase: integrated `8d63a55`.**
    - **Standalone Dockerfiles:** a Dockerfile that no Compose service or
      Skaffold artifact builds is an image in its own context. The image is
      named after its title or folder, and its detail is "runs <program>" (no
      arguments). Its stages are components, and it `packages` the packages
      it copies, honoring `.dockerignore`.
    - **Supabase:** a `supabase` folder is a context. Its application holds
      the edge functions and a Postgres datastore whose detail lists the
      migrations' tables. `reads`/`writes` come only through a client proven
      to be on the project's own database (postgres.js on
      `SUPABASE_DB_URL`, supabase-js on `SUPABASE_URL`) and literal
      statements on migration tables.
    - **Results:** paloma-data shows its image packaging the Python package
      and six functions beside Postgres, with 39 tables.
    - **Review:** 2 blockers (hostile time) and 4 majors:
      - false links through shadowed names;
      - secrets in the image detail;
      - links the build context forbids;
      - Skaffold-built Dockerfiles shown as images.

      All were fixed, and the confirmation was PASS. Two of its minor notes
      were applied.
    - [Handoff](SM25_DOCKER_SUPABASE_HANDOFF.md).
  - **SM26, Atlas's launch arrow is back: integrated `f5631c9`.**
    - **The chain:** it now follows a constant assigned once into a deferred
      `let`, directly or through a tuple, then passed on after the
      assignment.
    - **The oracle:** the new `atlas-current` case pins Atlas at `02c4af4`,
      and the old `atlas` case is kept. The oracle tools take `--corpus`
      more than once.
    - **Review:** 3 majors:
      - early exits;
      - unbounded climbs;
      - the checker passing with a missing checkout.

      All were fixed, and the confirmation was PASS.
    - [Handoff](SM26_LAUNCH_CHAIN_HANDOFF.md).
  - **Checks on main after SM26:** Rust 341, and the synthetic oracles. The
    full stack's corpus run (28 pass, 1 skipped) and the Swift validator are
    in `build/SM27/stack.log`.
  - **SM27, the size limits: integrated `7bba1a9`.**
    - **The default:** 50,000 files, 1 MiB per file and 256 MiB in all (it was
      25 MiB). cal.com is now read completely. Kubernetes leaves only one test
      file over 1 MiB unread.
    - **Read everything:** a per-project setting in Map coverage of 250,000
      files, 8 MiB per file and 512 MiB in all. It is kept across a restart
      and a removal and re-add, and the cost line shows the last full map's
      time and memory.
    - **Listings:** streamed, so the 16 MiB listing cap is gone.
    - **Measured:** see the support matrix's "Size limits".
    - **Review:** 1 major (Kubernetes was overstated as complete) and minor
      notes, all fixed; the confirmation was PASS.
    - [Handoff](SM27_LIMITS_HANDOFF.md).
  - **Stage 8 (SM19–SM27) is done.** The user's acceptance of the map
    changes is pending, in the UI checklist.
  - **UI22–UI23, agents on the map (October 14): see
    [handoff](UI22_UI23_AGENT_ACTIVITY_HANDOFF.md).** From the user's own
    test run:
    - **UI22 (`e01d939`):** one map card per agent; two tasks used to share
      one card with a menu. Light fresh review PASS.
    - **UI23:** both agents read code with `cat`/`sed` through Bash, so the
      map never showed a read. Following the user's decision, the hooks now
      attribute the files a finished shell command plainly read or searched,
      for Claude and Codex, and a system lights up briefly when an agent
      reads in it. A burst test found that macOS refuses datagrams to a full
      4 KiB socket buffer, which also affected Claude's batch hook; senders
      now retry within their budget.
    - **UI23 integrated:** `f086297` plus three review repairs (`14a9f5a`,
      `3cd9058`, `7ef4c44`).
      - **Rounds 1–3 found false claims:**
        - reads after `&&`/`||`;
        - line breaks;
        - compound commands;
        - options that fail on macOS;
        - searches counted as certain success;
        - zsh's glob and `=word` rules.

        They also found history lighting up.
      - **The fixes:** a file counts only when its command certainly ran, and
        only activity from the last 5 s lights up. A differential test runs
        300 generated chains in the real bash and zsh.
      - **Round 4: PASS.** The reviewer's own shim-based test made 1,275
        claims with no false claim. Two rare gaps are left for a follow-up,
        listed in the contract's "Known gaps".
    - **Checks:** Rust 355 + 1, Clippy and fmt; Core 236; the Codex live
      suite 15; the runtime suite 57; identity 16; the real Codex 0.162.1
      check (10 of 10, a real `cat` read through the runtime); the Debug build.
      Logs: `build/UI23/` and `r1`–`r3`.
    - **Merged into main at `c21eb6d`,** beside the map-header change. The
      combined checks pass: Rust 355 + 1, Clippy, Core 237, the Codex and
      runtime suites, and the Debug build (`build/UI23/merged/`). The Xcode
      Play folder is on that main.
    - **User-owned (pending):** the checklist's "Agents on the map".
    - **RC1 predates these changes**, so the final candidate must be
      rebuilt from current main.
  - **Release candidate 1 (SM18, R4–R5): built from `f6f189f`; independent
    release review PASS.** [Evidence](RC1_CANDIDATE_HANDOFF.md).
    - **Regression:** the full `verify.sh` passed once a stale FastAPI
      projection fixture (since SM22) was regenerated. The reviewer reran the
      last four steps, the permanent-cleanup suite (8/8, now in `verify.sh`)
      and upgrades from three older runtimes' data, and all pass.
    - **Artifact:** an ad-hoc-signed Release app and ZIP (`build/RC1`), fully
      inspected. The embedded helper and runtime suites pass.
    - **Docs:** the release guide and status are corrected (MiB, signing
      status, Git use, the Git metadata Atlas leaves). Packaging uses
      `ditto --norsrc`.
    - **Waiting on the user (asked):**
      - **the Developer ID build:** the user must be at the Mac (Keychain).
        Then re-run the artifact inspection and embedded checks on the signed
        app, or re-sign the tested RC1 inside-out with `--timestamp`;
      - **notarization:** the `notarytool` Keychain profile name;
      - **acceptance:** the UI checklist (Stage 8 and Read everything
        included), real Claude Code and Codex tasks, and install and upgrade.
        Note: Help items open the bundled `.md` in the default app;
      - **publication:** only on an explicit instruction.
    - then SM26–SM27, then the release items: a final candidate, a full
      regression on it, and notarization (ask for the profile name).
- **SM17 — measured limits and the support matrix: complete, integrated `581ddd8` (October 14):**
  - **Measured** on nine repositories (the corpus, cal.com with 7,702 files,
    Kubernetes with 31,435):
    - the full map in at most 5.4 s and 112 MiB;
    - control latency of about 0.02 ms p95 during analysis;
    - every overview laid out in ELK with the shipped (JIT) helper, the
      slowest in 0.49 s.

    All of the plan's targets are met. Details:
    [MAP_SUPPORT_MATRIX.md](MAP_SUPPORT_MATRIX.md); tools:
    `scripts/measure_architecture.py`.
  - **Truthful states:**
    - "Partial map" appears when files the map uses go unread.
    - `too_many_files` names the 50,000-file limit. The inventory listings,
      and the runtime's check after the run, allow 16 MiB, so the file limit
      is reached first.
    - Unread web sources are attributed to the right budget.
    - The structure notes give counts, plurals, MiB and the reading rule.
    - Layout errors show beside informational states.
  - **Determinism:** modification-time-only changes, reverse creation order,
    global excludes, and adapter version bumps.
  - **Checks:**
    - Rust 303; Core 209.
    - Oracles: 23 pass, 1 skipped. The Swift validator accepts 46/46 dumps.
    - The projection check (868 files), and all five live suites.
    - The private Debug build succeeds, and codesign verifies.
  - **Review:** a light review found 2 majors (the 4 MiB listing cap; Partial
    map on assets). Round 1 found the post-run check's cap. All were fixed,
    and round 2 was PASS.
  - **User-owned (pending):** pan and zoom, keyboard and VoiceOver, the
    minimum window, the 30-second comprehension check, and the "Partial map"
    line.
  - Details: [handoff](SM17_MEASUREMENTS_HANDOFF.md). Opus 5.5 / xhigh.
- **SM16.2 — the Go gRPC chain: complete, integrated `2008ec2` (October 13):**
  - **Oracle first:** `online-boutique` gains 3 interfaces, 3 `serves` and 5
    `calls`, protocol `grpc`, labelled with their methods:
    - frontend → ProductCatalog, Shipping and Checkout;
    - checkout → ProductCatalog and Shipping.

    The new synthetic `grpc-guards` case covers an extra write, a computed
    key, another namespace, a missing env, a colliding short name, an unused
    proto, a field rewritten through a parameter, and an address set only in
    an init container.
  - **Adapter `go_grpc` (code level):**
    - Interfaces come from Go server registrations in a workload's Skaffold
      artifact code.
    - A call needs one complete chain: the env value, the Service selector
      (SM16.1), the server's registration, and package-scoped field flow
      through `mustMapEnv`/`mustConnGRPC`-shaped helpers.
    - Any second write, rewritten helper input, reassigned name, replaced
      struct, pointer write, reflection, or unread or unparsed file withholds
      the call, with a note.
  - **The map:** Online Boutique's default view draws the 5 calls. Calls to
    the C#, Node.js, Python and Java servers stay unresolved.
  - **Checks:**
    - Rust 300.
    - Oracles at SM16.2: 23 pass, 1 skipped.
    - The Swift validator accepts 46/46 dumps.
    - Core 209, including the 5 drawn calls.
    - The projection check (852 files), and the live suites.
  - **Review:** a light review found 4 majors (missed writes, partly read
    packages, rewritten helper inputs, another container's env). Round 1
    found 2 more (a quadratic local-client walk, nested struct values), and
    round 2 found 2 more (memory per replaced field, a reassigned `:=`
    variable). All were fixed, and round 3 was PASS.
  - **Checkpoint C:** SM14–SM16 are done (SM15.2 deferred by the user). The
    user's map acceptance is pending.
  - Details: [handoff](SM16_2_GRPC_HANDOFF.md). Opus 5.5 / xhigh.
- **SM16.1 — Skaffold, Kustomize and Kubernetes: complete, integrated `fd3ea93` (October 13):**
  - **Oracle first:** the new `online-boutique` case (`microservices-demo`
    `38e7348`):
    - 4 contexts;
    - 27 workloads, datastores and ingresses;
    - 31 configured endpoints;
    - the `SHOPPING_ASSISTANT` and loadgenerator facts.
  - **Adapter `kubernetes` (full tier, deployment set):**
    - **Contexts:** Skaffold files; Kustomize contexts (the literal
      `resources` subset, with bases); raw manifests; root Kustomizations. The
      default is the first Skaffold config's manifest context, unless Compose
      has one.
    - **Entities:** workloads, with catalog kinds when the whole pod runs one
      technology; LoadBalancer and NodePort ingress.
    - **Endpoints:** through a unique Service selection and a matching port.
    - **Details:** the Skaffold artifact source of each workload.
    - **YAML:** `yaml::parse_all` reads multi-document files.
  - **The map:** Online Boutique opens on the `kubernetes-manifests`
    Kustomization: 11 workloads, the `frontend-external:80` ingress, and 15
    endpoints.
  - **Checks:**
    - Rust 294.
    - Oracles at SM16.1: 22 pass, 1 skipped.
    - The Swift validator accepts 44/44 dumps.
    - Core 209, including the new Boutique test and fixture.
    - The projection check (852 files), and the live suites.
  - **Review:** a light review found 2 blockers (duplicate contexts emptying
    the full tier; more than 64 inputs failing the job) and 4 majors (kinds
    with one name, sidecar technology, artifact memory, hostile time). Round 1
    found one more (repeated Kustomize walks). All were fixed, and round 2 was
    PASS (the full-size hostile shapes take under 1 s).
  - User acceptance is pending.
  - Details: [handoff](SM16_1_KUBERNETES_HANDOFF.md). Opus 5.5 / xhigh.
- **SM15.1 — the runtime launch: complete, integrated `9818b52` (October 13):**
  - **`process_launch` adapter (full tier):** a `launches` relation needs one
    complete chain in Swift:
    1. a literal `Bundle.main.url(forAuxiliaryExecutable:)` constant;
    2. its value reaching a `Process` launch, directly or through one uniquely
       declared initializer that sets `executableURL` once from that parameter
       and runs it;
    3. exactly one Cargo binary of that name;
    4. exactly one target compiling the file.

    Anything else gets a note and no claim. No name decides a role.
  - **Atlas:** `atlas` → `atlas-runtime` (the binary), with the full proof
    chain (`AtlasStore.swift:160/180`, `RuntimeClient.swift:35/9/36/47`,
    pbxproj membership).
  - **The `xcode` adapter:** every script phase notes
    `scripted_build_unresolved` with its reason.
  - **ripgrep:** its oracle now checks the full tier (no web or code-level
    records).
  - **Checks:**
    - Rust 282.
    - Oracles at SM15.1: 21 pass, 1 skipped.
    - The Swift validator accepts 42/42 dumps.
    - Core 208, including the new `atlas.full` launch test.
    - The projection check (600 files), and the live suites.
  - **Review:** a light review found four majors (a two-lookup guard,
    rebinding forms and typealiases, membership exclusions, hostile timeouts).
    Round 1 found one more (later `if`/`guard`/`while` clauses). All were
    fixed, and round 2 was PASS.
  - **Not in v1 (user decision):** file-level Rust/Swift imports. The draft
    is at `build/SM15/rust-swift-lens-draft.patch`.
  - User acceptance is pending.
  - Details: [handoff](SM15_1_LAUNCH_HANDOFF.md). Opus 5.5 / xhigh.
- **SM14.4 — the dependency lens: complete, integrated `28f3834` (October 13):**
  - **`web_imports` adapter (full tier):** JavaScript/TypeScript `imports`
    between file owners (packages, source groups, route components), from the
    existing web resolution. Each relation's proof cites up to 16 statements
    and counts all of them.
  - **Corpus:** excalidraw 290, taxonomy 72, FastAPI frontend 46,
    node-express-realworld 13.
  - **The resolver's architecture mode:** opt-in, so the dependency graph is
    unchanged.
    - Solution-style tsconfig references, with a referenced project's default
      scope limited to its own directory.
    - Ignored editor `plugins`, several `*` per scope segment, and extension
      search for dotted names.
    - No machine-speed time budgets.
  - **Inventory:** adapters get declarations (now every `tsconfig*`) first,
    then sources, then the rest.
  - **Oracle:**
    - The new `excalidraw-imports` case.
    - node-express-realworld: all 13 relations, cross-checked by an
      independent enumeration.
    - taxonomy: 8 key relations.
    - express-fastify: 2 relations.
  - **Checks:**
    - Rust 272.
    - Oracles at SM14.4: 21 pass, 1 skipped.
    - The Swift validator accepts 42/42 dumps.
    - Core 207, including the new dependency-lens test.
    - The projection check, and the worker, protocol, determinism, refresh
      and task-context suites.
  - **Review:** a light review found one major (a referenced project's
    default scope reached the whole repository, giving a false import). It was
    fixed, along with three notes (unread `.env`, the imports-first fallback,
    note order). The confirmation was PASS on a fresh release build.
  - **Limits:**
    - Test files excluded by package configs stay unresolved.
    - `"*"` workspace ranges are not resolved.
    - Imports between a focused system's own root files and its children are
      not drawn.
  - User acceptance is pending.
  - Details: [handoff](SM14_4_IMPORTS_HANDOFF.md). Opus 5.5 / xhigh.
- **SM14.3 — same-origin client calls: complete, integrated `13d87a9` (October 13):**
  - **FastAPI frontend → backend:** five `calls`, one per router, covering all
    23 generated operations. The private router's call keeps its
    `FASTAPI_ENV development` condition.
  - **Same-origin proof:** the bundled `setConfig` (`VITE_API_URL ?? ""`), the
    build stage's empty `ARG` (Vite keeps environment over `.env`), and the
    app serving that stage.
  - **Runtime:**
    - FastAPI decorators give endpoints (router details) and a bounded route
      table.
    - Dockerfile `ARG`s, compose `build.args` and built-stage facts.
    - The new `openapi_client` adapter: generated-client operations, and a
      strictly conservative build-time base URL.
  - **Oracle:** `fastapi-default` (5 calls) and the new synthetic
    `client-calls`. The Python `requests` note is deferred, with a backlog
    entry.
  - **Checks:**
    - Rust 268.
    - Oracles at SM14.3: 20 pass, 1 skipped.
    - The Swift validator accepts 40/40 dumps.
    - Core 206: the fixtures were refreshed, and the overview invariant counts
      external relations.
    - The projection check, and the worker, protocol and determinism suites.
  - **Review:** a light review found five majors (an exponential route walk,
    unbounded matching, false same-origin from replaceable values, the first
    route's conditions only, a UTF-8 panic). All were fixed. The confirmation
    was PASS on a fresh release build, and two conservative guards were
    added after it.
  - **User acceptance (pending):** in the default Compose view the calls are
    listed, not drawn; they are drawn in the repository view.
  - Details: [handoff](SM14_3_CLIENT_CALLS_HANDOFF.md). Opus 5.5 / xhigh.
- **SM14.2 — Express and Fastify registration: complete, integrated `2260b94` (October 13):**
  - **Oracle first:** node-express-realworld, now full scope, has the app,
    six routers and the `registers` chain with its `/api` label, a withheld
    static root, and forbidden middleware and secret text. The new synthetic
    `express-fastify` case covers CommonJS Express, Fastify plugins with
    prefixes, `fp()`, factories, dynamic imports and computed prefixes.
  - **Adapters `express`/`fastify`:** a bounded tree-sitter reader and
    evaluator, one program for the repository. Components are named
    `<file>:<binding>`, registrations are labelled with literal prefixes, and
    endpoints go in the details.
  - **Checks:**
    - Rust 264.
    - Oracles at SM14.2: 19 pass, 1 skipped.
    - The Swift validator accepts 38/38 dumps.
    - The worker, protocol and determinism suites.
  - **Review:** a light review found one blocker (a stack overflow from nested
    callbacks) and five majors (two containers, a false plugin registrar,
    merged inline plugins, exponential chains, settings reads as routes). All
    were fixed. The confirmation was PASS, with linear timing on release.
  - User acceptance is pending.
  - Details: [handoff](SM14_2_EXPRESS_FASTIFY_HANDOFF.md). Opus 5.5 / xhigh.
- **SM14.1 — Next.js routes: complete, integrated `98c2247` (October 13):**
  - **Oracle first:** taxonomy, now full scope, has 21 routes: 6 handlers with
    their methods, 14 pages and a pages-router API route, plus a middleware
    note. The new synthetic `nextjs-routes` case covers src routers, groups,
    private folders, slots, intercepting routes, export forms, the pages router
    and a computed basePath.
  - **Adapter `nextjs`:** each route is a component named by its URL pattern
    that owns its file, registered by the package with the pattern as the
    label. Methods come from top-level exports and are marked possibly
    incomplete when they could be.
  - **Withheld, with notes:**
    - basePath or i18n: no label;
    - pageExtensions, or a config that was not read: no routes;
    - intercepting routes;
    - paths that cannot be a label;
    - middleware.
  - **Checks:**
    - Rust 255.
    - Oracles at SM14.1: 18 pass, 1 skipped.
    - The Swift validator accepts 36/36 dumps.
    - The worker, protocol, determinism, refresh and task-context suites.
    - A hostile nested-app layout publishes in about 2 s (it timed out before
      the repair).
  - **Review:** a light review found four majors (invalid labels dropping the
    code level, unread configs, false or incomplete methods, the hostile-file
    deadline). All were fixed, and the confirmation was PASS.
  - User acceptance is pending.
  - Details: [handoff](SM14_1_NEXTJS_HANDOFF.md). Opus 5.5 / xhigh.
- **SM13.2 — legacy removal, upgrade safety and determinism: complete, integrated `edbab80` (October 13):**
  - **Removed** (the user confirmed): the area editor and its role picker, declared
    roles in the app and Core, regrouping, node dragging and the old canvas
    layout (`WorkspaceCanvasModel`), and the dead `CodeMapView`/`LiveCodeMapView`.
  - **Moved:** the editor's Swift compiler-evidence Attach/Remove control is now in
    the area inspector's coverage section.
  - **Kept on disk:** `graph-layout-v1.json` placements (exactly as loaded,
    unread), the `graph_configuration` rows and declared roles. The graph
    configuration methods are deprecated for areas and roles.
  - **New checks** (`test_architecture_determinism.py`):
    - Same content, same map: cold, warm, cache wipe, restart, relocated and
      different-history runs.
    - A comment-only edit moves proof but no scene's layout input.
    - Data from the preserved pre-SM12 runtime survives the upgrade and a cache
      wipe, and the map is reproduced.
  - **Checks:**
    - `verify.sh` exit 0, now with the refresh, determinism and task-context
      suites and oracle facts through SM11.
    - Core 206; the Debug build succeeds.
  - **Review:** a light review found two majors (the compiler-evidence control
    was removed without saying so; docs still advertised editable areas). Both
    were fixed, and the confirmation was PASS.
  - **User acceptance (pending):**
    - the map without dragging;
    - Reset Layout;
    - the inspector's compiler-evidence control.
  - Details: [handoff](SM13_2_LEGACY_REMOVAL_HANDOFF.md). Opus 5.5 / xhigh.
- **SM13.1 — refresh on change: complete, integrated `72d9e2a` (October 13):**
  - **Watching:** the runtime watches each project refreshed in its lifetime
    (the app refreshes every project once per connection). Changes start a
    map run 150 ms after they settle.
  - **What counts:** paths the repository's own ignore rules ignore, files
    inside nested repositories, Git internals and other branches (each Atlas
    session's included) never count. A classifier thread uses
    `git check-ignore`, off the loop, with a per-path cache.
  - **Pacing:** runs are paced from the end of the last run: 5 s, or 60 s
    after a failure. Reconciliation runs every 300 s, or every 60 s once
    events are lost.
  - **App:** `activity.read` carries job statuses, and the app reads a map
    only when its status changes. Interval polling remains only as a
    fallback.
  - **Removal:** removal keeps the last map and the numbering for a re-add.
  - **Checks:**
    - The new live suite (6 tests, three passes in a row).
    - Rust 248, with a real-Git classifier test.
    - The worker, protocol, task-context, shutdown, runtime (56), cleanup
      and adoption (58) suites; the coordinator suite; Core 207.
    - The Debug build succeeds.
  - **Review:** a light review found five majors (restart, ignored folders,
    ignored files, pacing, removal). Round 1 confirmed those and found one
    more (submodule paths). All were fixed, and round 2 was PASS.
  - User acceptance is pending.
  - Details: [handoff](SM13_1_REFRESH_HANDOFF.md). Opus 5.5 / xhigh.
- **SM12 — architecture task context: complete, integrated `07bb71a` (October 13):**
  - **Capture:** New task offers **Systems** from the current map (up to 16;
    a selected entity is preselected; a preselected legacy area becomes its
    system).
  - **Validation:** the runtime (`architecture_task_context_v1`) checks a new
    capture against the publication it came from and saves it with the draft
    (`draft_context:<id>`). Launches carry it exactly, even after the map
    changes.
  - **Prompt:** providers that take a prompt get a "selected systems" block
    after the instructions and areas.
  - **Display:** the Run sheet, inspector and agent card show the systems, and
    the overlay anchors to them.
  - **Older data:** older runtimes are never sent the field. Old drafts and
    sessions are untouched and launch.
  - **Checks:**
    - The new live suite (5, including migration from a preserved pre-SM12
      runtime); the scope, protocol and runtime suites (7/6/56).
    - Rust 247; Core 207.
    - The app shell tests; the Debug build succeeds.
  - **Review:** a light review found one major (a hidden area preselection
    sent as a scope). It was fixed, and the confirmation was PASS.
  - User acceptance is pending.
  - Details: [handoff](SM12_TASK_CONTEXT_HANDOFF.md). Opus 5.5 / xhigh.
- **SM11 — FastAPI code-level slice: complete, integrated `62fe9de` (October 13):**
  - **Python binding layer:** deterministic and bounded.
    - Reads module top-level statements: imports, aliases, assignments,
      classes, calls, plus `if` (as conditions) and `try` bodies.
    - A name resolves at its use site. Names bound in unread blocks, or
      declared `global`, are unknown.
    - Bounded by nodes, depth, conditions, inheritance, modules, a
      matching-work budget and a pair budget.
  - **Registration:** FastAPI `registers` with literal prefixes. A settings
    default counts only when nothing (deployment environment, env file, image
    `ENV`, `.env`) may set the variable and no validator rewrites it.
    `environment_equals` is used only for fields without a default.
  - **Serving:** `serves`, through SM10.2's image mapping, to the stage that
    fills the directory.
  - **Binds:** settings fields bind to services that run Python and set the
    variable; engines bind to their setting.
  - **Redaction:** sensitive condition literals are redacted.
  - **FastAPI result:** the oracle's full SM11 slice, and FastAPI's
    completeness, all pass.
  - **Checks:**
    - Rust 245; Core 202 (the registration tree on real output).
    - Oracles: 17 pass.
    - The Swift validator accepts 34/34 dumps.
    - The cross-process check (516 files); the live suites.
  - **Review:** a light review found ten majors (bounds, false claims,
    secrets, services that do not run the code). Round 1 confirmed those and
    found three more in the repair code (function locals, the serves memo,
    validator scans). All were fixed, and round 2 was PASS.
  - **Checkpoint A:** SM01–SM11 are done. The user's acceptance of the map on
    FastAPI, the TypeScript corpus, ripgrep and Atlas is pending.
  - Details: [handoff](SM11_FASTAPI_HANDOFF.md). Opus 5.5 / xhigh.
- **SM10.2 — Dockerfile stages and Traefik labels: complete, integrated `f109062` (October 13):**
  - **Dockerfile reader:** a bounded, hand-written reader (stages, COPY/ADD,
    inherited WORKDIRs, opaque RUN, heredocs).
  - **Stages:** the stages a build reaches are components under the service.
  - **Packaging:** `COPY --from` gives `packages` labelled with the image path.
    The claim maps that path to the source tree through the image's own
    context copies, honoring `.dockerignore` and with bounded work.
  - **Traefik:** routes require the proxy's own Docker provider flag and
    socket mount. They honor `exposedbydefault` and `traefik.enable`; with
    constraints, or several services and no named one, they stay unresolved.
  - **Notes:** at most 256 are stored per adapter, and the rest are counted as
    omitted.
  - **FastAPI:** proxy → backend and proxy → adminer; backend packages
    `frontend-build` at `/app/backend/app/frontend` (= `backend/app/frontend`).
  - **Checks:**
    - Rust 235; Core 202.
    - Oracles: 17 pass.
    - The Swift validator accepts 34/34 dumps.
    - The cross-process check (516 files); the live suites.
  - **Review:** a light review found four majors (WORKDIR inheritance,
    hostile-build time, note memory, Traefik constraints). Round 1 left one
    (the matching charge by bytes). All were fixed, and round 2 was PASS.
  - Details: [handoff](SM10_2_DOCKER_TRAEFIK_HANDOFF.md). Opus 5.5 / xhigh.
- **SM10.1 — Compose contexts and the technology catalog: complete, integrated `a453e29` (October 13):**
  - **Full tier:** the worker now writes a full publication after the
    structure tier: every structure record plus Compose declarations. The
    runtime verifies an optional second status line from the same capture. A
    worker that dies between the two lines publishes the structure tier only.
  - **Compose contexts:**
    - Per directory: the default file plus its override (Compose's lookup
      order); other Compose files and each profile get separate contexts.
    - Services are homed with catalog technology and its basis (exact image
      repositories), or with a reference only.
    - Published ports are ingress, and `depends_on` is ordering only.
    - Configured endpoints resolve only to same-context services on a shared
      network.
    - Interpolation stays symbolic, and values, `env_file` and `.env` are never
      read into the publication.
  - **YAML:** pinned `yaml-rust2` 0.13.0 (MIT/Apache; notices in
    RELEASE_PACKAGING), read through a bounded, linear tree with node, depth,
    alias-node and alias-byte caps.
  - **Inspector:** shows the catalog match and its basis, or the reference.
  - **Checks:**
    - Rust 225; Core 202, including the real FastAPI output: the six-service
      default overview and the separate deploy context.
    - The worker and protocol live suites (two tiers, death between tiers).
    - The Swift validator accepts 34/34 dumps; oracles: 17 pass.
    - The cross-process check (516 files); the Debug build succeeds and
      codesign is OK.
  - **Review:** a light review found one blocker (alias text charged by nodes)
    and two majors (quadratic keys, citations after non-ASCII block scalars).
    All were fixed, and the confirmation was PASS.
  - User acceptance (Checkpoint A) is pending.
  - Details: [handoff](SM10_1_COMPOSE_HANDOFF.md). Opus 5.5 / xhigh.
- **SM09 — agent overlay: complete, integrated `07002ad` (October 13):**
  - **Badges:** sessions' changed files (review IDs, including untracked) and
    observed reads and edits go to the drawn system that owns them, by path
    ownership with no membership paging. Badges show counts, a
    requested-context mark and attention.
  - **Project header:** files the view doesn't draw count there.
  - **Session cards:** anchored beside the system owning the task's requested
    context (the project when none), in a lane that never overlaps the map.
  - **Runtime fix:** a package's root folder nested under a directory group now
    moves under the package (`reparent_groups`). Package focus scenes contain
    their folders, and changes inside nested packages reach their card.
  - **Checks:**
    - Rust 209; Core 201.
    - The controller test; the cross-process check (392 files); the oracles
      (17 pass).
    - The Debug build succeeds and codesign is OK.
  - **Review:** a light review found three majors (nested packages, untracked
    files, overlay cost). All were fixed, and the confirmation was PASS.
  - User acceptance is pending, with SM08's.
  - Details: [handoff](SM09_AGENT_OVERLAY_HANDOFF.md). Opus 5.5 / xhigh.
- **SM08.2 — native map views: complete, integrated `a33615d` (October 13):**
  - **Canvas:** each project's current scene (overview or focus) is laid out by
    the helper with native fallback, then drawn natively:
    - cards with previews, markers and "+N more"; ports; focus groups;
    - labelled dashed and solid edges with arrowheads.
  - **Header:** breadcrumbs and Back, Interactions/Dependencies, the context
    menu, honest status with Map/Retry, a "Native layout" label, and coverage.
  - **Input:** click selects and a blank click deselects. Double-click, the
    chevron or Return enters a focus scene; ⌘[ goes back. Dragging anywhere
    pans, and nodes never move.
  - **Panels:** an inspector (what it is, contains, connects, and evidence with
    redacted excerpts and stale/refresh), an outline panel beside the canvas,
    and Find over systems and connections.
  - **Removed from the map:** node dragging, area editor entry points and area
    arranging. Every project's architecture is now polled in the background.
  - **Checks:**
    - Core 196; the new controller test; the coordinator suite (updated for
      all-project reads); the graph-shell, layout, session-inspector and
      recovery suites.
    - A private Debug build (`build/SM08/DerivedData`) succeeded, and codesign
      is OK. Not launched.
  - **Review:** a light review found three majors (outline scrolling, fits after
    navigation, main-actor work that grows with publication size). All were
    fixed, and the confirmation was PASS.
  - **User acceptance (pending):**
    - text at 1:1, click targets, trackpad and mouse;
    - framing, deselection, Escape;
    - outline keyboard and VoiceOver access;
    - the 1120×720 minimum window;
    - two live sessions during navigation.
  - Details: [handoff](SM08_2_MAP_VIEWS_HANDOFF.md). Opus 5.5 / xhigh. No app
    launch, push or publication.
- **SM08.1 — map presentation model: complete, integrated `d9d4d64` (October 13):**
  - **Model:** AtlasCore `ArchitectureMap.swift` provides:
    - the honest states table, where every no-progress state offers an action;
    - navigation (focus, back, home, lens, context, reconcile);
    - layout off the main actor through the helper with native fallback,
      cached by view key (digest, engine and environment) in a versioned
      `architecture-geometry-v1/<project>.json`;
    - project packing, hit testing, Find, and inspector details for entities
      and edges.
  - **Checks:** Core 194, including 7 map tests.
  - **Review:** a light review found two majors (states without actions; the
    engine environment left out of the cache key). Both were fixed, and the
    confirmation was PASS.
  - Details: [handoff](SM08_1_MAP_MODEL_HANDOFF.md). Opus 5.5 / xhigh. No app
    change.
- **SM07 — projection model: complete, integrated `86e9341` (October 13):**
  - **Scenes:** pure AtlasCore `ArchitectureProjection` makes overview scenes
    (`down`, flat cards) and focus scenes (a group with boundary ports) for
    the SM01 contract. It follows PROTOCOL's context scope and selection
    rules, amended so that no context means the whole repository; SM05
    `children` is aligned.
  - **Content:**
    - Cards carry ranked previews, "+N more", ingress markers and
      disambiguated titles.
    - Edges are aggregated by direction, family, protocol and conditions, with
      member IDs and label bins measured from 12 pt text.
    - Ends outside the scope are listed.
  - **Models:** an outline that enumerates everything in scope, and an
    ownership index matching `owner(of:)`.
  - **Checks:**
    - Core 187; Rust 208; the projection tests (14).
    - The cross-process check: 392 identical files.
    - Fixtures: the generated FastAPI full publication and the real Atlas,
      ripgrep, taxonomy and excalidraw structure publications.
  - **Review:** a light review found three majors (nested focus, out-of-scope
    ends, PROTOCOL scope and selection). Confirmation round 1 found one more
    (out-of-scope containers in focus). All were fixed, and round 2 was PASS.
  - Details: [handoff](SM07_PROJECTION_HANDOFF.md). Opus 5.5 / xhigh. No app
    launch, push or publication.
- **SM06.3 — SwiftPM and Xcode: complete, integrated `b0a8fbe` (October 13):**
  - **Declarations:**
    - `Package.swift` is read as a literal subset with the existing Swift
      grammar, never executed.
    - Packages and target components come with ownership and local references.
      Computed parts carry a `manifest_unresolved` note.
    - `project.pbxproj` is read with the existing OpenStep parser, now with
      object spans.
    - Targets occur in an `xcode` context. Script phases are opaque
      `build_step` entities with their declared outputs. Local package products
      (by product name) and target dependencies are `references`.
  - **Checks:**
    - Rust 207; clippy clean.
    - The live suites.
    - Corpus oracles: 17 pass, 1 skipped. The Swift validator accepts all 17
      published corpus documents.
  - **Review:** a light review found two majors (a duplicated target wiping
    every declaration; quadratic product matching). Both were fixed, and the
    confirmation was PASS.
  - Details: [handoff](SM06_3_SWIFT_XCODE_HANDOFF.md). Opus 5.5 / xhigh. No app
    launch, push or publication.
- **SM06.2 — Cargo declarations: complete, integrated `f613a25` (October 13):**
  - **Declarations:**
    - Packages are `application` when they have a binary, otherwise `library`.
    - Binaries sit under their package: explicit `[[bin]]` (custom paths too)
      and implicit ones, following Cargo's `autobins` and edition-2015 rules.
    - Each `[workspace]` is a `cargo` context. Members are listed members (minus
      prefix `exclude`), the root package and in-tree path dependencies; a
      nested workspace is its own root.
    - Path dependencies, `workspace = true` included, are `references` with
      conditions: optional (`feature_enabled`, or an `expression` when several
      features enable it), `target_matches`, and dev/build `build_scope`.
  - **Shared builder:** membership matching charges every candidate. The TOML
    index interns table names, and occurrences are added once.
  - **Checks:**
    - Rust 204; clippy clean.
    - The worker and protocol suites.
    - Corpus oracles: 17 pass, 1 skipped.
  - **Review:** a light review found two majors (hostile-manifest
    time and memory; invalid subjects dropping every declaration). Confirmation
    round 1 found one more (the citation fallback). All were fixed, and round 2
    was PASS.
  - Details: [handoff](SM06_2_CARGO_HANDOFF.md). Opus 5.5 / xhigh. No app
    launch, push or publication.
- **SM06.1 — npm and Python packages: complete, integrated `4265d03` (October 13):**
  - **Declarations:**
    - `package.json` and `pyproject.toml` packages become `application`/`library`
      entities.
    - Workspace roots become `npm`/`python` contexts with member occurrences.
    - Scripts are opaque `build_step` entities.
    - Local dependencies become `references`, with dev dependencies kept as a
      condition.
    - Root ownership follows the fixture README rule.
  - **Budget:** declarations are budgeted (entities, relations, bytes) and phased,
    so a tight budget trims scripts and keeps every package.
  - **Hostile inputs:** indexed lines, capped patterns and a glob-work budget keep
    them fast.
  - **Checks:**
    - Rust 199 tests; clippy clean.
    - The worker and protocol suites.
    - Corpus oracles: 17 pass, 1 skipped (APFS).
  - **Review:** one light review found majors (hostile manifests, membership,
    lookups and tooling roots). Confirmation round 1 found two more: timeouts
    and the all-or-nothing budget. All were fixed, and round 2 was PASS.
  - Details: [handoff](SM06_1_PACKAGES_HANDOFF.md). Opus 5.5 / xhigh. No app
    launch, push or publication.
- **SM06.0 — source groups: complete, integrated `3f6e583` (October 12):**
  - **Source groups:** every structure publication carries `source_group`
    entities from `graph_config::discover`, with legacy area keys. Ownership
    reproduces the discovery membership for every file (truncation is reported
    by a note), and groups nest under covering groups.
  - **Grouping limits:** publish without groups, with an `analysis_budget` note.
  - **Oracle runner:** the new `scripts/run_architecture_oracles.py` publishes
    oracle cases through a private runtime and checks facts by ticket; synthetic
    cases run in `verify.sh`. Corpus run at SM06.0: 17 pass, 1 skipped (APFS
    `raw-paths`).
  - **Review:** one light review found two majors (grouping-limit failure, runner
    rule gaps). A confirmation found one more runner gap. All were fixed.
  - Details: [handoff](SM06_0_SOURCE_GROUPS_HANDOFF.md).
- **SM05 — publication store and client: complete, integrated `6997ced` (October 12):**
  - **Runtime store:** keeps the last verified publication per tier, restores it
    after a restart, runs one worker at a time and coalesces refreshes.
  - **Methods:** `read`, `records` and `children` (in memory, under 1 MiB) and
    `evidence` (inspection lane, descriptor-relative reads, redacted excerpts,
    stale on change). Error codes are stable and `architecture_map_v1` is
    advertised.
  - **Cache:** a per-project extraction cache.
  - **Swift:** non-fatal architecture reservations (bound 4), typed API and
    publication reassembly validated in full.
  - **App:** `InspectionKey.architecture` plus coordinator state per project.
  - **Checks:**
    - Rust 188; Core 173; the Swift architecture suite (13, including the live
      bridge).
    - The new protocol suite (6), the worker suite, the coordinator and
      graph-shell tests.
    - A private Debug build (not launched).
  - **Review:** one light review found three majors: the `children` reply budget,
    `.env` excerpt leaks, and home-scene scope. All were repaired, and the
    confirmation pass was PASS, with a randomized paging invariant check.
  - Details: [handoff](SM05_PUBLICATION_STORE_HANDOFF.md). No app launch, push or
    publication.
- **SM04 — analysis worker: complete, integrated `55680d9` (October 12):**
  - **Worker:** `atlas-runtime analyze` captures the repository with
    repository-local ignore rules only. It refuses unsafe index paths and never
    follows links or enters gitlinks, and it reads files once from the root
    descriptor. It re-checks HEAD, the index, the path list and file stamps
    after reading.
  - **Output:** a self-validated structure-tier publication under a per-run
    staging name. The runtime promotes it only for the current run, after
    verifying it off the control loop.
  - **Ownership:** each worker runs in its own process group (its Git children
    included), with a deadline and a stdin lifeline. Retries take new
    generations, and shutdown kills workers.
  - **Method:** `project.architecture.refresh` is served but unadvertised.
  - **Checks:**
    - Rust: 180 tests, clippy and fmt.
    - The new live suite (7 tests, 3 consecutive runs): failure hooks with two
      live sessions, retry, runtime death, shutdown, a crafted index, and
      sentinels that never run.
    - The runtime, inspection-shutdown, workspace-inspection and graph suites.
  - **Review:** one light fresh review found three majors: orphaned-worker
    writes, `../` index paths, and symlinked parents. All were repaired, and the
    confirmation pass was PASS.
  - **Model:** Opus 5.5 / xhigh.
  - Details: [handoff](SM04_ANALYSIS_WORKER_HANDOFF.md). No app launch, push or
    publication.
- **SM03 — architecture fact model: complete, integrated `a05273e` (October 12):**
  - **Contract:** `architecture_map_v1` in [PROTOCOL.md](PROTOCOL.md), revised
    before any code after a design review.
  - **Decoders:** the Rust and Swift decoders and validators follow the same
    normative error precedence. They share canonical bytes, derived IDs and hashes.
  - **Vectors:** an independent Python reference generates 129 shared vectors.
  - **Oracle fixtures:** 18 hand-reviewed cases (FastAPI default and deploy,
    ripgrep, Atlas, three TypeScript repos, 11 synthetic). Every citation is
    checked against its pinned commit.
  - **Checks:** both languages pass every vector. Rust and Swift agreed on 9,515
    differential documents. The full Rust (171) and Core (168) suites passed
    before the repairs, and the architecture suites passed after them.
  - **Review:** one fresh reviewer, kept light at the user's request. It found
    three majors (quoted credentials, quadratic containment, `children`
    ancestry); all were fixed. A confirmation pass found one regression
    (committed `${VAR:-default}` literals), now fixed.
  - **Not done:** per-case fresh source reviews for fastapi-default, atlas,
    excalidraw and synthetic batch A. They timed out; each extractor ticket
    re-checks its facts.
  - **Follow-ups:** SM06.1 must extend redaction for command text. SM07 should
    precompute ownership.
  - **Model:** Opus 5.5; effort high, then xhigh with Ultracode off.
  - Details: [handoff](SM03_ARCHITECTURE_MODEL_HANDOFF.md). No app launch, push or
    publication.
- **SM02 — layout helper: complete, integrated `4a99614` (October 12):**
  - **Engine:**
    - The signed `atlas-layout` helper hosts the pinned elkjs 0.12.0, which is
      hash-checked and ships with EPL notices.
    - JavaScriptCore runs in that separate process only, with a native deadline
      watchdog.
    - `LayoutHelperClient` owns the helper's PID, restarts it, recycles it above
      768 MiB and shuts it down after 60 s idle.
    - `FallbackSceneLayout` uses the native engine for any scene ELK cannot lay out
      validly.
  - **Decisions:**
    - ELK is the engine; overviews lay out `down`; layer spacing is 40.
    - **`allow-jit` is adopted on the helper only.** That gives a 3–15× speedup, at
      up to about 0.87 GiB of transient helper memory per dense layout. The user may
      override this.
  - **Track record:** every overview tested lays out, and about 81–85% of
    adversarial random focus scenes. The rest hit ELK 0.12 bugs and use native.
  - **Checks:**
    - 16 helper tests.
    - The full Core suite against the embedded helper and runtime: 161 tests, 160
      passed and 1 pre-existing skip.
    - The private app's strict codesign.
  - **Review:** four fresh review rounds. Round one: 52 agents, 2 majors fixed.
    Then repair reviews of 23 and 20 agents, and a final PASS. Every confirmed
    finding was fixed.
  - Details: [handoff](SM02_LAYOUT_HELPER_HANDOFF.md) and
    [decision](LAYOUT_ENGINE_DECISION.md). No app launch, push or publication.
- **SM01 — scene-layout contract: complete, integrated `a7d1305` (October 12):**
  - Delivered: AtlasCore `SceneLayoutInput`/`SceneGeometry` v1, the v1 bins, strict
    UTF-8 decoders, byte-order canonical JSON and digest, the input/geometry validator,
    the FastAPI/synthetic/hostile fixtures and the `NativeSceneLayout` reference engine.
  - Checks: 22 scene tests; full Core run 151 tests (150 passed, 1 pre-existing skip); the cross-process
    canonical-bytes check (added to `verify.sh`) passed; private native Debug build
    and strict codesign passed.
  - Review: fresh no-context Opus 5.5 / high workflow (48 agents) found no blockers.
    Its 14 confirmed and 2 critic findings were repaired. The repair review
    (14 agents) and a final delta review (PASS) followed, and all their findings
    were addressed.
  - The SM02 contract now lists the geometry obligations: ELK padding 56/24, port
    capacity/pitch, one section per edge, outline endpoints.
  - Details: [handoff](SM01_SCENE_LAYOUT_HANDOFF.md). Session metadata: Claude
    Opus 5.5; `/effort` reported high. No app launch, push or publication.
- **Systems-map second review — delivered October 12:** at the user's request, re-reviewed the map plan against source and the research workspace, asked seven product questions, and rewrote [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) as Opus-sized tickets SM00–SM18 with verified ground truth (G1–G26). [Findings and answers](REPO_SYSTEMS_MAP_REVIEW_2.md): the readable overview was flat, not compound; ELK order sensitivity was untested; new RPCs would hit the client's fatal timeout; map entities cannot pass the task-scope validators without a bridge; worker stdout is capped at 16 KiB. Next action is **SM01 — scene-layout contract, fixtures and validator** when the user starts implementation; the user frees disk first. Documentation only: no build, implementation, app launch or publication. Session metadata reported Claude Fable 5.1; effort unreported.
- **Release-session closeout — October 12:** the user ended this release session and requested cleanup/commits. Reviewed implementation `2d6b37a` and the subsequent release evidence/install-guide commits are on local main. Removed only this session's clean, merged temporary worktree and branch; retained logs, independent review, dependency inventory and both private app artifacts. Release work is stopped for this session; the separate indexing agent's edits/work remain untouched. Resume the release next action below only when requested. No push, publication, app launch or user-session interruption.
- **October 12 next-action confirmation:** re-read repository instructions and the revised SM01 contract after the user's status question. Next systems-map deliverable is SM01: qualify the signed layout helper, with deterministic geometry, bounded hostile inputs, isolated kill/restart and packaging/signature checks before fresh review and local integration. SM00 remains complete; the separate release-readiness queue remains open. Checkout was clean; disk recheck shows about 290 MiB available. No implementation started in this status-only check.
- **Current release assignment — October 12 parallel work:** the user assigned this agent release readiness while another agent owns repo indexing/systems-map work. Resume the R1–R5 release queue independently; preserve the other agent's changes and do not duplicate its map implementation/review. No new persistent goal or publication was requested.
- **Release result — inspection timeout containment:** `2d6b37a` is reviewed and integrated on local main. Slow graph/changes/diff/preflight reads now fail locally, retaining bounded wire/global admission through late replies and keeping sessions alive. Failure-before and two-live-Shell-session/restart checks passed; full affected Core build/tests **129, no skips**, fresh independent source review PASS, matching private native build and strict signature PASS. [Handoff](R2_INSPECTION_TIMEOUT_HANDOFF.md) contains commands/hashes/limits. The private app remains `build/UIRevision/DerivedData/Build/Products/Debug/Atlas.app`; the earlier private app is preserved at `build/ReleaseReadinessPreviousUI.app`. No app/provider launch, user-session interruption, Current promotion, push or publication.
- **Release preparation:** exact private embedded-runtime live-session check passed (one test, exit 0; `build/ReleaseReadiness-embedded-live.log`). Locked Apple Silicon normal/build dependency inventory is in `build/ReleaseReadiness-dependency-inventory.txt` (`cargo tree --locked --offline`, exit 0); dependency notice packaging is still pending. The install guide now explains Apple Git/Command Line Tools and verification, based on Apple documentation; missing-tool detection/rescan and clean-machine acceptance remain pending. No native rebuild is required solely for these documentation changes; the final Release must refresh its resources.
- **Release next action:** continue the unresolved real launch/map delay diagnosis and prerequisite/provider error/rescan work, then dependency notices/curated package resources and one final reviewed candidate. Do not repeat the repaired timeout containment. Reconcile the separate SM00 contract with its owner before claiming every newly specified map-plan acceptance case passed. Real-provider/UI/install acceptance, notary Keychain profile name, final source-matching regression/sign/notarize/staple and explicit publication instruction remain gates. About **327 MiB** disk free after the private build; recheck before native/Release builds. Only this session's isolated Core compiler cache was reclaimed.

- **Systems-map plan review — delivered October 12:** Claude reviewed the plan against source and the pinned corpus and revised [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) in place (now SM00–SM13). [Findings](REPO_SYSTEMS_MAP_CLAUDE_REVIEW.md): the FastAPI oracle used the wrong Compose context (override merge activates the private router, adds mailpit/playwright); tracked `.env` and global Git excludes need explicit rules; the settings validator breaks the planned DB code chain; analysis must not use the two-slot inspection lane; Kustomize and Atlas's scripted runtime embedding were unaccounted for. The revision moves the layout/signing gate to SM01, shows an opt-in preview at SM05 beside the unchanged legacy map, and uses a one-shot worker with a pure per-file cache. Session metadata reported Claude Opus 5.5; effort unreported. Documentation only: no build, app/provider launch or implementation.
- **Systems-map analysis / Sol handoff:** completed the requested further analysis and the original SM00–SM15 execution plan (superseded by the October 12 Claude revision), with task contracts, source touchpoints, completion checks, delivery checkpoints and a Sol bootstrap prompt. The [original research](REPO_SYSTEMS_MAP_PLAN.md) retains corpus/baseline evidence. New findings: expanded layout is unreadable on fit; a compact FastAPI projection fits 1056 × 428 at normal size; five repeat-tested layout cases are deterministic under canonical ordering; existing task-area IDs require a separate architecture-context bridge. Captured 25 exact source anchors for five manually reviewed claims, with remaining proof obligations. All corpus/probe/preview artifacts remain in `/Users/nayak/Documents/helpatlas/repo-map-research-2026-10-12`; only project planning documents changed here. The prior request targeted Sol implementation; the newer request adds Claude review first. The proposed later implementation target remains GPT-6.1 Sol / High without claiming the planning session's unknown selection was verified. All SM tickets remain pending. No new goal, app build, native UI/provider launch, implementation or publication. Native helper/signing, large-repo performance and UI acceptance remain gates; low disk space (about 235 MiB at follow-up start) must be rechecked before builds.

- **Release review:** User requested a thorough pre-publication review after the UI revision. [Findings and recommendations](PUBLIC_RELEASE_REVIEW_OCT12.md) identify a confirmed read-timeout/session-shutdown defect, unresolved real-launch/map failures, prerequisite/provider-flow gaps and missing packaged notices/icon. Review only; proposed implementation is not complete. Fresh independent Sol6.1 / High source review is at `build/PublicReleaseReview/independent-review.md`; one existing timeout test passed.
- **Phase:** October 12 user-requested thorough UI revision is reviewed and integrated at `b4e3b0e`; matching private Debug build/signature and affected checks passed. [UI revision handoff](UI_REVISION_OCT12.md) records design, tests, original failures, repairs and limits. Standing Sol / High override applies; parent selection is unverified. The persistent goal still reports paused from the prior session; no new goal was created.
- **Checkout:** local `main`, including prior reviewed R1/R2/R3 and wheel zoom plus the new UI revision. Xcode `atlas → My Mac` / Cmd-R builds this checkout into `build/XcodePlay`. No push or production/Current launch or interruption.
- **Next action:** SM00 (`2d6b37a`), SM01 (`a7d1305`), SM02 (`4a99614`), SM03 (`a05273e`), SM04 (`55680d9`) SM05 (`6997ced`), SM06.0 (`3f6e583`), SM06.1 (`4265d03`), SM06.2 (`f613a25`) and SM06.3 (`b0a8fbe`) and SM07 (`86e9341`) are complete (Checkpoint A-structure: every corpus repository has a truthful structure tier). SM08 (SM08.1 `d9d4d64`, SM08.2 `a33615d`) is complete: the redesigned map is in the app, and user acceptance is pending. SM09 (`07002ad`, the agent overlay), SM10.1 (`a453e29`, Compose contexts, the catalog and the full tier), SM10.2 (`f109062`, Dockerfile stages, packaging and Traefik routes) SM11 (`62fe9de`, the FastAPI code level), SM12 (`07bb71a`, architecture task context) and SM13.1 (`72d9e2a`, refresh on change) are complete. **Checkpoint A's automated work is done; the user's map acceptance is pending.** SM13.2 (`edbab80`, legacy removal, upgrade safety and determinism) is complete. **Checkpoints A and B automated work is done; the user's map acceptance is pending.** SM14 is split in three slices. **SM14.1** (`98c2247`, Next.js routes) is complete. **SM14.2** (`2260b94`, Express/Fastify registration), **SM14.3** (`13d87a9`, same-origin client calls) and **SM14.4** (`28f3834`, the dependency lens) are complete, so SM14 is done. **SM15.1** (`9818b52`, the runtime launch) is complete. The user decided SM15.2 (file-level Rust/Swift imports) waits until after release, so SM15 is done. Next is **SM16 — Go, Kubernetes, Skaffold and Kustomize** (Online Boutique), the last ticket of Checkpoint C. SM16 is split: SM16.1 (deployment declarations) and SM16.2 (the Go gRPC chain, frontend → `ProductCatalogService.ListProducts`). SM16.1 (`fd3ea93`) and SM16.2 (`2008ec2`, the Go gRPC chain) are complete. **Checkpoint C's automated work is done; the v1 release now waits on the user's map acceptance and the release gates.** **SM17** (`581ddd8`, measured limits and the [support matrix](MAP_SUPPORT_MATRIX.md)) is complete; its user-owned checks are pending. **The map tickets are done.** Next is the release queue:
1. The open R2 items: the private GUI `session.start` timeout (reproduce and settle it), then actionable missing-tool and provider errors with rescan.
2. Developer-only error text replaced; dependency notices; curated package resources; a simple app icon (the user chose blockers only, October 14).
3. SM18 / R4–R5: one frozen, signed Release candidate with the full backend regression and an independent release review, then notarization (ask the user for the Keychain profile name at that build).

The user's map acceptance, including SM17's checks, the real-provider checks and the install checks, gates the release.

**User decisions, October 13:**
- Rust/Swift: package-level dependencies only for v1.
- FastAPI frontend calls: listed, not drawn, in the default Compose view.
- Python HTTP-client calls: after release.
- Notarization profile name: ask at the final release build.

  Then the release queue above, one task at a time, with **one light fresh review per ticket** (user request, October 12). The plan's product questions are answered (scope table above). Release/UI/provider/notarization blockers remain in their linked handoffs. About 411 GiB of disk is free.
- **R1 result:** accepted external-writer boundary A, fixed-manifest permanent file cleanup, durable interruption status and File → Workspace Cleanup control passed fresh combined review at `907484b`. Review found and required an administration/index/operation proof repair; original failure and passing repair probe are preserved. Eight repaired embedded-runtime checks, 159 full Rust runtime tests, private build/signature and earlier scoped Core/ISO controls passed. See [R1 handoff](R1_CLEANUP_HANDOFF.md). User usability acceptance is pending.
- **Integrated repairs:** R2 `820d4d4` / merge `53e1b3a` restores expired relationship evidence; R3 `41809ce` supports current Codex literal-prompt managed terminal fallback. Fresh source reviews passed; real-provider/UI acceptance stays user-owned. Old A22 evidence/branch retained.
- **Artifacts:** prior reviewed signed candidate (predates wheel fix; refresh required before notarization) is `build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`, SHA256 `4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`, frozen artifact source `8944784` / shipping code `907484b`. `package-docs.json` and the final R5 artifact addendum confirm 86-entry extraction, signatures, current bundled docs and unchanged runtime CDHash. Gatekeeper exit 3 / stapler exit 65 remain exact-artifact notarization blockers. Earlier ZIPs remain preserved. Latest private Debug app is `build/UIRevision/DerivedData/Build/Products/Debug/Atlas.app` (reviewed UI revision, separate data, closed after checks); earlier private app is `build/R1Private/Build/Products/Debug/Atlas.app`; `build/Current` remains older accepted A21. Nothing was launched/promoted.
- **Release prep:** draft 0.1.0 release notes are in [the user guide](RELEASE_USER_GUIDE.md); final download/checksum/support details await acceptance and publication instruction. Packaging guidance now points to the already-reviewed frozen candidate. No source change or repeated backend gate was needed.
- **Morning checks:** [short checklist](MORNING_RELEASE_CHECKLIST.md) gives exact fixture folders and prompts. Separate clean Claude/Codex repos with several map groups are prepared under `build/ReleaseAcceptance`; the read-only cleanup repo remains under `build/R1ManualFixtures`. No real provider or app was launched.
- **Mouse-wheel fix:** `e0ff5c9` routes non-precise mouse wheel to cursor-anchored zoom, retaining precise trackpad pan/Command-scroll/pinch. Private build/signature and fresh independent source review PASS; computer-use precise scroll panned at unchanged93%. Physical wheel test belongs to user. Prior Debug app preserved; latest private app includes fix. [Handoff](MOUSE_WHEEL_ZOOM_HANDOFF.md).
- **Agent UI results:** user explicitly authorized running the checks and handing over blocked tests. Bounded private-app pass exercised inactive chat/project removal, full-row click, context menu, scroll over cards, dragging at 93%/47%, zoom, keyboard focus and incomplete-workspace cleanup refusal. Real Claude session.start timed out; restart recovered, failed-chat removal passed. Three focused synthetic backend tests passed. Actual provider/merge/eligible deletion, physical pinch, minimum-window resize and downloaded install remain pending. Own app/runtime closed; [details](R5_UI_ACCEPTANCE_HANDOFF.md).
- **UI follow-up plan:** user requested a quick plan before returning to their laptop. The checklist now orders UI1–UI6: chat/project removal, composer, click/menu targets, map gestures/spacing, narrow-window/keyboard/session continuity, then cleanup clarity. Existing fixes are integrated but manual acceptance is pending. Fix demonstrated functional defects first, then small labels/focus/clipping issues; no speculative redesign or agent UI testing.
- **Housekeeping:** finished R1 task branch removed; reclaimed about 1.1 GiB by deleting only the closed arm64 Debug compiler incremental cache after verifying no build/compiler was running. Source, binaries, workspaces, historical worktrees/evidence and Current preserved. Last observed free space about 1.5 GiB.

## Ordered release backlog

One implementation task at a time. These R IDs are release-sized slices of the existing L01–L11 campaign, retaining its standing user-declared GPT-6.1 Sol / High override and fresh independent source-review requirement. Never record the parent's unobserved model/effort as verified. **October 12:** the user decided that R4–R6 wait for systems-map Checkpoint C (SM01–SM16); release-readiness work continues in parallel but no candidate is final before the map tickets land.

| Order | Task / legacy owner | Status | Required result |
| --- | --- | --- | --- |
| R0 | Scope and workflow / L01 | Done | Eight decisions recorded; backend-first execution, user-owned UI testing, deferred list and concrete release gates replace the old queue. |
| R1 | Safe permanent workspace cleanup / L06–L07 | Backend/control reviewed and integrated; user acceptance pending | User can explicitly reclaim an eligible stopped workspace; active, dirty, unmerged, unrelated or changed targets are refused; interruptions never cause unowned deletion. |
| R2 | Close existing backend blockers / L08, L05.C2 | Inspection timeout containment reviewed/integrated; original private GUI launch/map delay causes remain open | Integrate the existing A22 recovery repair with current main; preserve session/process ownership and C2 removal semantics. No known reproducible data-loss, wrong-repository, lost-input or core-workflow blocker remains. |
| R3 | Claude Code + Codex release support / L09 | Current CLI contracts/fallback reviewed and integrated; authenticated acceptance pending | Document tested CLI versions; validate task submission, interactive input/approvals, output, stop/exit, changes and isolation. Missing tools/authentication produce actionable results. |
| R4 | Installable public candidate / L10 | Historical signed candidate retained; current source needs rebuild, notices, notarization and acceptance | Apple Silicon Release artifact, existing signing credentials verified, notarization/stapling and package integrity checked; install/upgrade preserves history and data. |
| R5 | Final verification + user acceptance / L09, L11 | Historical backend gate passed; new frozen source needs matching gate and acceptance | One matching final backend regression, migrations, embedded-runtime checks, independent release review and the user's manual UI/real-provider checks; no open release blocker. |
| R6 | Publish the accepted artifact / L10 | Await explicit user release instruction after R5 | Publish the exact accepted download/checksum/release notes only when instructed. A public-release target is not itself permission to push or publish now. |

### iso-code as a dependency (IS1–IS5) — October 16, user decision

The copied `Runtime/vendor/iso-code` leaves this repo; the user's open-source
ISO repository becomes the source of truth and Atlas depends on a pinned
commit, later on a published 0.2.x. Tasks, findings and rules:
[ISO_DEPENDENCY_PLAN.md](ISO_DEPENDENCY_PLAN.md). Pick them up in order;
each is one session with one light fresh review.

| Task | Status | Result |
| --- | --- | --- |
| IS1 | Done | Atlas's iso-code changes (safety fixes, owned-worktree profile, tests) are commits in `~/Documents/ISO`, branch `owned-worktrees-0.2.0`, tag `v0.2.0`; pushed to GitHub October 16 at the user's request. |
| IS2 | Done | Atlas depends on commit `f93cdd1` (Git, default features off); the vendored copy and provenance patches are deleted; notices and docs updated; full ISO-touching regression passes. |
| IS3 | Done (with IS2) | `docs/ISO.md` describes the edit-in-ISO, bump-in-Atlas workflow. |
| IS4 | Optional, later | Publish 0.2.0 to crates.io (user runs `cargo publish`); Atlas depends on the crate. |
| IS5 | Done in ISO `f93cdd1` | `attach`/`delete`/`gc` and the built-in adapters are default-on features; Atlas builds without them. |

### R1 — cleanup: three bounded deliverables

1. **R1.1 — settle the mechanism.** Read the current decision and failed-design findings in [L07.A2](L07A2_HANDOFF.md). Reproduce the relevant late-file/configuration/identity races in disposable fixtures. Select the smallest implementation that enforces the chosen refusal policy; do not resurrect the rejected trusted-status-helper proposal merely because its earlier journal slice passed. One focused independent safety review; if a genuine unresolved product tradeoff remains, report it precisely and work on independent release tasks.
2. **R1.2 — implement deletion and interrupted-operation handling.** Bind explicit confirmation to the original workspace, owner and expected Git state; revalidate during the actual operation. Cover live/racing operations, modified/staged/untracked/ignored files, unmerged commits, replacement paths/symlinks, missing paths, permission errors, cancellation, process failure and restart. Preserve source repositories, branches, session identity/history/output and creation baselines. No force-delete fallback, automatic cleanup, branch deletion or deletion based on PID age. Internal recovery records do not imply a user-facing recovery copy or restore feature.
3. **R1.3 — expose a minimal usable control.** Preview/refusal reason → explicit confirmation → truthful result. Workspaces retained after removing a chat/project must still be discoverable for storage cleanup, without bringing back a Removed/deactivated-agents list. Build the UI needed to use the backend; the user tests it. Do not claim space reclaimed until deletion succeeds.

Done means targeted destructive-safety/restart tests and independent review pass, the operation is callable through the app, and user acceptance is recorded. Existing A1 preview and A2.1 journal work stay completed; do not rewrite them without a demonstrated defect.

### R2 — finish repairs, do not restart audits

- Completed source repair: [R2 handoff](R2_EVIDENCE_RECOVERY_HANDOFF.md), frozen `820d4d4`, fresh review `build/R2Review/review.md`, integrated by `53e1b3a`. A22 source was reused without its GUI pipeline. The remaining checks below are candidate obligations, not instructions to repeat the completed transplant.
- Completed A22 transplant: repaired coordinator/inspector source matches frozen `dd981744`; relevant selection/removal/cache/retry regressions and combined source review passed on current C2. Historical 24/33-project UI evidence is retained; new UI acceptance belongs to the user. No Shell34 driver repair or replay is an automatic prerequisite under the new policy.
- Preserve current C2 behavior: removed chats stay out of the UI; only preparing/running/stopping tasks block project removal; stopped history and source/workspace files remain intact; re-add preserves referenced project identity. Correct protocol/support docs as behavior changes.
- Use existing session, PTY, Git, migration and recovery fixtures for affected paths. A newly reproduced safety/core-workflow defect enters this release queue; cosmetic, speculative or unsupported-feature improvements go to the deferred list. Historical unexplained failures remain visible and require disposition if they affect the chosen candidate; do not call them resolved merely because a later run passed.

### R3 — support two providers well

Test existing integration contracts and supported versions, not every historical/provider version. Verify literal prompt delivery, environment/path discovery, working directory, permissions/approval handling, output, stop/exit and session isolation. Atlas must not claim a turn finished means tests passed, infer structured activity from terminal text or change provider permissions silently. Reliable terminal/process fallback is acceptable when structured activity is unavailable and the UI labels it honestly. Do not require new deep telemetry/adapters for launch.

Current implementation: [R3 handoff](R3_CODEX_TERMINAL_HANDOFF.md), reviewed/integrated `41809ce`; installed metadata Claude Code 2.1.296 and Codex 0.162.0. October 14: the latest versions are always supported (scope table, `74e61ec`); installed now are Claude Code 2.1.299 and Codex 0.162.1. Supported managed Codex terminal mode submits the initial literal prompt without structured activity claims. [Provider contract](PROVIDER_RELEASE_CONTRACT.md) records exact capability/version gates and limitations.

Automated CLI/adapter checks use disposable repositories and synthetic fixtures. The user performs an authenticated real task with each provider as part of R5's manual pass. Missing credentials/billing access is a concrete human dependency, not a reason to start a new automation project.

### R4–R5 — one candidate, honest support

Reuse existing build/package tooling and fixtures. Produce a signed/notarized direct-download Release artifact for Apple Silicon and the current macOS baseline; validate the package and embedded executables. Reviewed R4 settings now make Release arm64/macOS 27.0 and disable injected debugging entitlements; Debug is unchanged. The tested host is 27.0.1. Developer ID signing is verified for the prepared artifact, but notarization is not. Follow the [packaging procedure](RELEASE_PACKAGING.md) and [R4 handoff](R4_RELEASE_HANDOFF.md). The post-R1 build, resource refresh and independent artifact review are complete; retain that historical ZIP as evidence; after the October 12 source changes and release repairs, build and verify a new matching candidate before notarization. Do not claim future-OS acceptance before testing it.

Check package extraction, installation, first launch, provider discovery, upgrade from a preserved copy of prior app data, session/history/baseline retention and recovery from failed setup. Agent checks CLI/data/artifacts; the user performs app/OS UI checks including the downloaded app's launch. Use private fixtures, never change real user repositories as acceptance work. Publish concise install/provider requirements, supported features/limitations, data-retention/cleanup behavior, privacy disclosures based on actual behavior, release notes and a support route.

On the frozen final candidate run the full backend/CLI suite, relevant Terminal/Core/model checks that do not drive the app UI, required hash-verified migration archives, formatting/static checks and embedded-runtime integration. Inventory UI-driven checks separately for the user rather than silently skipping them or running the old blanket UI gate. Reuse one source-bound passing result across parent/reviewer where appropriate; independent review checks evidence and focused safety concerns. Fix candidate failures and re-run affected checks; source changes that invalidate the final full gate require a new matching gate.

## User manual acceptance checklist

Provide one candidate and this short checklist, with disposable cleanup fixtures prepared by the agent:

- Install/open the downloaded app and upgrade a prior installation without losing project/session history.
- Run a real task with Claude Code and with Codex; exercise approval/input, review changes and an explicit merge in a test repository.
- Switch projects/panes while a task runs; confirm terminal interaction survives. Check window close/reopen and explicit stop/quit behavior.
- Remove a chat and a project with only finished chats; removed items stay gone, source files remain, retained workspaces remain available to cleanup.
- Clean an eligible disposable workspace and see disk-space removal; active/dirty/unmerged fixtures refuse without losing files.
- Check the bottom composer, full-row clicks and the redesigned map: opening a system (chevron, double-click, Return) and going back (⌘[, Back, breadcrumbs), panning by dragging anywhere including over cards, the outline panel, Find, and the inspector's evidence with "Show source". Report concrete blockers/tweaks; agents implement them and run affected code checks, user retests UI.

Essential controls must remain usable and keyboard-accessible. Record accessibility limitations honestly; a separate broad accessibility certification/performance research campaign is not required to complete every historical experiment before this release. A reported inability to use a core control is still a launch defect. The user explicitly authorized the October 12 bounded agent test pass, with blocked checks handed over; no GUI test-framework work is authorized.

## Deferred until after release

- Intel, older macOS compatibility, Mac App Store distribution. Future macOS compatibility is ongoing maintenance when versions are available, not an unlimited pre-release test matrix.
- File-level Rust and Swift imports in the dependency lens. User decision, October 13: package-level `references` are the v1 lens. The existing `rust_index`/`swift_index` resolution yields none on real crates or apps, so this needs a new resolver on the map's Cargo/SwiftPM declarations. Draft wiring: `build/SM15/rust-swift-lens-draft.patch`.
- Python HTTP-client call recognition (`requests`/`httpx` destinations, starting with `synthetic/unrelated-get`'s deferred `unresolved_destination` note); SM14 covers TypeScript/JavaScript clients only.
- Official Gemini/OpenCode support, more adapters, deeper activity telemetry, automatic provider installation or provider conversation attachment/resumption.
- Adapter/plugin/AI expansion beyond the selected systems-map checkpoint, general docking and unrequested visual polish beyond the October 12 revision. The requested map research/follow-up plan is complete; implementation is handed to the user's Sol session under the SM plan. Do not make every expansion-wave item a public-release prerequisite.
- Automatic/background cleanup, bulk cleanup, deleting unmerged/unsaved work, recovery-copy/restore features, branch cleanup, ISO setup/ports or GC.
- Execution after Atlas fully quits, remote execution, automatic task decomposition and verified test-result ingestion.
- Automatic app updating, billing/accounts and a marketing-site build. A usable download/release-notes page is sufficient for distribution.
- GUI automation frameworks, screenshot campaigns, open-ended performance traces, new evidence-sealing systems and promotion-helper projects. Investigate performance only for a demonstrated blocker, with bounded measurements.
- G13 diagnostic-wording/durability enhancements that are not demonstrated safety/correctness blockers. Keep existing merge recovery; do not waive a reproduced unsafe outcome.

## How to resume

**Latest assignment overrides the map-only startup below for the release agent:** follow the release assignment/result/next action in Now and R1–R5. Another agent owns indexing. The repaired inspection timeout does not need another implementation; map-plan acceptance beyond the recorded R2 checks remains separately tracked. Preserve concurrent source/docs and their ownership.

1. Read this worktable and AGENTS.md; check branch/status and preserve unrelated edits. Start from current main, not the old A22 checkout. The scope interview is complete.
2. Both plan reviews are delivered; do not repeat them. Follow **Next action**: SM00–SM17 are complete (SM15.2 deferred by the user; Checkpoints A, B and C automated work and SM17's measurements; user acceptance pending). **The October 14 coverage review added SM19–SM27 (Stage 8); implement them next, in order,** then the release queue and SM18 from [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md). Its Claude Opus 5.5 / high tags apply to SM implementation and fresh reviews.
3. For each SM ticket: define the result and checks, implement, run affected checks and an applicable build, obtain the fresh Opus review at the plan's granularity, integrate locally and update this worktable. The plan's product questions are answered; confirm only before SM13's legacy removal.
4. If a focused probe/tool repeats the same failure twice without a new finding, change approach or record the precise limit and continue independent review work. Do not build a new test framework or repeat unchanged full gates.
5. Commit finished work locally, update Now/status/next action and append one short log entry. Do not push, publish, launch production or interrupt user sessions.
6. A generic continuation follows Now. Implementation follows the revised plan and retained release gates, not every legacy L ticket. Do not repeat the settled interview or ask routine permission questions.

## Persistent-goal bootstrap

**Not created by the Claude plan review.** Inspect any existing goal before creating one when implementation resumes; do not duplicate it. The following scaffold remains for a later explicitly resumed implementation campaign.

The user previously authorized the overnight continuation scaffold. On explicit continuation, inspect the existing goal before creating anything; do not create a duplicate or silently replace an unfinished goal. If no unfinished goal exists and a goal is appropriate to that continuation, use the following narrowed objective without a token budget. The narrowed goal was created on the prior continuation; after the user paused and requested continuation again, the goal tool still reports `paused` and exposes no agent resume action; do not duplicate it or restore the archived all-features objective. Documentation-only scope interviews do not activate a goal. Existing tool-managed paused/status constraints still apply.

> Prepare Atlas's agreed public v1 for release: implement and independently review safe confirmed permanent cleanup, finish existing backend blockers, support Claude Code and Codex on Apple Silicon/current macOS, build and verify the signed/notarized direct-download candidate, pass the final backend/migration checks and obtain the user's manual UI acceptance. Preserve source/session/workspace identity and data safety; no automated UI testing, unrequested feature expansion, production interruption or publication without explicit instruction. Follow R1–R5 in docs/WORKTABLE.md and report concrete progress/blockers. Future macOS support is ongoing maintenance, not a claim of pre-verification.

## Waiting on the user

**Support contact (October 14):** Atlas Help tells users to report problems
to whoever gave them Atlas (the friends-first rollout). A public support
address or link is the user's to provide before a wider release.


Both systems-map plan reviews are delivered and the user answered the open product questions on October 12 (scope table): v1 waits for map Checkpoint C; the legacy editor is removed at SM13 (confirm at that ticket's start). The user frees disk before implementation. The release-only human/credential dependencies below remain.

R1 boundary answer **A** accepted on 2026-10-11: external editors, terminals and other processes using the workspace must stay closed until cleanup finishes. Atlas still refuses active agents, dirty/staged/untracked/ignored files, unmerged work and changed identities. This does not waive mechanism/restart review. [R1.1 findings](R11_CLEANUP_BOUNDARY.md) preserve the demonstrated external-writer limitation.

R4 also needs the name of the existing notarization Keychain profile; do not request passwords or secrets in chat. A valid Developer ID identity was verified, but a metadata-only default-service lookup did not identify a profile and does not prove none exists. The profile-name question has now been asked and is pending. R5 needs user-owned UI/real-provider/install acceptance on the final candidate; R6 requires explicit publication instruction. The eight release-scope decisions remain settled.

## Morning handoff

The October 12 [public-release review](PUBLIC_RELEASE_REVIEW_OCT12.md) supersedes older no-blocker claims and artifact next actions below. Its confirmed runtime timeout defect must be repaired before candidate freeze.

R1 `907484b` is reviewed/integrated on main, including the required intermediate-parent and administrative/index/operation evidence repairs. Original review failures remain preserved, and the repaired independent probes pass. R2 recovery, R3 provider contracts and R4 Release settings remain integrated. See the handoffs for exact tests, failures and limits; the user-declared Sol / High override applies while parent selection remains unverified.

The historical candidate was built/signed/packaged from `907484b`; it predates the October 12 UI changes and the new release-review findings. R5 full Rust159 and Core123 (no skips) passed; 20 historical runtime archives were hash-verified. The Release-runtime Python gate passed: 616 tests across 29 scripts, no skips/failures. ISO249 passed with four opt-in vendor stress cases ignored; four model CLI scripts and one pure Terminal transport check passed. Fresh candidate review confirmed the exact package and archives and found no blocker within backend/source/artifact scope. Evidence is under `build/R5Evidence` and `build/R5Review`; no UI automation/app launch. Public readiness still requires notarization and manual acceptance.

The user has returned; manual acceptance and the notarization profile name remain pending. The notarization profile-name question is pending; the private GUI session.start timeout now needs reproduction/disposition before acceptance. Final notarization/staple, user UI/real-provider/install acceptance and explicit publication instruction remain. Use [the morning checklist](MORNING_RELEASE_CHECKLIST.md); do not create new features or repeat passing gates while waiting. Disposable manual cleanup source repo: `build/R1ManualFixtures/atlas-cleanup-demo` (add it in Atlas; run a read-only task, then use File → Workspace Cleanup after it stops; source README and history must remain). No real user data was removed or modified, no user session interrupted, and no production/Current launch, push or publication occurred. Goal tool still reports paused despite explicit continuation, with no agent resume action; do not duplicate it.
