# Follow-ups from reviews

What reviews found and no ticket holds yet, moved here whole from the
[worktable](WORKTABLE.md) on November 6, 2026 (nothing dropped). The rule
(AGENTS.md; the roadmap's item 3): a minor gets a ticket or a Known-limits
line within the week it is found. The worktable's Next says what is being
worked; this list drains from there, one reliability ticket after every two
map tickets.

## Open follow-ups

- **Ticket: a runtime that exits early leaves its login shell stuck for
  good** (found December 21: 228 `zsh` processes, up to four days old, all
  from test runs; they use memory and process slots, almost no CPU).
  - **Cause:** `login_env::resolve` (`Runtime/src/login_env.rs`) runs the
    login shell in a session of its own, and only `resolve` itself ends it,
    at its 5 s deadline. When the runtime exits first, the shell's `printf`
    gets SIGPIPE; zsh exits from inside that write with stdout's lock held
    and runs its `zshexit` hooks; a hook that forks a subshell which
    flushes stdout waits for that lock forever, and the shell for it.
    Apple Terminal's own hook does this (`/etc/zshrc_Apple_Terminal`,
    `shell_session_update`), loaded when `TERM_PROGRAM` and
    `TERM_SESSION_ID` are inherited.
  - **Who meets it:** suites run from Apple Terminal
    (`test_host_remove_data.py` 122, `test_project_setup.py` 56,
    `test_runtime.py` 10, and 40 in the real home folder, their suite not
    known). The installed app has no Terminal variables and its log shows
    no start when those 40 began, so it needs a quit within seconds of
    opening and a similar hook in the user's own profile (not reproduced).
  - **Reproduced:** the same shell command with its pipe's reader closed: 6
    of 6 stuck with the two variables, 0 of 6 without them, 0 of 6 with
    them and `trap '' PIPE;` before the script.
  - **Fix:** (1) end the shell's session when the runtime shuts down; (2)
    don't pass it `TERM_PROGRAM`, `TERM_PROGRAM_VERSION` or
    `TERM_SESSION_ID` (already dropped from what agents get); (3) ignore
    SIGPIPE in the script, for a runtime killed outright. (3) alone misses
    a profile that prints after the runtime is gone. (4) The suites
    (`test_runtime.Client`) drop the three variables too: with them
    `/etc/zshrc_Apple_Terminal` also writes `~/.zsh_sessions` into a test's
    temporary HOME while its tearDown deletes it
    (`test_host_remove_data.py`, 3 of 10; 0 of 15 without them; RC23's
    regression runs).
  - **Checks:** a test that starts a runtime with the two variables, ends it
    before the shell answers (once by `shutdown`, once by SIGKILL) and
    finds no shell of its own left; it must fail on today's code. An
    ordinary start still gives agents the profile's environment.
  - **Beside it, tests only:** three `git config` processes were left the
    same way by tests that block Git's config read on a FIFO (the
    worktable's Known limits, "Test leftovers"): end them in those tests'
    tearDown.
- From the hook limit's review (December 21): an answer over 1 MiB is
  dropped and never said (`hook_limit.rs`, `ANSWER_BYTES`; about 20 tasks
  with very long shared paths): print it without keeping `told`. The 0.5 s
  after a hook's events also covers the saved-choice packets and working
  out the moment, which came before `reply`'s own 0.5 s, so an answer that
  takes nearly that long comes at the next hook. A hook's start (the
  agent's shell, loading the program from a slow disk) isn't bounded: with
  over 0.5 s there the agent still shows its timeout; raising the hooks'
  own 2 s is the remedy, and for Codex it changes the trusted definition.
- `git_ops`' `stopping_escalates_from_interrupt_to_terminate_to_kill`
  failed once in the full cargo test beside a build (the script hadn't set
  its INT trap 300 ms after it started; 5 of 5 alone, and the full set
  passed after): wait for its "ready" before the limit counts.
- From the SSH control test's review (December 21): no test makes SIGKILL
  the thing that stops a command (one that ignores SIGTERM), and the
  defence against inherited descriptors has none.
- From the test_store_hosts fixture fix's review (December 21): with its
  terminals now polling (an empty page instead of a failed first poll),
  the check that input sent while a host is disconnected reports an error
  (`test_store_hosts.swift:231`) can be satisfied by the disconnected
  host's terminal poll instead; it can't fail falsely, but it proves less.
  Dispose of that terminal before the check, or check the error's text.
- From RC23's regression runs (December 19–21):
  - `test_workspace_cleanup_preview`'s
    `test_shutdown_cancels_two_owned_preview_git_groups_and_retains_histories`:
    once, with six suites at once, the restarted runtime's preview didn't
    answer in 33 s and its shutdown took over 8 s (3 s alone, 5 of 5; the
    runtime unchanged since 0.5.1). Look at it before the next release.
  - `render_screens.sh`'s 10 s bar for a draw counts time asleep: a lid
    closed mid-run reads as 266 s draws.
  - The app tier's rules (`test_store_idle.sh`'s forwarding rule) run only
    in the full regression, so PH8's forward reached a candidate: a ticket
    that changes `Atlas/Models` should run `test_store_idle.sh`.
- From the 0.6.0 prep's review (December 19): Sparkle 2.10.0 and 2.10.1
  are out; Noon took 2.9.6 (the 2.9 line's newest, with 2.9.5's security
  fix) rather than a minor release just before a candidate. Read 2.10's
  changes and move to it after 0.6.0.
- From PH12's review (December 18), staying reachable:
  - the keep-awake power check rides the phone sockets' 1 s timer: with no
    socket served (a server that failed to start) an assertion taken at
    start isn't given back on battery, and a default-mode timer pauses in
    menus and modal loops (`IOPSNotificationCreateRunLoopSource` would be
    exact);
  - `PhoneKeepAwake` has no stopped state: a tick or a gateway `paired`
    event after `PhoneBridge.stop()` could take the assertion again (only
    where Noon keeps running after shutdown, as erasing its data does when
    the runtime didn't stop);
  - the gateway gives the app's sockets 150 ms to end on quit, so a `bye`
    queued behind a busy terminal's output can be lost, and its exit can
    take 0.15 + 1 + 2 s, past `PhoneGateway.stop()`'s 3 s before
    `terminate()`;
  - `PhoneBridge.accept`'s `onLine` and `onClose` capture their connection
    strongly (a cycle, pre-existing), so the app's connections are never
    freed; harmless today.

- From PH11's review (December 18), the relay kit's minors:
  - `scripts/test_relay_kit.sh` joins `verify.sh fast`, so the hosted gate
    builds iroh-relay cold (about 30 s on this Mac) and waits up to 15 s for
    the refused gateway; the hosted run's time against its 15-minute limit
    isn't measured;
  - `--pick-relay` candidates still carry any token in the gateway's
    arguments (only Noon's built-in default relays are candidates, and a
    token built into the open-source app is public anyway);
  - the kit check sets `relay_urls`, so the default the shipped file relies
    on (`https://<hostname>/`) isn't exercised there;
  - Change… shows the whole address, token included (Settings' row shows
    only the relay's name).

- From PH8's review (December 18), minors in `PhoneLinkController`:
  - a relay change cancelled by `stop()` during its 3 s wait for
    `relay_heard` still finishes, so it can serve the phones' sockets again
    and start a gateway after the bridge stopped (until Noon exits);
  - `relayAsked` and `relayHeard` are shared, so a cancelled pairing's
    re-pin could clear a concurrent change's answers (the modal sheets
    prevent that sequence today);
  - with no gateway in the app (a Debug build without it), Change… saves
    the choice while the old relay stays pinned;
  - Settings → iPhone's footer says "from any network", which an SSH-era
    phone reaches only with Tailscale (until PH10 removes them).

- From GH2 (November 20): Changes no longer has a File preview. Its views
  and setter went on November 23; left: `ChangesPreviewMode` and
  `SessionReviewModel.previewMode` (always `.diff`), and the coordinator's
  File-mode reads gated on it (`wantedFiles`' Changes file, the one diff in
  `tick`, the relist after `.changes`), with `test_file_viewer`'s
  `changesFileMode` and `test_inspection_coordinator`'s PL8 case. They're
  tangled with Diff mode's selection (`selectedDiff`, its recovery), so
  they need their own change. With them, what only File mode used now runs
  in harnesses alone (the review of November 23): non-empty
  `highlightedLines` into `FileContentView`/`FileTextView`'s tint drawing,
  `SessionReviewModel.diffHighlights` and the `highlights_truncated` label.
  Also from that review: an empty `exceptions = {}` on a synchronized
  folder now counts as none in `launch.rs` (Xcode never writes it);
  `swift_modules.rs` ignores a non-empty `explicitFolders` that `launch.rs`
  treats as an exception (older); `test_commit_controls`' `paneFits` leaves
  out Changes' footprint line and footer, so its 60 pt floor is a little
  optimistic.

- From PA5's reviews (November 20): `session.after.create` doesn't check
  the stored start against `session.start`'s own checks (fields, the title's
  size, options), so a bad request fails only when it would start (it then
  stays waiting with the error); a waiting task due at startup can delay
  the runtime's first reply by up to 5 s while the login environment loads;
  no notification says a waiting task started (NT1 has no category for it).

- From PA4's review (November 20): New Task asks for footprints only if
  the runtime has them when the sheet opens (one that gains them later
  isn't asked again); switching between a local and a host project, both
  with running tasks, releases the old ids on the new connection's
  coordinator, so those asks stay until the tasks end; the map's scope is
  rebuilt per owner in the sheet's body (cheap at today's sizes).

- From PA7's review (November 20): an update's news keeps the files of an
  earlier untold update only when the new one starts at its commit within
  30 minutes; a commit by the user between the two updates, or updates
  more than 30 minutes apart with no step by the agent between, lose the
  first one's files (an ancestry check, `merge-base --is-ancestor`, would
  cover the first). Looked at November 23: the runtime doesn't know whether
  the earlier news was told (the hook's `merge_told` does), so an ancestry
  check alone would re-tell an agent its own commits since as arrived from
  the branch; the news needs a told mark, or the union of both updates'
  paths rather than one diff.

- From the working pulse's review (November 20): when a task turns busy in
  the same update as a live move (a terminal task's write), its glow appears
  at the destination while the token springs there (0.35 s); during a glide
  each busy token runs two `KeepsScreenSize` timelines and a tag's text is
  laid out twice (render_map's gate passed with 6 agents); the gallery's
  own-tile cells draw the glow with the token, only the system row shows the
  map's layering. Seen while checking it: a tag's own dot pulse
  (`AgentDot`, a 27 pt disc) still spills over the start of the name.

- From the terminal sprint (November 20): TP8 (heavy output and many tasks
  on the Mac) waits for a Release performance report (the checklist's
  performance routine). TP2 (output stored off the loop), TP6 (a second
  channel for terminal traffic) and TP7 (saying when a computer's disk is
  the problem) weren't built: after TP1, TP3 and TP4 the numbers didn't call
  for them (ARCHITECTURE.md, "Terminals and output", has the bars); build
  one only if a host's `runtime.health` shows the need. Since November 23
  they are SSH_TYPING_SPRINT.md's ST7 (TP2, TP7) and ST3 (TP6), kept or cut
  by its ST1.

- From the map tokens' review (November 20): during a zoom-in glide a tag's
  frame already has its end slot's width, so two tags on one system can
  overlap until the glide ends; and since an agent on a whole-map tile is
  always a mark, a fifth agent on one file is only counted ("+N", no token,
  card, click or VoiceOver element) at every zoom, not only far out. Its
  confirmation added: agents sharing a tile, or on adjacent small tiles,
  sit side by side up to about 9.5 pt off the tile's middle, so on 8 pt
  tiles a mark's tile-sized hit circle lands on a neighbouring tile (as the
  old capsules' dots did).

- **From the blog's research (November 20):** the seven candidates were
  checked against the code and a second reading of the papers and became
  [PARALLEL_SPRINT.md](PARALLEL_SPRINT.md) (PA0–PA10, not started). What
  wasn't ticketed, and why, is at its end ("Not ticketed, and why").

- From the task-box fix's review (November 20): a task box or New Task
  sheet on a disconnected host's project is disabled with no reason given
  (the agent problem shows only while that computer is connected); a line
  such as "Reconnecting to <host>…" would say why. Also, the host's own
  refusal ("choose an installed executable using its absolute path") could
  name the agent and the path and say Rescan.

- One name per task (November 19): two tasks with the same name (the same
  instruction, no title yet) read the same to other agents ("“X” and “X”
  changed this file") and in lists; only the colour tells them apart.

- From the terminal-choice review (`agent_choice`, November 19): only bare
  focus reports are left out of a task's typing record; a terminal's automatic
  replies (cursor position, device attributes) also arrive as input. If Claude
  Code or Codex query the terminal mid-session (not only at startup), an idle
  open task could look typed-in near another task's `/model` and take its
  saved change. Check whether any input arrives with nobody typing (an
  installed-agent check over a quiet minute), and if so leave out replies too.
- From PL18c's review (the 760 × 600 window, November 19): in a window
  restored below 852 pt with a task's details open, the guide's first step at
  launch can run `showTasks()` before `WorkspaceModel.navigatorNarrow` is
  copied from `PaneLayout.narrow`, so the Tasks list stays crowded out and the
  callout falls back to the map's corner (seed `navigatorNarrow` from the
  window's first width, or rerun the step's `showTasks` when `narrow`
  changes). Crossing the 852 pt line calls no `onPresentationChange`, so the
  Explorer's reads start or stop at the coordinator's next pass. In a narrow
  window, All Tasks and starting a task save `detailsVisible = false` (by
  design; the checklist's PL18c row says what to expect).

- From Codex's upstream review to 0.169.0 (November 19), new hook capabilities:
  `PreModelRequest`/`PostModelRequest` (no matcher; session, turn, model) could
  show an agent thinking between tool calls (one more trust prompt: the hook
  definitions change); `CODEX_TOOL_CALL_ID` in tool commands' environment could
  tie a background process to its call (readable on Linux, restricted on macOS);
  environment-scoped hooks on remote executors, for SSH hosts later.

- From SK1's repair review (agent.skills, November 18): a SHA-256 repository
  ~~can still lose all its project skills~~ (fixed November 19: 88 bytes per
  object); any failing `rev-parse HEAD` reads as unborn, so a
  project whose `.git` is gone or unreadable shows no project skills with
  `truncated: false` (needs Git's exit code, 1 vs 128, which
  `GitReader::bytes` doesn't return); a file swapped for a FIFO between the
  stat and the open can still block; `committed()` starts `git config` after
  the deadline passed (killed at once); `plugins()` reads its JSON without
  checking the deadline. (`test_js_graph.py`'s evidence-budget case, 9–10 s
  of a 12 s wait, now waits 40 s: fixed November 19.)

- From AL1's review (agents' files on the map, November 17): the 120-line cap
  is per whole map, so several projects shown each draw 120; a file another
  listing already read waits out a pending retry's backoff instead of being
  shown at once; no tile-probe row draws agents' lines; agent and pointer
  listings keep separate attempt counters (the same file can be fetched
  twice); listings persist while the canvas is behind a file's tab; rounded
  bundle corners add about 1 ms at fit, a row already over 8 ms.
- From the launch sprint's reviews, PL7–PL25 (November 16):
  - PL7: a task whose workspace cleanup completed can never be renamed, yet the
    app still offers Rename Task… (and PL12's Push Branch… below). The app has
    no per-task "workspace freed" fact (only the runtime's cleanup journal),
    so disabling them needs one in the session list (looked at November 23).
  - PL9: the measure harness draws unified rows only; toggling side by side
    keeps the scroll's anchor only roughly.
  - PL11: an agent without hooks (a terminal provider) always times out on Ask
    Agent's paste wait; replaying a task's history can show the paste mode early.
  - PL12: the tab's text for a refused push; Push Branch… stays enabled after
    the task's workspace was cleaned up.
  - PL13: a reconnect that reuses the same client object (or an address reused
    by ObjectIdentifier) doesn't re-send the unsaved list (the runtime then frees
    nothing: the safe side); a helper kept alive by running tasks keeps its old
    setting until the app reconnects; a process scan that fails reports nobody
    using the workspace; on Linux `comm` is cut to 15 characters, so
    `tracker-miner-fs-3` isn't matched by name (it keeps the workspace).
  - PL16: check_user_text's skip rules (`log.`, `print(`) can hide a visible
    line (one, mapped by AtlasIssue, found); its self-test has no sample for the
    name rule.
  - PL22: a tmux server the agent started in the workspace is still followed, so
    a shell the user opens in it and keeps in the task's folder ends with Stop;
    the runtime-disconnect path stops without the tree at Stop (only processes in
    the task's places end: the safe side); the Linux build and the SSH fixture
    weren't run; a daemon whose middle process exits the instant it forks isn't
    recorded.
  - PL23: Play's Debug build may run in Xcode's coalition, so its crash reports
    aren't offered; the support mailbox must exist before a release points to it.
  - PL24: the task menu's "This task's branch" line is disabled, so its tooltip
    may not show inside the menu.
  - PL25: Apple's Git also reads `<CLT|Xcode>/usr/share/git-core/gitconfig` and
    `gitattributes`, which neither `git var` nor the fallback pins (root-owned).
  - A timing test, LaunchTransportTests' aLaunchFailingAfterItsTimeoutIsReported,
    failed once under load and passed on rerun.
- From PL6's review (November 16): each stored title adds an `events`
  row (at most one every 2 s while titles change). From the November 23
  review: tag characters and supplementary variation selectors stay
  anywhere in a title (invisible text a model reads, quoted to other
  agents; keep tags only inside a flag sequence if it matters); the soft
  hyphen, U+FFF9–FFFB, U+1D173–1D17A and U+2800 aren't dropped.
- From PL5's repair (November 23): Claude Code's options are refused by a
  list of the ones known to leave Noon's session or workspace; an
  allow-list would also hold against flags later releases add. The user's
  options come first on Claude's command line (`supervisor.rs` around 498),
  so a bare word naming a subcommand (`update`, `mcp`, `rm x`) would be
  read as one; not verified, likely failing on Noon's own options after it.
- From PL2's review (November 16): a cached probe answer is keyed on the file
  the agent's command resolves to, so a version manager's shim (mise, Volta,
  asdf) that doesn't change while the agent behind it is updated keeps the
  old answer until a Rescan or a restart; a start's probe still running when
  a Rescan forgets saves its yes after it; Claude's `--version` now runs on
  the control loop (up to 450 ms, every start while it answers no). Codex's
  `config.toml` is part of the key (its hooks' setting), from the runtime's
  `CODEX_HOME` or `~/.codex`, not the login shell's.
- From PL1's review (November 16): a supervisor that waited for the
  launch lock keeps its task listed `queued` until its agent starts, so for
  its setup (about 0.3 s) the row still says "Waiting for another task's
  workspace"; the row's wording names a task's workspace when a merge or a
  cleanup holds the lock (the ticket's words; the terminal names all three);
  a host's `starts.recent` `at` is the host's clock, so the report's
  `request_ms` includes the clocks' skew; a resumed task waiting for the
  launch lock isn't listed `queued` (it has no clock, as before PL1); a start
  that fails before its agent runs isn't recorded (deliberate).
- From the XP11 shell-write fix's review (November 20): in Claude Code a
  Bash command that reads a workspace file and writes one in a copy gets
  only the read's note, and one writing in both the workspace and a copy is
  told only about the workspace's files (one moment per hook call).
- From XP9's review (November 13): while a copy's Changes is shown, its
  task's own Changes polls at the background pace.

- From the SSH picker fix's review (November 13): on Add Project over
  SSH, `setup.notice` (set when a chosen subfolder resolves to its
  repository) isn't shown anywhere in the picker's sheet (as before).
- From XP5's review (November 13): a token whose agent moves into a
  project the map doesn't show parks beside the task's own project's
  block, not beside the block it was last on (so if the task's own project
  isn't shown either, the token leaves the map); overlay sessions are now
  computed per shown project for every task (a few ms per store
  publication at 20 projects × 20 tasks, never per frame).
- From XP3's review (November 13): a scope's row width reaches the disk
  only with its camera's next save; a scope of several projects with no
  width yet packs to the window's shape until its first fit (a resize
  re-packs it); a camera saved before XP3 is refitted only when more than
  one project is reported as the map appears.
- From XP2's review (November 13): ticking a project (eye, toolbar) goes
  through `WorkspaceModel.focus`, so it clears a selected system or file
  and refits the map, as every scope change does; a host with no projects
  leaves an empty section under its name in the toolbar's menu; the Tasks
  list's "Show Project on Map" now adds the project, like the project's
  own "Show on Map". From Play, check that the toolbar's menu opens (its
  items are the first toolbar menu reading the window's models).
- From XP1's review (November 13): while a computer is still reporting
  after launch, a kept set can show only one reported project; `only` is
  then nil, so Back, the new task's default and Go to File act as for All
  projects until the computer reports. Locate on Map now adds the task's
  project to the map instead of switching to it (the ticket's step).
- From SP6's review (November 10): a `tools.check` probe still
  running when the runtime exits isn't killed by it (bounded by the probe's
  2 s deadline); while the login shell is still read, an agent whose
  `#!/usr/bin/env node` needs the profile's PATH briefly reads "needs node"
  instead of "still looking" (the recheck corrects it).
- From SP5's review (November 10): in `TerminalHostView.bind`, `detach`
  runs `onIdle` (`trimStopped`) before the new presentation is attached, so
  in a rare case (two or more ended terminals over the limit at once) the
  new one could be evicted and the host stay blank until the next update
  (only a replay, no bytes lost); attach first or trim after the install.
- From SP4b's review (November 10): `AtlasStore.anyChange` is a computed
  merged publisher, so each canvas body pass may resubscribe (store it
  once); `check_store_observers.py` can't see a store aliased under another
  name or a nested sub-model read through an observed model not named
  `store` (none today).
- From SP4a's review (November 10): each row's "Noon told it N×" count
  filters every activity observation per row per refresh (cache the counts
  per activity revision); `TaskRowVisibility` keeps entries for removed
  tasks; the rows' refresh also runs while the Tasks tab is hidden.
  `measure_load.py` still models every task's Changes at 3 s (a worst case
  since the off-screen 15 s interval).
- From SP3's review (November 10): the live-resize notifications aren't
  filtered to the main window, so resizing Settings holds the map until
  that resize ends; while the documents pane shrinks, the held map's
  clipped edge may still take clicks over the divider for up to 120 ms
  after the drag (`allowsHitTesting(false)` while holding, or a
  `contentShape` on the outer frame).
- From SP2's review (November 9): a typed chunk waits behind the encoding
  of any earlier large request on the client's encode queue (a 4 MiB
  `files.write`) before it is admitted; inputs from many terminals still
  count toward the 32-request bound other requests face.
- From SP1's review (November 9): the vendored SwiftTerm is built with
  `-enforce-exclusivity=unchecked` in every configuration, so a run-time
  exclusivity violation no longer traps in Debug or tests either; limiting
  it to Release (or turning the checks back on for the test run) would keep
  a canary at some cost to Play's speed.
- From FD1–FD2 (November 9): nested repositories inside a folder being
  set up are skipped by the walk but not reported, and `add -A` records
  them as gitlinks (say so in the sheet); `git_unavailable` has no test
  (it needs Git removed); graceful shutdown doesn't wait for a setup's
  cleanup (the start-up sweep finishes it); the review's remaining gap:
  staging the user does within 21 minutes of a setup's start, after Noon
  was killed during its add and before its next start, is put back to the
  pre-setup index by the sweep (only the staging, never file content).
- From SH7's review (November 9): a `session.output` with `wait_ms` is
  validated (version, id) only when answered, so a bad one's error comes
  up to 5 s late; an error storing output while a reply waits is hidden
  (`unwrap_or(false)`), not logged.
- From SH0's Linux run (November 9): the suites in scripts/linux/skips.txt
  ran as root; run the Linux tier as a normal user so the cleanup and
  lock suites that interrupt with read-only folders prove Linux too, and
  look at test_workspace_cleanup_preview's Git LFS fixture collision.
- From SH0–SH2's review (November 9): a listening runtime's idle exit can
  drop a `session.start` from a client admitted in the same moment, and its
  accept thread keeps admitting during shutdown (close the listener first);
  requests already read from a displaced client still run after the new one
  takes over; `platform::git()` on Linux searches the runtime's PATH, not
  the login PATH SH0 named (a Git only in `~/.local`, linuxbrew or nix reads
  `git_missing`); a listening runtime's log rotates only at start; Linux
  `process_started` rests on `btime`, which a clock step moves (a merge's
  liveness check on a host); install.sh's "is it running" list is empty
  where `ps -eo` fails (busybox), so it could remove an older running
  build; with cargo-zigbuild installed every Play build also builds the two
  host runtimes (`remote-dev`).

- From FB2's review: when the relayout after a fresh edge summary fails,
  its new bundles stay straight until the next relayout; the old set's
  routing run isn't stopped when routing is put off (wasted work).

- From UI11c's review: a file line's first leg runs from its tile to the
  route's start on the frame's border, not the nearest border point, so it
  can cross its own frame's tiles (FB1 kept it: a leg to the nearest
  border would then run along the border to the route).

- From UI11b and its review: a shared channel takes its widest bundle's
  stroke, not their sum; frames
  smaller than a routing cell aren't obstacles; routing is stopped only
  between routes.

- Left from UI10 and its review: drop tiles, locators, bundles and edges
  of collapsed or out-of-scope projects (about 200 MB for ten large ones);
  a project left on its whole map behind another pane still retries a
  failing edge read once a minute. The other two items landed in SP4a
  (off-screen Changes polls back off) and SP2 (concurrent reply decoding).

- From UI9 (not done) and its review: the overlay built off the main
  actor; one shared pulse layer for busy tokens and rows (each still runs
  its own keyframe animator); a live move in the same pass as another
  block's move starts its trail at the old block position; a hovered
  token that moves under a still pointer may not report the pointer
  leaving.

- From UI8 (not done) and its review: marks under 3 pt as per-row
  strips; `isFrontmost` only when the hover's hit changes; the file sets
  compared by revision first; the probe's 100,000-file 12 pt case with
  lines is 9.8 ms (budget 8); below 0.01 pt a tile, a tall frame's lower
  marks can be culled.

- From UI7 (not done) and its review: the ticket's measurement (body
  passes outside the canvas during a pan, canvas passes a second under the
  soak's 8 agents) needs a Debug counter read from the running app; agent
  trails still spawn a Task with two sleeps per moved agent (one
  `TimelineView` would do); the tile hover re-hit-tests on each body pass;
  quitting within about 450 ms of a pan loses that pan's camera;
  `@State var memo = CanvasMemo()` allocates a throwaway object per view
  init.

- From UI6's review: the narrow-terminal hint changing the host's height inside `settleDelay`
  can flash the "N × M" badge; a column report queued by the previous
  task's host can land after a task switch.

- From UI5's review: the hover card's `TimelineView` stays in its VStack
  when no outside line shows (a possible extra gap, not measured). Not
  done from the ticket: a test that the outside line expires (the line is
  in an app view).

- From UI4's review: the toolbar's overflow at narrow window widths is
  unchecked.

- From UI3's review (FB1: "Map stale: …" stays red: it shows the failed
  refresh's error): community tints 0.58 and 0.75 sit on
  the blue and violet agents (aqua and green already did), so under the
  palette lens a token can blend into its frame; the selected row's
  neutral fill under the agent's wash is faint (about 1.25:1), for the
  user's visual check.

- From UI2's review: the colour legend doesn't list the amber connections
  and bundles, the selected frame's outline or the community tints;
  `project.coordination.read` also counts archived tasks; the tile hover reads the store
  on every change while shown.

- From UI1's review: a hidden bundle's file lines can all be cut away by
  the view while the line between the frames' centres would have crossed
  it (large frames whose connected tiles are off screen); the render
  probe's handover case measures lines inside one frame (the budgeted
  path), not 2,000 lines across many frames; asking for every frame in
  view supersedes requests more often (their replies are dropped; not
  measured on cal.com); `wantEdges` without tiles resets `attempt` to 0;
  batching past the 64 owners (the ticket's) isn't done: frames past it
  keep their bundles.

- From N11's review: after `/clear` Claude's background command counts reset
  to 0, so a shell that survives it makes the next reply read Running in
  background (settle to the current count instead); a lost move packet (a
  full socket buffer) leaves the forwarder on the new conversation but the
  observer unreset and nothing kept for Resume; the activity line says
  "(/clear)" for Codex too, whose command may be `/new`; a supervisor saving
  a conversation after `session.delete` leaves an orphan file. Not checked
  with a real interactive agent: `/clear` then Stop and Resume (the
  checklist row asks).

- From N8's review: the code graph's indexer has no stall watchdog, so a
  grammar's scanner that loops inside one lex call (Kotlin's did, at a
  file ending inside an annotation; fixed by a final newline) would stop
  every project's bases and deltas; a progress watchdog would bound any
  grammar. Kotlin's `private` top-level declarations are indexed and can
  attract likely same-package edges.

- From N9's review: a limit raised by hand in `scripts/file_sizes.txt`
  passes the gate; comparing it with `main`'s copy would enforce "never
  raise".

- From N10's review: the app refuses a whole activity page holding a record
  kind it doesn't know (N10's own `outside` was caught in review), so each
  new runtime kind must land in `ActivityObservation.validate` with it;
  skipping unknown kinds instead would end that trap. Also: a Read of the
  main checkout's `.git/…` counts as work outside; a FIFO planted as a
  worktree's `commondir` could hold the hook until Claude's 2 s timeout.

- From DB1's review: since the runtime's transactions are IMMEDIATE,
  `repository_identity::register` (re-adding a legacy project with no
  identity record) holds the write lock while it captures each task
  workspace's repository and worktree, so a slow capture (over 5–10 s) can
  time out a worker's write. Rare; it failed outright before DB1. Also not
  checked exhaustively: a write while an earlier query's rows are still
  being stepped on the same connection, outside a transaction.

- From N6's repair review: the
  shared web configuration discovery follows at most 500 targets, so an
  arbitrary-named config beyond that bound falls into the data-JSON group;
  array-valued `extends` remains unsupported. A config without a stored
  parse can be read twice on its first scan.

- From AC5's repair review: `noonLine` shows U+200D (a format character) as
  a space, so an emoji sequence in a task title shows as separate pictures.
- From AC4's review: an older runtime refuses `agent_tools: false`
  (`deny_unknown_fields`, no capability; only when the app and runtime
  differ); flipping the switch while a slow launch is pending makes its
  retry "a different launch" (fix the value per launch id, as
  `launchModes`); a failed `declare` is silent (the supervisor's stderr is
  closed); a user's or project's own server named `noon` would collide and
  get the pre-approval; under heavy load Codex's 5 s startup timeout may
  print an MCP start failure.
- From AC5's review: what Noon told an agent is read from the app's newest
  512 activity records of all tasks, so the row's count and the card's
  section are recent ("Noon told it 3× recently"); a lasting count needs the
  runtime to keep one per task with its last exchanges (as `last_touches`,
  AG-R2), read from the snapshot. A task told only a brief has no
  Coordination popover (it needs a coordination note); multi-sentence
  advice drops only its first "Noon: "; the card grows about 200 pt with
  five three-line entries.
- From AC3's repair review: `repository_path` opens the database on the
  request thread, outside the 2 s deadline (absolute or `..` paths only, one
  read-only row); `a/./b` isn't normalized; a path that resolves to the
  workspace root gives an empty path and its `asked` packet is dropped.
- From AC2's review: the code graph's read-only open waits up to 5 s on its
  first pragma before the hook's shorter wait applies; `since` marks paths a delta cut (8 at most, 400
  characters) as told; the brief counts live tasks among the 8 listed only;
  a failed Read is noted; NotebookEdit isn't covered; neither agent's
  PreToolUse (edit) note was checked end to end (the reads were);
  `ATLAS_AGENT_TOOLS` is inherited by a nested task until AC4 sets it.
- From AC1's repair review: a delta names at most 8 newly shared paths
  and says nothing of the rest (once told, they aren't named again: add
  "and N more"); `Facts::store` reads any open error as no index (a busy or
  damaged code graph says "Noon hasn't indexed this project yet"); `known()`
  reads the shared paths twice (16, then 256).
- From AC1's review: `Database::open_read_only` leaves an empty `-wal` and
  a 32 KiB `-shm` when the runtime isn't running (harmless to `open`; only
  `immutable=1` avoids it, unsafe while the runtime writes). The facts don't
  compare `forecast.json`'s `revision` with the current one (a superseded
  forecast reads as current; AF1 found the current revision lives only in
  the runtime's indexer, so a hook can't compare without the runtime
  writing it beside the forecast) and ignore its `truncated` (past 64 KiB every
  pair's paths go, so `file` reports no conflict). A failed `forecast.json`
  write waits for the next change; after a restart the old file serves
  until the first forecast. The forecast write can race a project's removal
  (a `.tmp` in a folder being deleted). The facts' statements aren't one
  read transaction (a base commit between them can mix counts). `owners.json`
  costs two fsyncs per project at startup on the control loop. `others` is at
  its 20 ms bar on 8 tasks of 5,200 changed files (20.7 ms p95).
- From AC0's repair review: Claude's instructions are counted to their first
  blank line, so Noon's must stay one paragraph (AC3's golden test can check
  it); the summary reads the turn's first request only, so the size of
  Claude's Noon definitions once ToolSearch loads them isn't reported
  (AC4 measures it); the not-pre-approved row was measured for Claude only.
- From AC0's review: the agents tier answers Codex's hooks dialog with
  "Trust all and continue" (`CODEX_PROMPTS`), which also trusts any other
  pending hooks of the user's; the collision scenario's usage hook makes
  that dialog appear on a machine's first run. `codex_usage` parses every
  Codex session log modified during the run (other sessions' too; only
  counts are kept). `agent_token_usage.numbers` would keep numeric lists
  under token-named keys (none in Codex 0.166). Claude's whole-task tokens
  leave out side requests (titles) its transcript doesn't hold. The
  scenario's `done()` accepts any change to `shared.py`.
- From N4's review: `build/Agents/ag0/findings.json` appends runs without
  the agents' versions or the time (the versions show only on the
  screens); `test_mcp_trust.py`'s Codex tool-approval pattern is broad and
  case-insensitive ("run … ping" matches "Skipping"), so a stray Enter is
  possible (none happened).
- From N3's repair review: `AgentTokenView.dotFrame` has no automated test
  (it is in the app target). Zoomed in, moving from a token's dot to its
  card crosses 30–40 pt of capsule that isn't the token; the 250 ms grace
  should cover it (a checklist row asks).
- From N2's review: zoomed out (the header's one line), a partial map whose
  code graph failed shows only the partial note; the failure is said once
  zoomed in.
- From MS9's review: a child folded into a "+N more" frame, selected from
  the outline, gets the whole frame's owners in its connection counts. The
  hubs query counts a self-import; `file_edges` doesn't.
  Non-UTF-8 paths miss both ways (lossy decoding).
- From MS10's review: `wantCommunities` doesn't wait while a retry is
  pending (a layout or a toggle during the backoff asks at once), and a reply
  doesn't cancel the pending retry (it then does nothing).
- From MS5's review: an import that would be ambiguous between a strict module
  and a dropped lenient one resolves into the strict one (likely); Go
  reports it ambiguous. A `go.work`'s own `replace` lines aren't applied.
- From SK2c's first realistic soak (`build/Soak/sk2c-realistic/`): one
  `session.changes` failed with "Git inspection failed: " and no message
  (not seen in the rerun or earlier runs). Say the exit code or signal in
  that error (`review.rs` `execute`), so a repeat can be traced.
- From SK2c's review: a path removed and written again sits twice in the
  watcher's order queue, so it can leave `written` early (its removal is
  then Git status's); a bulk delete sends up to 4,096 removals into the
  supervisor's 256-slot queue (one `queue_pressure` gap and a relist).
- P1.14b–c: the legacy graph (`project.graph`) still has three readers in
  the app, which move to the map's systems before it can go:
  - the legacy area inspector (`GraphInspector`, `.area`/`.dependency`
    selections);
  - a task's "Requested areas" popover (`TaskScope`);
  - the new-task sheet's area picker when systems aren't shown.
- EN3c (shared manifest parsing) was re-scoped: each manifest reader
  extracts different facts, so one shared parse would only move code. The
  one overlap worth it is RS1: the code graph's Rust analyzer rejects
  typical `Cargo.toml` files (its strict literal subset), so most crates
  get no edges. Loosening it changes the code graph's output, so it is its
  own ticket, not a refactor.
- From EN3e's review (follow-ups):
  - manifests past the cut are chosen by path order, so a root
    `Package.swift` can lose to folders sorting ahead of it (as with the
    old time cut);
  - a manifest withheld for size is `manifest_unresolved`, which doesn't
    make the map Partial;
  - all analyzers' time backstops together exceed the run's 120 s deadline
    (as before);
  - `5278506`'s message names `327055d` by mistake.
- From EN2's reviews (follow-ups):
  - a task's context still refuses a system of a kind this version
    doesn't know (the runtime's rule too);
  - children pages (`project.architecture.children`) decode closed;
  - a version 2 publication keeps its whole tree in memory (both sides);
  - Rust's process-wide cap of 16,384 interned unknown values has no
    Swift twin.
- From CO6's and FU1's reviews (follow-ups):
  - `symbols_truncated` covers the whole reply, so pairs compared in full
    also read "at least"; rows a small task leaves unused aren't passed
    on;
  - same-name definitions still collide in two TS `namespace`s, in two
    object literals' methods, and in `X.prototype.m = function`
    assignments;
  - renaming a class lists it and everything inside it as removed and
    added.
- From LM10a's reviews (follow-ups):
  - a `time` record isn't retried while the content stays the same, so a
    large file slowed past 2 s by throttling stays empty;
  - `overlay::apply` has no per-delta budget for symbols: after the
    schema 4 migration, a task's first relist makes every changed file in
    one delta (10,000 files about 30 s);
  - `make_symbols` opens the store with `Store::open`, which creates a
    database if the folder lost it after `base_done`.
- From LM10b's review (follow-up): when a task both adds and modifies
  same-named definitions in one file (a new `Z.__init__` plus edits to
  `A`'s), the second pass can pair the wrong ones (the changes don't carry
  the enclosing names CO6 computes).
- From ND4's reviews (follow-ups): a project whose coordination count
  failed keys its footprint without the overlay revision; a new base can
  regroup owners without a re-read.
- From ND1's reviews (follow-ups): the order's tall first row skews the
  lazy list's scroll estimate (a plain stack ahead of it would not); the
  note says "as they are now" while forecasts are updating.
- From EN1's review (follow-ups): the notices script skips any package
  without a source, not only workspace members; the runtime's manifest
  still lists grammars only `atlas-syntax` uses.
- Seen in ND4's review (unconfirmed): under heavy polling (50 Hz of
  `session.changes` and `activity.read`) one of five writes took 20 s to
  reach the overlay; unloaded, all landed in 1.7–2.9 s.
- From CO7's reviews (follow-ups): a task just started reads "Not
  forecast" for up to 30 s (it isn't yet); the plan's checked order
  (each next task forecast against the previous merges' result) isn't
  made, only the pairwise one.
- From RB3's review (follow-ups): a tracked folder turned into a
  submodule makes `git check-ignore` fail for the delta's added paths (it
  recovers at the next relist); the 1,024-source note's count changes its
  message, so it's logged again as it moves; rows past that cap still
  aren't marked stale.
- From CO3's reviews (follow-ups): the forecast's Git runs outside the
  inspection jobs, so shutdown doesn't drain it (a `noon-forecast-*`
  folder can stay until the next start); `stale` ignores a moved branch
  for up to 30 s; each order runs the whole coordination read (CO2's walk
  included) for its pair keys; the paths `diff-index` adds don't count
  toward the 256 MiB limit, and many stat-dirty files can make a task
  `too_many_changes`; a sparse checkout and Git 2.39 aren't covered by its
  test.
- From CO5's reviews (follow-ups): outside the popover a forecast shows
  without a stale mark in the 3–10 s before the next one; the
  popover is attached inside the button's condition, so it could reopen
  by itself if the note empties and refills while shown (unverified).
- From LM11's reviews (follow-ups): twice as many busy processes as cores
  can pass the 24 ms ceiling; a 6K view isn't probed; the script recompiles Core `-O`
  each run (about 50 s of `verify.sh app`).
- From CO4b's reviews (follow-ups): the ring's halo can
  darken a neighbouring tile's mark; notes are rebuilt on every snapshot even when nothing
  changed.
- From CO4a's reviews (follow-ups):
  - a base rebuilt under the same generation whose edges changed waits
    for an overlay change before dependencies are read again.
- From CO2's reviews (follow-ups): changed files past LM5b's 1,024
  resolved sources have no overlay edges, so they never show as
  dependents; `activity.read`'s counts don't include dependencies.
- From RB2's review (follow-ups): after a large build the kept
  connection holds its WAL at its largest size until the project is
  forgotten; a build that fails at once while the child is over its
  limit recycles only after the next delta.
- From CO1's reviews (follow-ups):
  - between bases, an orphaned live overlay is counted but not listed
    (RB1 sweeps it at the next base);
  - the coordination is the overlays' and so the base's: it differs
    from the app's own overlaps after a merge or commit on the project's
    branch until the next map, and on uncommitted files in the checkout.
- From LM5c's reviews (follow-ups):
  - the deferral never converges past 16,384 uncached files of one
    language while no base build comes (a cancelled or failed re-map
    after an update);
  - a deferred language isn't retried: its rows aren't marked stale;
  - the context caches are shared by every project and never cleared, and
    keep Go and Rust parses that hit the time limit;
  - past the analyzers' budgets a delta's edges can differ from a base's,
    with no note (documented).
- From LM5b's reviews (follow-ups):
  - when a row says D1 but the file holds D2 as it is read, D2's edges go
    on the row; if the file returns to D1 before its own delta, they stay
    until the next view change or relist (skip a file whose digests
    differ);
  - `Parses` bounds entries (4,096 a language), not bytes;
  - a changed file whose kept parse was evicted, and that can't be read at
    that moment, gets empty edges;
  - one delta at 250,000 files peaks about 106 MB above where it started
    (RB1 recycles the child after it when past the limit);
  - `mark_overlays_stale` commits after `finish_base`, so a crash between
    them leaves rows unmarked (the relist still fixes them);
  - an unchanged importer of a file the task added keeps the base's
    unresolved edge (documented).
- From LM5a's reviews (follow-ups):
  - deltas wait through a build's setup (store open, publication,
    listing) before its first batch;
  - deltas during a rebuild compare against a half-built base until its
    `base_done` relist;
  - a corrupt kept store isn't reopened until the next base build;
  - relists re-read every listed file with no stamp skip (a blind
    sampler relists every 10 s, up to 10,000 files).
- From LM9a's reviews (follow-ups):
  - after a relayout, marks built for the old tiles can show for a frame
    (bounds-guarded); tag marks with the tiles' revision;
  - a pending retry isn't cancelled by a later success;
  - after a failure, any code graph status change resends at once;
  - leaving and returning mid-read sends a duplicate the client refuses
    (`not_sent`), costing one 2 s backoff.
- Notes from LM4's review:
  - a new base re-lists every retained workspace of the project, each a
    `git status` once LM5 lists for real;
  - a `queue_pressure` gap marks a task blind until its next sampler
    batch.
- From LM8b's review: edge hits go ahead of `tileHit`. (Its other point,
  a fast lookup from a file index to its frame, landed: `tile(ofFile:)` is
  a binary search over the owner runs, found November 6.)
- **Flaky tests:**
- `test_codegraph_job.py`'s changed-files test is skipped under a release
  runtime (no knob to hold the watcher off), so a release regression no
  longer covers it.
- From CI1's review: the shell-read socket could take a larger
`SO_RCVBUF` so a loaded Mac drops no reads; `verify.sh` puts Homebrew's
Git (2.56 on the runner) first on PATH, so only code naming
`/usr/bin/git` is tested on 2.39 there.
- The `go_record_budget` note's text still names the project graph's 50,000
  limit (LM3c).
- Full screen beside the camera (`46f36e00`, review minors): during a
  display change the View menu can briefly read Enter Full Screen while
  Noon's full screen is on (choosing it still exits); the window can be
  resized from its edges or zoomed by a double-click while in it; if
  SwiftUI saves the window's state before quit runs (or after a crash),
  the next launch opens it the size of the display; fn-F and the green
  button's hover menu may use macOS's own full screen (unconfirmed).
- TP0 (November 20): `listen::tests::a_stale_socket_is_replaced_and_a_live_one_refused`
  failed in `cargo test` ("another Noon runtime answers on …/control.sock"
  right after the stale listener was dropped) twice in about ten runs
  (TP0, TP4's repair), passing on rerun; not investigated. Once more on
  November 20 (one unnamed failure in three full `cargo test` runs), and on
  November 23 (passed alone three times and in the rerun). Likely another
  test's fork holding the dropped listener's descriptor until its exec, so
  the stale socket still answers; the runtime binds once at startup, so
  only the test is exposed.
- TP3 (November 20): `review::tests::a_commits_filter_attributes_read_the_same_without_check_attr_source`
  timed out once ("Git inspection timed out") during `verify.sh fast`'s
  parallel `cargo test` and passed in four reruns; not investigated.
- TP5 left: SwiftTerm draws an echo at once only within 150 ms of a key
  (`interactiveInputDisplayWindowNs`, a constant in the vendored library);
  past a 150 ms round trip each echo waits the 16.7 ms display tick. Making
  it adapt means a recorded vendor patch. Performance reports don't split
  typing numbers by computer (local vs SSH) yet.
- TP4 left: on Linux the supervisor's main thread still scans `/proc`
  every 500 ms (its tree) and 5 s (`holding`, `carrying`: every process's
  fds and environment), a hitch in that task's echo on a host with many
  processes; moving them to a thread keeps Stop's look before any signal
  (PL22) and the main thread the only emitter.
- Seen under load in the terminal sprint's partial closing gates
  (November 20), passing when run alone: `test_store_hosts.sh`'s task-box
  case ("A host's task start reached this Mac or failed": it also fails on
  any `store.runtimeError` during the run); `measure_terminal_path.sh`'s
  64 KiB page p50 2.66 ms against its 2 ms bar (1.48 ms alone);
  `test_workspace_commit.py`'s signed commit ("Git inspection timed out").
- TP4 input repair minors (`a2973b5a`): a Ctrl-C waits behind up to 1 MiB of input
  instead of reporting "not delivered"; waiting input moves on the next
  pass (up to 10 ms), as nothing wakes the loop when the writer drains.
- TP4 review minors (`06372325`): a key arriving during the
  4 ms merge waits the rest of it. The parent's death is seen within 10 ms
  rather than at once (no wake after `disconnected` is set).
- TP5 review minors (`b5991a5f`): the runtime answers `session.input` once
  the chunk is queued, not written, so when an agent stops reading its PTY
  the supervisor's 16-chunk write queue fills and later chunks are dropped
  ("Terminal input queue is full"), at any number in flight (true
  backpressure: answer after the PTY write). A sent chunk whose answer is a
  non-ended error clears the queue while up to seven later chunks may
  still apply (was one). One terminal's eight inputs in flight leave 24 of
  the client's 32 request slots for other requests.
- TP3 review minors (`0a47bdc8`): on a disk-full or I/O error mid-batch
  SQLite may roll the whole transaction back and a later savepoint start a
  new one, so the records before the error are lost with only the failing
  one logged.
## From the final release review (October)

Minor findings of the final review (follow-ups): the "Checking finished
workspaces…" sheet can fail to appear when a SwiftUI alert is still
closing (checks still run); the Claude plugin's description still says
"Local Atlas session status" (`provider.rs:201`; changing it may cost a
re-trust); the site's "a workspace is freed once its task is merged and
stopped" can read as automatic; `validate_retained_wal` refuses a stale
`-shm` index that claims frames past the WAL's durable tail (unprobed,
needs a power loss). Other follow-ups: LF3 (merging Git LFS
changes) and ED1's editing follow-ups (in Git history:
`git show b53c49ae:docs/HISTORY.md`, "ED1").

- From MZ4's review (minor): a whole map whose systems were placed in rows (kept
  by the anchor) and whose next layout has no weights yet (a new file set laid
  out before its summary) is placed by the skyline once, a jump; honour
  `anchor.rows` before `placement`'s no-weights guard. None of the three
  measured maps uses rows (they fill 59–75 % of the pane).
- From MZ6's review (minor): a glide's names are found by drawing its end into
  nothing, and the levels that pass learns are put back afterwards; but a
  project with no level memory before the glide keeps the end's levels, so
  its first frame can start at the end's level near a threshold. Restore by
  removing what wasn't there (`WholeMapLevelMemories.restore`).
- From MZ7's review (minor): pointing at a frame in a system that shows its
  frames also lights that system's lines to blocks, including ones standing
  only for its other frames (the system is lit as the frame's container).
- From MZ8's review (minor): the render probe is noisy for a file's 200 lines
  spanning the view (p95 8.6–9.2 ms in four runs, 12.6–12.9 ms in one; the
  budget is 8 ms, the ceiling 24 ms; fit alone is 7.3–8.6 ms).
- From MZ8's review (minors): after a failed read of a file's lines, pointing
  at or selecting that file again asks at once, ahead of the backoff (only a
  user's action does it); the failure count is reset only by a success, so
  the backoff grows across files (capped at 60 s).
- From MZ9's review (minors): after merges a row of agent dots can be out of
  slot order (which four show and which go into "+N" isn't strictly by
  slot); during a zoom-in glide from far out, dots grouped for the end's
  scale can briefly sit on each other at the start; a merged row stays
  centred on its first agent's place, so others can be drawn up to about
  50 pt from their box.
- From MZ10's review (minor): `restoreInRange` clamps the camera saved in the
  store, not the live one; a pan in the 200 ms before it is committed, just as
  the tiles arrive, can be dropped (once per scope).
- From MZ11's review (minors): a Structure card shows its agent badge only
  in its full form (zoomed out, its tokens still show what
  agents do; a fixed-size badge in the name form is the cheap follow-up);
  ports and file cards switch form without the 85 % rule; the group's title
  at 11 pt touches its top border by 1–2 pt at 30 % zoom; the full card has
  an unnamed accessibility action that does nothing.
