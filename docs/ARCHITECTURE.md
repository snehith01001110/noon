# Atlas architecture

The native app is a client of a bundled Rust runtime. Storage, workspaces and
agent processes belong to the runtime, so they don't depend on SwiftUI view
lifetimes.

```text
Atlas.app (SwiftUI)
  ├─ AtlasStore, WorkspaceModel, InspectionCoordinator, ArchitectureMapController
  ├─ AtlasCore      typed protocol, RuntimeClient, map projection and layout
  ├─ AtlasTerminal  SwiftTerm views, TerminalRegistry, output replay, input/resize
  └─ atlas-layout   signed helper process: ELK (elkjs) in JavaScriptCore
        │ versioned JSON lines over private stdio pipes
  atlas-runtime serve
    ├─ exclusive data-directory lock; SQLite (WAL, FULL sync)
    ├─ workspace-create worker → restricted ISO → git worktree
    ├─ supervise: one supervisor per task → PTY → installed agent
    │    └─ hook sockets (claude-event / codex-event), Git status and Trace2 workers
    ├─ inspection lane: changes, diffs, merge preflight, map evidence
    ├─ merge worker (git merge --no-ff, journaled)
    └─ analyze: one map worker at a time → verified publications; file watcher
```

## Processes and ownership

- **The app** (`Atlas/`) holds presentation state only. `AtlasStore` owns
  one `RuntimeConnection` for this Mac and one per saved SSH computer. Each
  owns its tools, snapshot polling, inspections/queue, reviews, files, commits
  and recovery. `WorkspaceModel` holds the merged projects, tasks and selection,
  and `ArchitectureMapController` the map's scenes and navigation. Navigation,
  focus and closing panes never stop a process. Closing the window keeps the
  app and its tasks running; Quit asks about local tasks only. Remote tasks
  keep running: the app closes their relays and owned SSH masters.
- **AtlasCore** (`Core/`, Foundation only) holds the protocol types,
  `RuntimeClient` with framing, deadlines and bounded queues, the map's pure
  projection (`ArchitectureProjection`), layout (`LayoutHelperClient`, with
  `NativeSceneLayout` as fallback), agent identities and presentation models.
- **AtlasTerminal** (`Terminal/`) keeps one SwiftTerm view per visited task,
  keyed by runtime client and session. A view keeps consuming output while
  detached, holds its grid during a live resize and settles once into the
  grid and the PTY.
- **atlas-runtime** (`Runtime/`) is private to the app that launched it: no
  TCP port and no shared daemon. It also builds for Linux (x86_64 and
  aarch64, static musl with mimalloc, through zig), the runtime a host over
  SSH runs; what differs between the two systems is in
  `platform.rs` (child processes, priority, memory footprint and release,
  which Git runs, atomic renames). On a host it runs `serve --listen`
  (`listen.rs`): it serves a Unix socket in its data folder, outlives its
  client and exits after 15 idle minutes; `attach` is what ssh runs to reach
  it (PROTOCOL.md, "Connections"). Its subcommands are `serve` (the control
  loop), `supervise`, `workspace-create`, `analyze`, `index` (the code
  graph's indexer, below), `codegraph` (its export), `merge-output`,
  `claude-event`, `codex-event`, `attach` and `version`. `workspace-create` checks a task's
  worktree out with the runtime's environment and the repository's filters,
  its hooks and fsmonitor disabled (`workspace::clean_git`); only the merge
  runs the user's hooks.
- **What a child inherits:** its standard input, output and error alone (#240,
  `descriptors::spawn`), for every child that outlives the call starting it or
  runs the user's own programs. macOS marks a pipe close-on-exec only after
  making it, so a child started in between could hold it open for good.
- **atlas-layout** (`Helpers/AtlasLayout/`) runs pinned elkjs in
  JavaScriptCore in its own process, with `allow-jit` on the helper only. The
  client owns its PID, restarts it, recycles it above 768 MiB and stops it
  after 60 s idle. See the [layout decision](LAYOUT_ENGINE_DECISION.md).

The control loop serializes authoritative state changes. Slow work runs
elsewhere: preparing workspaces, inspection, merges and map analysis. So one
task's work never blocks another task's terminal. The app gives every request
a local timeout. A timeout fails that request without disconnecting. Only a
120 s watchdog or a real exit disconnects the runtime.

## Startup

What waits for what when Noon opens (SP6); nothing on the main thread waits
for the login shell or for a process to start.

1. The app resolves its data folder and starts the runtime's process off the
   main thread (`AtlasStore.startRuntime`; `Process.run()` is synchronous).
   Meanwhile the canvas layout, panes, workbench tabs and agent names are
   read together off the main thread (`LaunchReads`) and applied on it.
2. The runtime takes its data folder's lock, opens the database (SQLite's
   `quick_check` after a clean shutdown, which leaves a `clean-shutdown` file
   that this start removes first, the full `integrity_check` after anything
   else; then migrations, and unfinished tasks become
   `interrupted`), captures the reconciliation files, starts reading the
   login shell's environment in the background (RG1, at most 5 s; a shell
   still being read ends when the runtime exits), sweeps
   observer folders and restores what earlier runtimes left (retained
   workspaces followed, map folders swept, publications, repository
   operations, setups, unfinished merges). Each step is timed into `hello`'s
   `startup_ms` and the log.
3. After `hello`, the app reads its capability flags (local, no request),
   connects its readers and sends `tools.check` and the first `snapshot`
   together; "Starting…" shows until that snapshot is applied. The snapshot
   applies the projects and tasks, and the task whose terminal the details
   pane shows gets its presentation made there, so its replay is the first
   `session.output` asked for.
4. `tools.check` runs on a lane of its own and never waits for the login
   shell: before it is read, agents are looked for on the PATH at hand and
   the reply says `login_environment_pending`; the app asks once more when a
   snapshot says `login_environment_ready` (`ToolsRecheck`), and meanwhile
   says it is still looking for an agent not yet found. Starting a task, Git
   writes and `providers` still wait for the login environment, so an agent
   never starts with the basic one while the profile is being read.

## macOS notifications

`AgentNotificationLedger` derives completion, input, approval and error transitions
from snapshots. The first snapshot is a silent baseline; acknowledgements do not
rearm alerts. Newly reported runtime errors alert independently of provider state;
the explicit workspace-preparation cancellation outcome stays silent. A new turn or Resume does. Stop and background work are silent.
`AgentNotificationService` owns local UserNotifications delivery while Noon runs,
asks permission on the first eligible event (or from Settings), and respects the
saved category and sound preferences. It serializes deliveries, discards events
superseded while permission or scheduling waits, and replaces each task's alert.
Continuing, archiving or viewing a task removes its alert. Clicking opens its
terminal, including a click received before the first snapshot; navigation never
changes process ownership. An alert's words come from `AgentNotificationText`
(NT2): what happened as the title ("Agent needs approval"), then the task's name
(cut at a word to 60 characters; off with "Show task titles in notifications")
and its project as the body, with no other prompt text, transcript or terminal
output. Delivery is injected in the
CLI harness so automated checks never request permission or display real alerts.

## Persistence and identity

State lives in `~/Library/Application Support/dev.thenoonlight.atlas/`
(mode 0700). SQLite runs with WAL, FULL synchronization, foreign keys, an
integrity check at startup (`quick_check` after a clean shutdown, the full
`integrity_check` after any other; "Startup") and transactional migrations. A newer or corrupt
schema fails closed and is never replaced with an empty store.

- **Projects** are identified by Git's canonical root and common directory,
  with device and inode recorded at registration. Subfolders, symlinks and
  linked worktrees resolve to the same project. A replaced repository at the
  same path (another inode) is refused.
  - A directory is the same while its path and inode are (RID1). The device
    number is kept as information: macOS numbers a volume when it mounts it,
    so after a restart the same folders can have another one.
  - ISO compares the same way (`DirectoryIdentity::same_directory`,
    `OwnerIntent::same_owner`), and so do Atlas's checks of a task's owner
    intent against its project's binding and its stored owner (resume,
    cleanup preview and commit, reconciliation, adoption).
  - A cleanup interrupted before a restart is finished after it: its record
    holds no volume number.
- **A folder becomes a project** (FD1, FD2): `project.inspect` says
  whether a chosen folder is a repository (then `project.add` takes its
  root), a repository with no commits, a plain folder, or one Noon refuses
  (the home folder, a volume, Desktop and the like, unwritable, over
  1,000,000 entries). For the middle two, `project.setup` (with the user's
  consent) runs `git init -b main` in a plain folder, writes a `.gitignore`
  for the heavy folders the user leaves out (only when there is none),
  `git add -A` and the first commit, and the project then enters through
  `project.add`'s identification and registration, as every project does.
  The job is journaled in `metadata` (`project_setup:<id>`) before it
  writes anything, so a Noon stopped midway is put right at its next start:
  a made commit is registered; otherwise what Noon created is removed, a
  `.git` only when the journal proves Noon made it (its inode and birth
  time) and it holds no commit, and a repository's index is put back.
  Nothing it found there is ever removed. `PROTOCOL.md` has the details.
- **Tasks (sessions)** have a client-generated UUID, the workspace
  `workspaces/<uuid>` and the branch `atlas/<uuid>`. Intent is committed
  before any side effect. Repeating a launch UUID returns the existing record.
  States are `preparing`, `running`, `stopping`, `stopped`, `exited`,
  `failed` and `interrupted`. On startup, unfinished tasks become
  `interrupted`. The runtime never signals a PID read from disk.
  `failed` is a launch whose agent never ran. A task whose supervisor goes
  without reporting an exit after its agent ran (killed, or ended by a signal to
  Noon's whole process group, as Stop in Xcode can send) is `interrupted`, so
  Resume takes it; what older versions left `failed` that way becomes
  `interrupted` at startup.
- **Resume** (`session.resume`) starts an ended Claude Code or Codex task
  again in its workspace with the provider's own resume
  (`claude --resume <id>`, `codex resume --last`), after proving the
  workspace identity again.
- **A task's temporary folder**, `task-temp/<uuid>` (0700, on the
  workspace's computer), is its agent's `TMPDIR`, through a short
  `/tmp/noon-tmp-<uid>/<uuid>` link. It stays across Stop and Resume and goes
  with the workspace or the task.
- **Attachments** (AT1, `attachments.rs`): the files a user attaches to a new
  task are in `attachments/` of that folder, never in the workspace (Changes,
  a commit, a cleanup would see them), the database or the prompt. They
  arrive before the task exists, in `attachment-uploads/<uuid>/`: a file
  is there under its own name only once its size and digest were right.
  `session.start` saves the task, which lists them, then moves the folder
  with one rename; a runtime stopped in between does it at its next start. A
  task waiting for a merge keeps its uploads until it starts; removing it, or
  a day without a task, removes them.
- **Agent identities** (the slot that picks a color; never shown as a
  number) are app-side, in `agent-identities-v1.json`. A task and its agent
  go by one name, the task's (`SessionRecord.headline`: the user's
  `session.rename`, else the agent's conversation title, else the
  instructions' first line); the runtime tells other agents the same name.
  A name the file held from before is given to its task once. Open document tabs are app-side too, in
  `workbench-v1.json` (by root and file ID, never file content); how they are
  split into groups is in `workbench-groups-v1.json` beside it.

## Hosts over SSH

SH3 provides the connection; SH4 routes it through the app. SH5's `HostServices` holds the app-lifetime SSH owners and ephemeral
`SSHAuthenticationConsole`s. The sheet picks a saved/configured/manual host,
shows its raw authentication terminal, then browses `host.folders` and adds a
repository through the owning client. Each host has a navigator section and
explicit reconnect/disconnect/stop/remove actions. Authentication input is bound
to a master's generation; cancelled/old queued input cannot reach a new master.
Local Finder/editor actions require a proven local `FilesRoot` at their shared
boundary. Remote copies carry the alias and Open in Terminal writes a private,
self-deleting command with separately quoted SSH arguments and folder paths. Core's
`SSHHost`, `HostStore` and `SSHConfigReader` keep a bounded, validated
`hosts-v1.json` and suggest literal aliases from the user's SSH config and
Includes. OpenSSH resolves their actual settings. These Core files stay
flat so existing command-line harnesses compile them with the rest of Core.

`RuntimeDirectory` remembers each project's, task's and draft's owner, rejecting
cross-computer collisions atomically. Routing never falls back to this Mac.
A disconnected computer retains its snapshot; requests wait for a new relay's
first current snapshot before its identities become writable. A retained task
still routes by its own owner after its project is removed. Documents use one
`RoutedDocumentFileIO` for their lifetime; changing selection or reconnecting
never rebinds an in-flight save. Each document's owning connection controls
whether it can save, with a second capability check at the write boundary.

The Mac keeps the global agent roster, including offline computers; supported
helpers receive `agents.identities.set` (the local helper receives the global
roster, each remote helper only its tasks). Saves are serialized. Projects carry
`folder_present` from their owning helper: one stat per project per snapshot,
including on slow home directories. Remote paths are never statted on the Mac.
Diagnostics include bounded, redacted per-computer app/helper logs, with an
explicit note instead of trying to read a remote publication locally.

`HostConnection` is an actor with idle, connecting (master/probe/install/
attach), connected, reconnecting, connected-elsewhere and failed states.
One cancellable loop owns the attempts; serialized lifecycle operations
prevent concurrent connect/disconnect/sleep/stop paths from publishing stale
clients. Backoff is 1, 2, 4, 8, 16, 30, 60 seconds with ±20% jitter. The app
subscribes to injected `NSWorkspace` sleep/wake notifications, serializes them,
and restores all saved hosts after their load independently of local readiness.
An initially offline saved host retries; a new manual address fails once.
Host-key, authentication and unsupported-platform failures stop retries. Joining
an existing prompt keeps its master/input; explicit Reconnect restarts immediately.
Sleep cancels the relay/attempt loop and publishes reconnecting without changing
cached task states. Duplicate wakes and explicitly disconnected/replaced hosts do
not attach. A bounded five-second `hello` heartbeat detects a dead network even
when the local control socket still answers; only its timeout retires an owned
master, while an ordinary relay EOF reuses a healthy master. A runtime's `replaced` frame ends automatic reconnects;
only an explicit reconnect can take over again. `RuntimeTransport.local`
keeps the existing child process; `.process` starts a relay, and
`RuntimeClient.disconnect()` closes it without sending remote shutdown.
With ST3, a host helper can bind a second channel to the primary connection
on the same OpenSSH master. Terminal controls and output have their own
reader, reply queue, and writer. The terminal channel ends with its primary.
If only the terminal channel closes, the primary keeps serving new terminal
requests and the application's terminal registry keeps its existing clients.
Remote terminal presentations read only while attached (ST4). A hidden
presentation keeps its cursor and emulator. On attach it reads the retained
backlog without answering its old terminal queries, then resumes waited polls.
On a negotiated terminal channel a shown task keeps two ordered output
polls in flight (ST5). The host advances their cursor as it sends their
pages. After a failed poll or channel change the app resumes from the last
chunk it displayed.
Periodic SSH snapshots use the last tag applied on that connection (ST6).
Unchanged replies leave the store and its observations in place. A reply with
only the latest file touches keeps the rest of that connection's snapshot. A new
connection, explicit refresh, or activity recovery asks for the full snapshot.
A fresh task terminal on SSH draws a small preview of its newest retained
output first (ST11). An oversized chunk can contribute just its suffix to the
preview. While the app restores earlier terminal modes, it reads one live
page at a time and requests smaller replies. Earlier history pages start small,
adjust to the link and wait for visible output to catch up after a switch.
They also give pending resizes a turn before requesting another page. For a running task the app
restores earlier terminal modes from the primary channel before accepting input.
For an ended task the older pages are fetched
on scroll-up. A fresh emulator reconstructs the view and restores the
viewport without replying to queries in the older pages.
Stop Helper sends explicit shutdown and disables reconnect first. SH8's automatic
update sends only negotiated `shutdown {if_idle:true}` after the task and
terminal lists are idle, rechecks cancellation and waits for the old relay's
exit and framed stdout EOF before attaching the new binary. The runtime's data lock arbitrates process
ownership; a conditional refusal leaves the old helper serving. A `replaced`
reason at exit ends connection intent rather than taking over. A helper with a
higher numeric release version/build counter remains running and asks the user
to update Noon; unknown labels or missing conditional-shutdown capability require
an explicit Stop. Same-version/counter development rebuilds can switch when idle.
`HostHelperUpdate` travels in the connected state for the host row and both
terminal views (ST2). Update Now lists this relay's running tasks and shells.
Confirmation validates the same relay and current work before sending stops or
closes. It holds that relay's task resumes and terminal opens during the drain,
and lets closed shells' hang-up grace elapse before the monitor uses conditional
shutdown. Workspaces are kept. Eligible tasks can resume. Build text is bounded
to a validated 128-byte label. Installed old helper/supervisor paths
are retained using full executable paths, including a home containing spaces.

SH7 keeps SSH compression off explicitly on the owned master and relay. Its
private calibrated 80/200 ms RTT measurements find about 1.5% whole-map benefit at 80 ms and a slowdown at 200 ms,
below the 30% threshold, while 200-character echo p95 remains within RTT + 40 ms. Every whole-map file page
is read with stable revision/publication and an exact 100,000-file count.
A multiplexed relay inherits the master's negotiation, so an injected compression
setting applies at both sites. Handshake remains 60 s, install 10 minutes with
progress, inspection 25 s and activity 5 s. `RuntimeTerminalTransport` already
uses `output_wait_v1` with a two-second wait; pending output's fast path stays
immediate. Full measurement and load scope/limits live in `build/SH7/`.


`SSHAuthenticationTransport` in AtlasTerminal implements Core's injected
`SSHMasterTerminal` using SwiftTerm's `LocalProcess` on a separate PTY.
Authentication is shown to its consumer, never sent through runtime output,
diagnostics or performance journals; askpass is disabled for this PTY.
Command channels use BatchMode, explicit host-key checking and no agent
forwarding. A live user-owned master may be borrowed; disconnect closes
only Noon's relay and never exits that external master. Noon's own master
is exited and terminated when disconnected, leaving host tasks untouched.

The normal socket is `<data>/ssh/<8-hex endpoint hash>`. If a deep data path
would exceed Unix's 103-byte limit, a uid-private `/tmp/noon-ssh-<uid>`
directory contains the data-root hash plus endpoint hash instead. Folder
ownership, type and permissions are checked; symlink folders are refused.
Host diagnostics use `Logs/hosts/<endpoint hash>.log`, 4 MiB plus one rotated
copy; no alias can turn into a filesystem path. Helpers are selected by
Linux architecture and validated against the bundled manifest, with the
actual gzip's SHA-256 computed before upload. OpenSSH carries the fixed,
quoted installer and relay commands; install has its own 10-minute cap.

Security rules from the sprint:

Never `StrictHostKeyChecking no`; never `-A`/`ForwardAgent yes` (pass
`ForwardAgent=no` explicitly); never echo the PTY's bytes to a log; never
build a remote command from unquoted input (one `shellQuote`, tested); the
host after `--`, the user in `-l`; the control socket 0600 in a 0700
folder, peer uid checked; `~/.noon/data` 0700; the uploaded binary verified
on the host (SHA-256 computed by the app from the bundle, then `version`);
hosts and aliases stored, nothing secret; the fixture's keys are
throwaway and never a real key.

The native `test_host_connection.sh` harness uses only a disposable Linux
container/sshd and throwaway keys. Core stand-ins cover argument ordering,
quoting, config Includes/Match, persistence, cancellation, full pipes,
sleep/wake, reconnect, takeover, tampering and explicit Stop. The terminal
unit test uses an actual PTY without creating a window. Hands-on host UI
acceptance remains the user's after SH5.

## Noon for iPhone (PH1–PH13)

A paired iPhone sees the Agents list's tasks and relays one task's terminal,
from any network with nothing else installed. It dials the Mac's endpoint ID
with its own key over iroh (`noon-phone/link`: NoonLink on the phone,
directly or through one of the relays the Mac keeps, a main one and a spare, each
with an endpoint of its own (PH23); a relay that wants a token
is named `https://<name>/?token=<token>`, and noon-link's `Relay` sends the
token as a bearer token, never in the address it dials; `deploy/relay/` runs
one). On the Mac,
`noon-phone-gateway`, run by Core's `PhoneGateway` under
`PhoneLinkController`, lets in only the allowed phones, or one presenting an
open pairing's one-time secret, and joins each phone's stream to its socket,
`phone-<id>.sock`, in the data folder. The app serves each socket
(`PhoneBridge`, Core's `PhoneSocketServer`) only while its phone is paired or
being paired.
At each start Noon removes the `authorized_keys` lines a Noon before PH8 wrote
for its own data folder's phones, and forgets those phones (PH10,
`PhoneSSHCleanup`).
Each connection gets a `PhoneRelay`, which makes the same `session.output`,
`session.input` and `session.resize` requests as the app's terminal views,
through the task's own `RuntimeClient`. The runtime is unchanged and still
takes one client. A PTY has one size: the device used last sets it (PH15,
`TerminalSizeBook`, kept by `TerminalRegistry`), and every other screen draws
that grid whole, scaled down to fit.
PH12: `PhoneKeepAwake` holds an idle-sleep assertion on power while a phone
is paired; `PhoneBridge` sends each connected phone `bye` before the Mac
sleeps and as Noon quits (a closing connection keeps itself until written,
the gateway waits up to 1 s for it), and `back` when it wakes with the link
up, so the phone can tell that from the relay or the Mac being out of
reach.
PH21: every 10 s `PhoneSockets` makes a missing socket again and
`PhoneLinkController.look` starts a gateway again that is stuck away from its
relays, and other default relays are found when fewer than two work.
PN1: a phone that wants notifications says so over its link (`push`).
`PhonePushService` then looks at the tasks once a second (from `PhoneBridge`'s
tick) and sends alerts and the live card's changes, sealed with the phone's
key, to Noon's push server (`noon-phone/push`), which hands them to Apple.
[PHONE.md](PHONE.md) has the pairing, the protocol and the checks.

## Workspaces

Every task gets an ISO worktree created by a separate worker under the
repository's `atlas-operation.lock`, with a 45 s deadline from when it holds
the lock (tasks started together wait their turn for it, up to 10 minutes). A task whose
workspace is ready launches before the next checkout in its repository begins: the
runtime tells the waiting workers to hold (`server/runner.rs`). Failures keep their
files. Workspaces are locked and kept after a task ends. Explicit,
confirmed cleanup removes them (see [ISO](ISO.md) for the guards). A
workspace shares the repository's object store; it doesn't isolate
credentials or OS privileges.

**A task's copies (XP6).** A task started with `also` (other projects of
the same computer, at most 8) gets one more session record per project:
its own id, so its workspace is `<data>/workspaces/<id>` on `atlas/<id>`
and every ownership check holds unchanged; `copy_of` names the task. The
task and its copies are saved in one transaction before any side effect;
the task's workspace is prepared first, then each copy in order through the
same worker, each under its own project's lock (never two at once), each
proven and saved as it finishes; the agent starts after the last. A copy
that fails fails the task naming the project, keeps every workspace and
starts nothing. A copy has no process: `copies::mirror`, in the
transaction that saves the task, gives each copy the task's state and
archive (never a `process_state` record); running copies hold their
projects' code graph overlay and forecasts like any task there. Review,
merge, cleanup, reconciliation and files take a copy's id as any
session's; requests only a process takes refuse it.

## Window layout

The window has no split view: `WorkspacePanesView` lays out the navigator,
the documents (the map and open files) and the inspector side by side from
`WorkspacePaneWidths`, with a divider between each. `ContentView` builds the
three panes once per pass and hands them over as values. **The store holds
the saved arrangement** (`WorkspaceModel.panes`: visibility, focus mode and
the preferred widths, saved to `workspace-presentation-v1.json`); **the
container owns the live widths** in an `@Observable PaneLayout` (AtlasCore)
that only it and `PaneResizeHold` observe (SP3). A divider drag writes
`PaneLayout` each step, so it re-lays out the panes without re-running
`ContentView.body` (its toolbar, alerts and the menus' `focusedSceneValue`
read only the saved state); the width is saved through
`setNavigatorWidth`/`setDetailWidth` once, when the drag ends (released
anywhere, a cancelled gesture, or its pane hidden mid-drag). Left/Right
arrows, double-click and VoiceOver's adjust actions save at once.

`PaneLayout.isResizing` is set by a drag, a live window resize
(`NSWindow`'s live-resize notifications) or any other change of the window's
size, and cleared 120 ms after it rests (the terminal's settle delay). While
it is set, the map (wrapped in `PaneResizeHold`) keeps the size it had,
centred and clipped, so its camera, scene and a zoom in progress hold; at rest
it gets the new size once and re-centres or re-fits as before. The terminal
holds its grid on its own (`ManagedTerminal`) and reports its columns only
when it settles. Focus Map, Focus Details and Restore change the saved state
in one store publish, laid out in one pass with animation turned off.
`scripts/test_panes.sh` checks the counts off screen.

**One clock for the animations (SP7):** the "working" pulses (an agent dot's
`WorkingPulse`, a map token's `WorkingOutlinePulse` around its mark or tag, a
row's `AgentRowMark` bar),
the agents' trails and the rows' relative times read the window's one
`@Observable PulseClock` (`PulseClock.swift`; the map draws working tokens'
halos and pulses in a layer under every token, `TokenGlow`, as large as the
window's `AgentAttention` asks; Loud's disc and a calling row's fill flash on the
same pulse, `PulseKind.flash`): a 30 Hz display link installed
once at the window's root, running only while a pulse is shown (and read
within 60 frames) or a trail fades, the window is neither occluded nor
miniaturized and Reduce Motion is off, plus one 30 s tick (`relativeNow`).
Its values are quantized and written only when changed; each pulse reads it
in one small modifier, so a frame re-runs those only and changes no layout;
`scripts/test_pulse_clock.sh` checks it.

## State and observation

`AtlasStore` is an `ObservableObject` that publishes only its own
properties (SP4b). Its sub-models are `ObservableObject`s that publish on
their own and are never forwarded through the store: `workspace`
(`WorkspaceModel`: sessions, selection, panes, layout), `workspace.workbench`
(`WorkbenchModel`: tabs, unsaved files), `inspections`
(`InspectionCoordinator`: activity, coordination, maps' state, availability),
`sessionReviews` (Changes), `workspaceFiles` (listings, documents),
`workspaceRecovery` and `architectureMap` (scenes, tiles). The window and the
sheets install the store and all seven
(`View.atlasStore`, `StoreEnvironment.swift`); a view that observes the store
and reads a sub-model through it (`store.inspections.…`, or a store helper
that reads one: `liveSessions`, `isBusy` and `taskOrder` read the workspace;
`coordinationNote` and `overlapPartners` the inspections)
declares an `@EnvironmentObject` of that sub-model, or it would stop
redrawing. `scripts/check_store_observers.py` (the fast gate) fails on a
gap. The store's own per-snapshot properties (projects, drafts, the folders
to confirm, agents, the change touches, merge attempts and targets) are one
`StoreTick` value (`StoreTick.swift`): `apply` runs inside `batchTick`, so a
snapshot publishes the store once if anything changed and not at all
otherwise; outside a batch an assignment publishes only a different value.
Sheets, alerts and requests stay their own `@Published`.

**Who observes what.** `ContentView` (the window) observes the store, the
workspace and the workbench, none of which publishes while idle. What
publishes on a tick is read below it: `TaskListSection` (waiting tasks,
inspections), `ExplorerRail` (Changes letters, listings), `ProjectRail`
(map status, systems) and `WorkspaceActionsPublisher` (the View and Navigate
menus' availability and Back/Open, inspections and map), all in
`NavigatorRails.swift`; the inspectors, the canvas and the Changes views each
observe the sub-models they read. The canvas's `CanvasMemo` is made again on
`AtlasStore.anyChange` (the store or any sub-model). `AgentLastTouches` and
`AgentActivityBoard` are `@Observable` and observed only where read.
`scripts/test_store_idle.sh` checks the shape and counts it off screen.

**The Tasks list (SP4a).** Each row draws a `TaskRowModel` (`@Observable`,
one per task, in the store's `TaskRowModels`) holding one `TaskRowContent`
value: name, status line and colour, busy, attention, the Changes count, the
coordination line, merged targets, and the help and VoiceOver strings, built
by `TaskRowContent.make` when the inputs change, never per pass. After any
publish of the store, `workspace`, `inspections` or `sessionReviews` (each
subscribed directly), and any change of the activity board it read
(observation tracking), one refresh per run-loop turn rebuilds every model's
content and assigns only changed values; a task no longer listed loses its
model. A row takes its model and a `TaskRowActions` handle (calls by task ID)
and observes nothing else. `TaskListView` (its own lazy stack) takes the
ordered task IDs and merge notes as values and is `Equatable`, so the window
passing it the same IDs doesn't run it; the order (`TaskListOrder`) is
computed by `WorkspaceModel.taskOrder` once per change of the sessions (a
revision), the project filter or the agents' numbers. So a snapshot changing
one task's state, a Changes result or an activity read redraws that task's
row only, and (SP4b) not the window.

**Changes off screen (decision 5).** Rows report appearing and disappearing
to `InspectionCoordinator.rowVisibility` (`TaskRowVisibility`). Each tick
reads Changes every 3 s for the selected task and tasks whose row shows, and
every 15 s (`offscreenChangesInterval`) for the rest, so an off-screen task's
counts and overlaps can lag by that much.
`scripts/test_task_rows.sh` checks the counts off screen.

## Terminals and output

Output stays as bytes end to end (base64 on the wire). The runtime keeps 1 MiB
per task, with monotonic cursors that report truncation. A running task's
output is collected every 40 ms or 64 KiB (at once for a waiting read after a
pause) into an in-memory ring of that newest 1 MiB, which `session.output`
reads (TP1); every 200 ms all tasks' new chunks are stored in one transaction
that doesn't fsync (`output_ring.rs`, `durability.rs`), and at once before a
task's exit or failure is recorded and at shutdown. Cursors are reserved ahead
in the database, so a cursor served and lost in a crash is never reused. A
task without a ring (ended, or after a restart) is read from the database.
A synced write follows relaxed ones within 5 s (`durability::sync_if_due`).
A task's work records (the watcher's edits, Git observations, its agent's
hook reports) and its agent's state and title are relaxed too (TP3): the
records are written in batches every 200 ms or 64 records
(`server/journal.rs`), and before anything reads the journal through the
loop (`activity.read`, the snapshot, every request that changes or removes
tasks), a task's exit or failure, and shutdown; a state or title that
didn't change isn't written. Readers on their own connections (the MCP
server, the hooks' facts) see a record up to 200 ms later. Task lifecycle
records, projects, drafts and settings keep `synchronous=FULL`.
Every reply goes through an outbox sent at the end of each turn; replies the
channel has no room for (a client reading slowly) wait there, and only a
client that leaves 256 unread ends the connection.
`session.output`
pages carry up to 256 KiB, with a `more` flag. Terminal input is limited to
4 KiB per request and is never retried automatically. An acknowledgement
means accepted for delivery, not consumed. Interrupt goes through the TTY
driver. Stop sends TERM to the process groups and escalates to KILL after
750 ms. Each supervisor's watchdog kills its child if the runtime dies. A
supervisor's loop waits for its PTY's next read or the runtime's next
control, at most 10 ms (its observers' pace), instead of sleeping 10 ms a
pass (TP4); output within 4 ms of its last batch waits out the 4 ms, so a
redraw leaves as one event.
Daemons that start a new session are outside this ownership; Atlas isn't a
sandbox.

The terminal view keeps 5,000 lines of scrollback. Escape sequences can't
touch the clipboard, and clicked links are limited to HTTP(S).

**Terminal output and input in the app (SP1).** Each visited task's
`TerminalPresentation` reads its output in one loop. When the runtime offers
`output_wait_v1`, each `session.output` asks `wait_ms: 2000`: the runtime holds
it until output is stored, the task stops running or the wait passes, and the
loop asks again at once (a reply with `more` is followed at once too), so an
echo arrives one round trip after the key and an idle terminal, shown or
hidden, sends one request every 2 s. A waited reply answered empty at once
(the runtime's 64 waiters are full, or the task ended before its snapshot
came) and an older runtime without the capability fall back to a 100 ms sleep;
a late reply backs off 1 s. The runtime client keeps one poll per terminal,
a task's or one of the user's own (ST8; its poll lane per key); held polls sit outside its 32-request bound, up to 48
(past that, a poll is sent without `wait_ms`), and their local timeout runs 15
s past the wait. On a disconnect every outstanding request fails and the
loops end; a reconnection makes new presentations on the new client.

**Terminal hosting: one host, many presentations (SP5).** The task
inspector keeps one `TerminalHostView` while the selection moves between
tasks (`ManagedTerminal` isn't keyed by the task). Each visited task's
`TerminalPresentation` (`TerminalRegistry`) owns its emulator view, output
loop and input queue and holds its host weakly; the host holds the one it
shows. A switch (`TerminalHostView.bind`) removes the old view and installs
the new one in the same call, so no pass shows neither; the new view takes
the host's size at once (the 120 ms resize hold is for drags, and a switch
mid-drag doesn't inherit it), reports its columns, takes the keyboard when
the old view had it and posts an accessibility layout change. Hidden
presentations keep reading output (PF3), so a retained terminal draws its
content in the first frame after a switch; a first visit shows its replay
when the first page arrives. The registry keeps every live task's
presentation and the four most recently visited ended ones, trimming only
when past that limit.

The page and every chunk's base64 are decoded in a detached task; the main
actor only parses (`feed`) each chunk, then once per page updates the
scroller, the Latest button, the accessibility text's generation and the
starting notice. SwiftTerm's per-line scroller update is held during a page
(`AccessibleTerminalView.holdsScrollUpdates`), and the vendored SwiftTerm is
built without run-time exclusivity checks (its `Package.swift`); a 64 KiB
page of agent output costs the main actor about 1.5 ms (`-O`,
`measure_terminal_path.sh`).

Typed and pasted input is queued (64 KiB at most) and sent in chunks of up
to 4 KiB, with up to eight `session.input` requests awaiting their answer
(TP5; two before). The
JSON and base64 are made on `TerminalTransportActor`, off the main actor;
chunks are handed over one at a time, each after the previous is on its
way (`RuntimeReply.sent()`), through `RuntimeClient.submit`, which encodes
requests on the client's serial encoding queue, admits them on its serial
state queue and writes them through its one serial write queue, each in that
order, so the runtime receives them, and writes them to the agent's
terminal, in the order typed. Input (`session.input`, `terminal.input`) sits outside the client's 32-request
bound (the terminal bounds it at eight in flight); a chunk refused before it
was sent (`sent()` false, code `not_sent` or `pending`) goes back in front
of the queue and input pauses 100 ms before trying again, so a later chunk
never goes without it (SP2, from SP1's review).

**Runtime client: framing on the state queue, decoding at the caller
(SP2).** `RuntimeClient` reads the runtime's output on a utility thread and
hands each read to its serial state queue (`dev.atlas.runtime.state`),
which only frames lines (`LineFramer`), reads each reply's `id` from its
first 64 bytes (PROTOCOL.md "Frames"; a full envelope decode for an older
runtime), releases the request's lanes and timeouts and hands the frame,
undecoded, as `RuntimeReplyData` to whoever asked. `request` decodes it
into a `JSONValue`, and `request(…, as:)` straight into a type, on the
concurrent `dev.atlas.runtime.decode` queue, never on the state queue or
the caller's actor; `requestReply` returns the frame for the caller to
decode (the inspection queue's detached task, which sizes a reply for the
cache by its bytes on the wire, never re-encoding it). Requests are
JSON-encoded on the client's serial encoding queue, never on the caller (the
main actor for resize, saves and the store's requests), then admitted on the
state queue and written by the write queue in submission order. So a 6 MB
map page decodes beside a terminal's reply instead of before it: a 100-byte
reply behind one waits about 0.1 ms, was 0.7 s (`measure_client_decode.sh`,
enforced in `verify.sh app`).


**Measuring the loop (TP0).** `runtime.health` reports how long requests and task
events wait in the control loop's queue, how long each turn and each commit of
the loop's connection takes, and a start-up probe of the data folder (its file
system, fsync and lock times). Save Diagnostics saves it for this Mac
(`health.json`) and each computer (`hosts/<id>-health.json`).
`scripts/test_runtime_health.py` and `scripts/measure_remote_echo.py` (the SSH
fixture with slow commits, noisy agents and whole-map reads) measure the echo
against it. The terminal's bars (TP0–TP5, November 19–20):

| Measure (fixture unless said) | Before | Target; measured after |
| --- | --- | --- |
| Echo p95, 80 ms RTT, fast disk | RTT + 26 ms (106 ms) | RTT + 15 ms; TP3: RTT + 25 (105 ms) |
| Echo p95, 80 ms RTT, 20 ms commits, 4 noisy agents | 11.8 s (collapsed; 100 ms commits: none) | RTT + 20 ms; TP3: 92 ms (100 ms commits: 97 ms) |
| Synced commits on the helper's loop, 4 noisy agents | 120/s | ≤ 10/s; TP3: 0.6/s |
| Relaxed commits on the loop, 4 noisy agents | one per event | ≤ 10/s; TP3: 8.8/s |
| A request's wait in the loop's queue, p95 (100 ms commits, alone) | 21 ms | ≤ 5 ms; TP1: 0.22 ms |
| Local echo (`test_output_wait.py`) | 18–27 ms | p50 ≤ 8 ms, p95 ≤ 15 ms; TP4: 1 ms |
| Third key in a burst at 200 ms RTT | held ≤ 1 RTT | sent within 5 ms; TP5: up to the eighth sent at once |
| Echo behind whole-map reads, 80 ms RTT (20,000 files) | +10 ms (116 ms) | ≤ 50 ms extra |

## Agent observation

Atlas never reads transcripts or credentials, nor a prompt beyond the tag that says
another agent sent it (MG10), and never infers status from screen text. The one thing it reads from the terminal's output is
the title Claude Code or Codex sets on it (OSC 0 and 2, PL6): the task's
title, never its state (`Runtime/src/agent_title.rs`).

- **Claude Code** runs with a session-only hook plugin. **Codex** runs with
  hook definitions that are identical for every task, so the user trusts them
  once; task details travel in `ATLAS_CODEX_*` variables. The hooks run
  `atlas-runtime claude-event`/`codex-event`. These send small datagrams over a
  private Unix socket to the task's supervisor, which forwards normalized
  events. Datagrams carry event and tool identifiers and file paths only.
  A hook's work runs in a forked child, and the process the agent waits for
  prints its answer and exits in time even when a read never returns
  (`hook_limit.rs`): at most 1.5 s from when the program runs (loading it
  from a slow disk isn't bounded), and 0.5 s once its events are sent. Past
  that the child is killed, so it doesn't report an event late.
- These events drive Working, Needs input, Needs approval and Response
  finished. A Claude turn that ends while background subagents run keeps the
  task Working. A turn that ends while a command it started still runs (tests,
  a build, a dev server) shows Running in background until the command ends
  (one still running when the next turn starts holds no later reply):
  Claude's Stop lists such commands; for Codex the supervisor finds them in
  the agent's process tree (`background.rs`). When the hooks are unavailable,
  Atlas shows process status only.
- **Files touched:** tool events name the files read and edited. Finished
  shell commands count only for plain, literal reads that certainly ran
  (`shell_reads.rs`); the command itself is never stored.
- **Git activity:** each supervisor runs a bounded `git status` sampler and a
  private Trace2 reader on the task's worktree.
- **Workspace writes (AM4):** each supervisor also watches the task's
  worktree with FSEvents (`workspace_watch.rs`) and reports every write to a
  file the repository doesn't ignore, by any program, for every provider:
  250 ms windows, at most 16 edits a second, ignore rules shared with the
  map's watcher.

Activity is stored in a bounded journal (4,096 records, 8 MiB) and read by
the app through `activity.read`. The exact versions and gaps are in the
[provider contract](PROVIDER_RELEASE_CONTRACT.md).

## Review and merge

`session.changes` reports the task branch against the project's branch, with
ahead and behind counts, and lists files against their merge base: staged,
unstaged, untracked, then committed. Diffs and the merge preflight
(`git merge-tree --write-tree`) run on the inspection lane, at most two at a
time. The app's `InspectionCoordinator` queues at most 64 requests and gives
the selected task priority. The merge check runs automatically once per pair
of commits.

`session.integration.merge` runs `git merge --no-ff` in the clean worktree
where the target branch is checked out, with the user's configuration and
hooks (`--no-verify` is optional). One merge worker runs at a time under the
operation lock. It journals `requested` and then `merging` before writing to
Git, and recovery after a restart checks the journaled repository identity.

A task merged any other way (OG1: `git merge` in the project's folder, a
pull) is seen in the branch: `server/landed.rs` compares each watched
project's ref files once a second (no Git) and looks when they change (and
10 s after the runtime starts; once a minute only for reftable or after a
failure), one project at a time on a worker (`outside_merge.rs`), never beside Noon's
own merge; what landed becomes a completed journal row of its own
(`outside:<task>:<commit>`), so labels, merge news and waiting tasks follow
as after Noon's merge. Commits that arrived otherwise (MG7: the user's, a
pull's) are kept in a table of their own (`branch_moves.rs`) for the running
tasks that lack them. Measured by `test_outside_merge.py`: 20 landings,
each recorded in 0.6 s (p95 0.64 s, bar 5 s).

The computer's load (MG11, `machine_load.rs`) is read by the control loop every 30 s
while a task runs (`server/ticks.rs`), and by the MCP server when `noon_status` is asked.

That one task's agent messaged another's (MG10) is a table of its own too
(`messages.rs`, `server/messages.rs`): who, to whom and when, seen by the receiving
agent's prompt hook; the snapshot's `messages` puts it on both tasks' rows
(`AgentMessages.swift`).

## Files, editing and Git

`files.list` and `files.read` (FV1) read a task's workspace or the project
checkout on the inspection lane, read-only: ids are the raw path bytes in
base64, links are never followed, `.git` is refused, and replies stay under
6 MiB serialized. The sidebar's Explorer (WB2) lists the scoped project's
checkout (with All projects, each project) and the workspace of each running
task and the selected task (never one Workspace Cleanup removed), one section
per root (`ExplorerSections`). While the Explorer shows (whatever the
details pane shows), the coordinator lists at most six open sections: each
root every 5 s, a newly expanded folder at once, and expanded folders with
rows on screen (or shown in the last 15 s; rows report as the lazy list
makes them) every 5 s per 16 of them; folders scrolled away aren't read
until they come back. These are background reads (a folder not listed yet is
a selected one), taken round robin across sections, at most 8 waiting, and
never into the inspection queue's last 16 places, so Changes, diffs, the
active document, Repository statuses and forced refreshes keep their turn.
Listings stay cached while the Explorer is hidden. Status letters come from each task's Changes, so
listings run no review. The expanded folders are saved per root in
`workbench-v1.json` (`explorerExpanded`); folders a Reveal in Explorer opened
above its file, and which sections are open, are kept in memory only. With nothing selected, the details pane shows the scoped (or only)
project's Repository (`WorkspaceState.detailContent`); a selection still
reveals the pane as before.

The window's center is a document area (WB1): a tab bar (the map pinned
first, then at most 20 open tabs) over a stack that keeps the map canvas
mounted, hidden behind the active tab. A tab is a file, a task's changed file
as a diff (GH2: opened by double-clicking it in Changes, which lists files
only; `ChangesScrollView` draws it and its patch is read while the tab is
active, with the task's Changes every 3 s even when another task is
selected) or a commit (GH1: opened from the Repository's history;
`CommitDetailModel` reads `project.repository.commit`, then each file's
`commit_diff` as its bar scrolls in, one at a time). Diff and commit tabs
aren't saved in `workbench-v1.json`, so an older Noon can still read it. Hidden, the canvas draws nothing,
takes no input and drops its event monitor, but keeps feeding agent activity
to the Tasks list. Every "open this file" link opens a document tab
(`WorkspaceModel.showFile`). The tabs and the active one are app-side state
(`WorkbenchState`, saved in `workbench-v1.json` through the presentation
writer; an unreadable file gives defaults and waits for Reset Layout). Only
the documents in sight are read (`files.read` every 3 s while the center shows,
whatever the details pane shows); the 8 most recently active keep their
content, those in sight always, others are read again when activated.

The split editor (KB7) is one to three groups of tabs (`WorkbenchGroups.swift` in
AtlasCore, pure; `DocumentGroups` draws them). One group has the map, whose view is
never made again when groups come, go, move or stack. `focusedID` is the group in use:
commands, Go Back and what opens act there. It follows the keyboard (a text view says
when it gets it) and clicks (`GroupClicks`), and a group in use without a text takes the
keyboard out of the others' (`WorkbenchModel.focusText`). The groups are saved apart, in
`workbench-groups-v1.json`: `workbench-v1.json` keeps its form, so an older Noon opens the
same tabs in one group; a groups file that no longer fits the tabs is arranged to them.

A `TextBuffer` can be in several text views, one layout manager each
(`FileTextSharing.swift`): one text, one undo history and one set of folds, but a
selection, cursors, find bar and place per view. The last in `views` is the one in front,
where commands and undo act. AppKit scrolls the other views when the text above them
changes height, and lets undo select in the storage's first view whichever has the
keyboard, so each other view notes its first visible character before an edit and goes
back to it. Places are kept by line, not height (`ScrollPlace`): heights are estimates
until everything above is laid out.

Shortcuts (KB0–KB7) come from one table, `KeyBindings` in AtlasCore: menus, the key router,
the command palette, the Keyboard Shortcuts page and the tests all read it, and
`KeyBindingsSheet` says for each row of VS Code's Mac sheet what Noon does. `KeyRouter`
sees a key before the menus: it decides by where the keyboard is (a file, its find bar, the
Search tab, a terminal, elsewhere), holds the first key of a ⌘K sequence, and lets an
input method's and a terminal's keys through. A menu's key comes before the terminal, so a
key a shell reads is never a menu's. What edits do is pure (`EditorCommands`,
`EditorCursors`, `EditorFolds`: text and selections in, replacements and selections out);
`FileTextView` applies each as one undo step. AppKit has no several insertion points:
`FileTextCursors.swift` keeps, draws and types at them. Folded lines are hidden by the
layout manager's delegate and stay in the text. Definitions come from the runtime's map
(`project.symbols.find`) joined with the unsaved text's own symbols (`SymbolLookupModel`).
A function's own variables and parameters are in neither: `LocalDefinitions.swift` finds
them by the text, from the cursor outwards one body at a time (braces, or in Python, Ruby
and Lua how far lines are set in), a body's definitions before its function's parameters.
What is in a comment or a string is never one, nor what a loop or condition named once it is
over; at the top of a file it looks only for what the outline doesn't list.

A Markdown or SVG file shows beside its preview (PV1). `MarkdownPage` (AtlasCore)
reads the text into blocks that keep their source lines, off the main thread and
300 ms after the last key; `MarkdownPreviewView` draws them as one TextKit text,
writing again only the blocks that changed, so an agent's rewrite keeps the reader's
place. `PreviewSync` scrolls the panes together by source line. `PreviewLayout` decides
which panes show, `PreviewReference` what a link or picture may name: a file of the
same root, a heading, or the web or mail on a click. Pictures are read through
`files.read`, one at a time; one on the web is never fetched, so opening a README
contacts no server.

A file's text is anyone's, and drawing it must never hold the window up. A page draws so
much at most (`MarkdownPage`'s limits): a larger table shows as its source, and a longer
page only as source, with a sentence. An SVG is never drawn in the app: `SVGDrawing` starts
the app's own executable again with `--draw-svg`, which `AtlasMain` answers before any
window, menu or Dock icon is made; it reads the text, writes back a picture, and ends at 4 s
of processor time or 512 MB. The app kills it after 20 s, or when the tab goes.

`FileViewerKind` (`DocumentViewers.swift`) decides what an open file gets: the editor beside
its page, the PDF or picture viewer, or, for anything else and for what a viewer can't open,
Quick Look. The header's `PreviewSwitch` and the panes read the same two saved choices.
A link opens a tab of the same root (`WorkspaceModel.openLinked`). `scripts/test_preview_tabs.sh`
checks this in the window's own file tab, `scripts/test_file_previews.sh` the viewers.

A PDF (PV2) and an image over 4 MiB (PV3) come whole through `files.bytes`
(`FileBytes.load`; a host too), again only when the polled stamp is another one.
`WholeFileModel` keeps the bytes, the page and the zoom while the tab is open. PDFKit
draws the PDF; its links follow the same rule and its forms can't be filled in. Pictures
are decoded off the main thread at 8,192 px a side at most, and not at all past 500
million pixels.

A path ⌘-clicked in a terminal opens the same way (TL3). The app never looks at the
path itself, because the file may be on a host: `TerminalPresentation` hands every
link that isn't http(s) to its registry's `onOpenLink`;
`TerminalFileReference` (AtlasCore) reads the text as up to 16 guesses that cover the
clicked character, the longest first; the runtime of the terminal's own computer says which one exists and in which
root (`files.locate`, PROTOCOL.md); `AtlasStore+TerminalLinks.swift` shows it. The
text is the agent's, so it is only looked up and shown: nothing is run and no other
app opens it. The last click wins, and a click that opens nothing says why in a note
over that terminal, not in an alert. A file in no task or project has the root
`FilesRoot.computer` (TL2): its document is read-only (`DocumentModel` refuses in one
place), has no Explorer section, search or terminal, and isn't saved in
`workbench-v1.json`, which an older Noon would refuse whole.

The map reaches files (WB3): a system's inspector lists "Files (N)" from
`project.architecture.files`, a page of 200 at a time with the map's
publication (every later page carries the first page's publication and its
cursor), and Go to File (⌘P) asks `files.find` for the selected task's
workspace or the scoped project. Both state machines are pure
(`EntityFilesListing`, `GoToFileList`; app objects `EntityFilesModel` and
`GoToFileModel`, apart from the coordinator so a page redraws only its view).
Each page and search lists the checkout again in the runtime, so both are on
demand only: a page when the inspector shows the system or Load More is
pressed, a search 150 ms after the last keystroke; one of each in flight (a
newer search waits and the older reply is dropped), selected priority, never
into the inspection queue's last 16 places, and nothing is sent once the
inspector leaves the system or the panel closes.

Find in Files (FF1, ⇧⌘F) is the sidebar's Search tab. `FileSearchModel`
waits 250 ms after a keystroke, sends `files.search` straight to the root's
runtime (not through the inspection queue: the runtime runs searches on a
lane of their own, so they never take Changes' slots), and keeps the last
answer on screen until the next one arrives; an answer to anything but the
newest request is dropped. The runtime stops an older search when a newer one
comes, `busy` is retried for two seconds, and clearing the text sends
`files.search.cancel`. A result opens its file in a tab with the match
selected: the document records the place (`DocumentModel.show`), and the text
view finds it by counting `\n` line ends as the runtime does
(`FileSearchLocation`), then centres it at its next layout.

The user's own terminals (T1) are the runtime's, not tasks: `shells.rs` keeps
each in memory with its PTY, a reader thread filling a 1 MiB ring, a writer
thread draining an input queue and a thread waiting for the shell, so the
control loop only takes their buffered state under a short lock; a reader
tells the loop once (`Message::Terminal`) when output arrives, and the loop
answers the polls waiting for it (`server/terminals.rs`). The app's
`TerminalPanelModel` lists each computer's terminals every 1.5 s while any
show (a host's come back after a reconnect) and owns its own
`TerminalRegistry`; the emulator, the host view and the transport are the
tasks' (`RuntimeTerminalTransport` with kind `.terminal`). The panel sits
under the document area (`TerminalPanelColumn`), the status bar under the
panes.

The map ends at files (FC1): a source group with files and no scene
children opens like any card, onto a focus scene of its box alone (and its
ports). File cards are an app-side layer, not scene nodes: the scene, its
fixtures and both layout engines are untouched; after layout the controller
gives the lone box `ArchitectureFileGrid.groupSize(fileCount:)`
(`ArchitectureFileGrid.fit`): first the engine's layout grown in place (space
opened at the box's right and bottom edges; a node wholly right of the box
moves right only, else one wholly below it moves down; each edge's ends move
with what they attach to and the bend next to an end moves with it across
their segment, other bent segments get an elbow, a label moves with the
nearest bend of the segment it sits beside), accepted only if
`SceneValidator` passes, no edge or label crosses the grown box, no edge
turns back or grows by more than the box did, and no label drifts from its
edge or newly meets another label or edge; otherwise the box with its boundary systems in columns beside
it (straight edges, labels in the gap), checked the same way; otherwise the
engine's layout unchanged (cards shrink into the box). Over the 4,690 leaf
folders of the AM6 corpus: ELK 4,679 grown and 11 in columns, native 4,534
and 156, none unchanged; no edge given a U-turn, no label moved from its
edge. It then reads the folder's first page (`EntityFilesRequest`, the same
`.entityFiles` job as the inspector's when both want it, within the queue
headroom; again only for a new publication or a reopening) and lays out at
most 120 cards (the first by name among the first page's 200 files) plus an
"and N more" card in a deterministic grid inside the box (`ArchitectureFileGrid`, pure). The canvas draws them like cards (not
while a file's tab hides the map), its input surface hit-tests them (click
selects `.file(projectID:entityID:path:)`, double-click and Return open the
document), and an agent whose newest touch is a drawn file stands on its
card (`tokenHost`); otherwise on the folder as before.

Documents are editable (ED1). Each open file has a `DocumentModel` (owned by
`WorkbenchModel`, not published through it, so typing redraws only its
document) holding a `TextBuffer`: the `NSTextStorage` the text view lays out,
its undo manager and a `LineStartIndex` updated from each storage edit (only
the edited range is rescanned; later starts shift), so a tab switch keeps the
text, undo and position and a keystroke in a 2 MiB file costs no rebuild. The
buffer is the source of truth while editing; the model keeps the digest and
stamp of what the file was when read or saved, a dirty flag (an edit counter
against the count at the last load or save) and the file's format
(`TextFileFormat`: a UTF-8 byte order mark is shown stripped and written
back, line endings are never changed, Return types the file's own). The
coordinator's 3 s read of the active document goes to the model:
`DocumentSync.decide` keeps an unchanged file, replaces a clean buffer
(position and selection kept, undo cleared), and only marks a dirty one
Changed on disk; reads observed before the last load or save are dropped.
Save sends `files.write` with the read's digest (Overwrite, explicit, with the
digest a refusal or poll reported); `not_sent` and `busy` mean nothing was
written, any other failure or an unknown reply reads the file back and
compares its digest with the bytes sent, and saves not yet confirmed are
remembered so a later read or a `changed_on_disk` refusal carrying one of
their digests is taken as the user's own save, never as a change on disk.
Only Save, Save All, Overwrite and a confirmed close or quit write; a tab
with unsaved text asks before closing, is never closed by the 20-tab limit or
Close Others, survives a reconnect, and stays as a read-only "(deleted)" tab
when its task or project is removed; `applicationShouldTerminate` asks about
unsaved documents before the Git-write and running-task questions. Noon hands a file to no
other app (ED2): one it can't show as text, a page, a PDF or a picture is previewed in its tab by Quick Look
(`FilePreview`, on this Mac only, after checking that the path is a regular file and not a
link; read again when its stamp changes, closed with the tab).

A pull request merged on GitHub is only in the remote until someone fetches, so
`upstream_fetch` (scheduled by `server/upstream.rs`) fetches the project's
upstream branch while a pushed task isn't in it: that one remote-tracking ref,
on a worker, with the rules below, giving way to the user's own operation.

`session.git.stage`, `.discard` and `.commit` (GP1) and
`project.repository.operate` (GP3: fetch, pull, push, switch) write as the
user: Merge's environment plus the login environment, with prompts off
(`GIT_TERMINAL_PROMPT=0`, no askpass, ssh BatchMode unless the user set an
ssh command). Each runs on its own worker thread, never on the control loop
or the inspection lane: one write per task, one operation per project, and
both are mutually exclusive with merges and workspace operations on the same
checkout. Hooks are interrupted INT, then TERM, then KILL. Discard checks the
on-disk name byte for byte (APFS ignores case) and never removes folders or
link targets. Pull is fetch plus `merge --ff-only --no-overwrite-ignore`
after the merge's `untracked_in_target` check; push sends
`refs/heads/<branch>:<upstream>` only, never forced. A pull's or switch's
file update can't be cancelled, writes its output to a file so Git can
finish if the runtime exits, and leaves a marker in the data folder so the
next runtime reports the outcome. Status (`project.repository.status`) is a
bounded read on the inspection lane; so are the history's pages and commits
(GH1, `crate::repository_history`), which the panel reads a page of 100 at a
time past the status's 60 as its list scrolls to the end
(`RepositoryHistoryModel`).

`files.write` (ED0) is the user's own save of a text file, and the first
thing Noon writes in the user's files. `files.read` gives each exact reply a
SHA-256 `digest` and a `stamp`; a save carries the digest it started from
(empty to create) and is refused, changing nothing, unless the file on disk
still hashes to it. It runs on a worker thread of its own (one per file, at
most 16, 20 s), checked first on the control loop: not while the task's
agent works, a merge or workspace operation runs, or a pull or switch updates
a project's checkout. The worker walks the parents from the root without
following links (never creating a folder or crossing a volume), checks every
name byte for byte (APFS ignores case), writes a `.noon-write-*` temporary
file beside the original, flushes it, checks the open original again, and
exchanges the two names atomically; the old file is removed only when it is
exactly the one checked, else everything is swapped back. The temporary file is
noted in `<data>/saving` until the save ends, so the next start deletes one a killed
runtime left, unless it holds another program's version (`save_notes.rs`). Just before the
exchange, the task's supervisor is told the save is the user's
(`Control::OwnWrite`), so its workspace watcher drops that edit and the map
never credits it to the agent. Requests up to 4 MiB (`frames_v2`) carry the
2 MiB content as base64; only the app's connection reads such frames.

Syntax colouring (HL0) comes from the runtime too: `highlight.rs` runs each
grammar's own highlights query (`tree_sitter::Query`, compiled once per
language) over a fresh parse and turns the captures into sorted, disjoint
byte spans of 14 classes, sent packed as one base64 string so the app's
runtime queue frames and parses a reply cheaply. Markdown takes two passes (ED6), its
blocks and then their inline text, into the same captures. `files.read` adds them on request (`highlight`)
for exact text up to 512 KiB, and `files.highlight` colours an edited
buffer the app sends; both run on the inspection lane with a 2 s budget and
at most 100,000 spans.

The parsing runs in a child, `atlas-runtime highlight` (ED6, `highlight_worker.rs`):
some text makes a grammar abort, overflow the parser's stack or run for minutes
without looking at the clock, and in the runtime that would end every task. The
worker takes one request after another over its pipes and keeps the compiled queries;
at most two wait idle, for two minutes. The runtime kills one that hasn't answered in
4 s, or when it shuts down; one ends by itself 5 s into a request and when its input
closes. Text that kills its worker stays plain.

The app draws them lazily (HL1). The active document's read asks for spans
(`InspectionKey.highlightedFile`) only on its first read or after its digest
changed; other polls stay plain. The spans live on the document's
`TextBuffer` in bytes (`SyntaxSpanStore`, a gap buffer, so typing in one
place shifts nothing), beside a `UTF8OffsetIndex` (a byte checkpoint every
4,096 UTF-16 units, recounted around each edit from the storage's exact
pre-fixing range); an edit shifts later spans by its byte delta and drops
the ones it touches. `FileTextView` turns them into layout-manager temporary
colours only for the text about to be drawn (`viewWillDraw`, and `draw` as a
fallback), mapping bytes to UTF-16 per 4 Ki-unit chunk (ASCII directly),
within a per-pass budget, every range widened to whole composed characters
so a byte count never splits a surrogate pair. After an edit only the edited
text and the colour runs touching it are recoloured (the layout manager
moves the rest with the text); nothing goes into the storage or its undo. A
line stays plain when it is over 10,000 UTF-16 units (`longestColouredLine`)
or holds more than 120 coloured spans, 40 without wrapping
(`mostSpansPerLine`, `mostSpansPerUnwrappedLine`): after an edit AppKit
re-typesets every colour run it redraws, an unwrapped line is one fragment
drawn whole, and the cost follows the runs, not the length. About 0.5 s after the last keystroke the
coordinator sends one `files.highlight` for the buffer (at most one queued
or in flight, at the queue's new `idle` priority behind every other read and
outside its headroom); a reply for an older edit version is dropped.

What the editor draws around the text (ED3) comes from the text alone:
`EditorStructure` (Core, pure) finds the indentation, the indent guides, the
matching bracket and the caret's line and column from the UTF-16 text and the
buffer's line starts, every scan bounded, so moving the caret costs the same in
a large file. `EditorDecorations` draws them from `FileTextView.drawBackground`,
only for the lines being drawn, and reads the theme's colours as it draws; it is
told of the caret after the selection, an edit or the spans change, never while
the storage is processing an edit (it asks for layout). Brackets in strings and
comments are skipped by the document's spans. Lines are at least 1.3 of the
font's height, the text centred by the layout manager's delegate
(`CenteredLines`); the gutter follows its baseline. `DocumentModel.status` is a
small observable of its own, so a caret move redraws only the status bar's
labels.

`CodeEditorView` (ED4) holds that scroll view with the minimap beside it and the
pinned lines over it; the scroll view tells it when the place, the text (or its
colours) or the caret changes. A change of place is answered on the next turn of the
main queue, never inside AppKit's own layout: asking which lines show lays text out,
and beside a scroller that takes room that went round without end. The minimap draws tiles of 128 lines into bitmaps,
only those shown, and again 150 ms after the text changes. The pinned lines are
`EditorStructure.stickyLines`, found by indentation, so they need no parser.
They cover text AppKit takes for visible, so the caret, a selection's moving end
and a turned page are placed clear of them, and they sit under the find bar (which
insets the clip view). A
jump (either one's click, a tab reopened far down) lays the text out from its
start to the line first: the layout isn't contiguous, and an estimated height
leaves the view too short to scroll there.

## The systems map

`project.architecture.refresh` runs `atlas-runtime analyze`, a separate
process with a deadline. It captures the repository using only
repository-local ignore rules, never follows links or enters submodules,
reads each file once (on up to four threads, each keeping the folders it
opened for neighbouring paths; MD1) and checks that nothing changed while it
read. Adapters
(`Runtime/src/architecture/`) turn manifests and source into facts:

- **Structure tier:** source groups and declared packages (npm, Python,
  Cargo, SwiftPM, Xcode).
- **Full tier:** Compose, Dockerfiles, Kubernetes/Skaffold/Kustomize, Next.js,
  Express/Fastify, FastAPI, OpenAPI clients, Go gRPC, web, Python and Swift
  imports and references, process launches, Cloudflare Workers and Supabase.
  Its adapters are one table (`worker.rs` `FULL_TIER`, EN3): each one's
  coverage ids and versions, its layer (deployment, code, imports; when the
  map is too large, `layered` drops them in reverse), whether its entities
  own files for the imports, and what it reads from the ones before it. Each
  runs with what the earlier ones left of the budget, under its own panic
  guard.

A relation is published only when its whole chain of evidence is proven.
Anything short of that becomes a coverage note. The runtime verifies each
publication (`architecture_map_v1`, in [PROTOCOL](PROTOCOL.md)); both it and
the app also read schema version 2 (EN2: fields and values a newer writer
added are kept and hashed, [SCENE](SCENE.md)), while writing 1. It keeps the
last good one per tier and serves records, children and evidence with
redacted excerpts. A watcher reruns analysis 150 ms after changes settle,
ignoring paths the repository's ignore rules exclude.

In the app, `ArchitectureProjection` builds overview and focus scenes, the
layout helper places them (results are cached in
`architecture-geometry-v1/`), and SwiftUI draws them natively. Agent tokens
sit on the system that owns the file each agent last touched. Limits and
coverage are in the [support matrix](MAP_SUPPORT_MATRIX.md).

**What the map shows (XP1).** `CanvasScope` is All projects, one project, or
a set of two or more (`.projects`, made only by `CanvasScope.showing`, which
turns an empty, single or complete set into the other two). Readers ask
`shows(id)` (which blocks are drawn and which whole maps are read) or
`only` (the one project the Explorer, Go to File, Back and the new task
default to). A set loses projects the snapshot no longer has; while a
computer is still reporting after launch it keeps that computer's projects.
`graph-layout-v1.json` saves a set in `shownProjectIDs` (sorted) with its
camera in `shownViewport`, never in `viewports`, whose loader before XP1
refuses a second viewport without a project; those builds ignore the two
keys and open All projects. `focusedProjectID` wins when both are present;
only the current set's camera is kept.

**Tokens across projects (XP4, XP5).** A touch is a place: (project, which
checkout, file). The runtime's hooks record a file of another imported
project as an `outside` record with its `place` ([PROTOCOL](PROTOCOL.md));
`ArchitectureTouch.place` carries it in the app. `TaskWhereaboutsResolver`
puts a task where its newest touch is; `overlaySessions(project)` gives each
project's block its own tasks and every task with touches placed in it (only
those touches), so the token stands on the file in that project's block, and
a project the map doesn't show parks the token beside the task's own block.
A token's identity is its own project's scene, so a move between projects
springs it along a trail and a relayout of its own project replaces it
(UI9). `MapScopeFollow` adds a project a running agent moves into, from a
live touch only, with `WorkspaceModel.widen` (the camera and row width carry
over; the map doesn't jump). The row and card say where it is
(`TaskWhereText`), amber in a project's own folder.

The older area graph (`project.graph` and its area inspector) is gone (#52), as is
the legacy `project.map` (P1.14a). Areas requested by earlier tasks are kept and
shown in the task's status bar.

**The code graph (map platform plan, Phase 1; LM1–LM3a so far).** One SQLite
database per project, `architecture-v1/<project>/codegraph.sqlite3`
(`Runtime/src/codegraph/`), will hold the repository at file grain:
- a base following the checkout's HEAD: `meta`, `folders`, `files`, and
  `file_edges`, whose targets are repository paths or an unresolved
  specifier;
- an overlay per task: `overlay_sessions`, `overlays`, `overlay_edges`.

A session's view is the base without what its overlay deleted, plus what it
added or changed. Every file write is a savepoint in a batch transaction, and
an overlay batch sets the session's digest (`codegraph::ids`) and revision.
The database is derived data: one that isn't a database, is damaged or has
another schema is deleted and made again, never repaired. It opens only in a
real folder: the folder is opened `O_NOFOLLOW`, SQLite opens without following
links, the sidecars must be regular files and the entry must be the folder's.
It goes with the project folder. `atlas-runtime codegraph export --canonical
<database>` prints a dump sorted by bytes, without times or revisions, so the
same content dumps the same whatever the order of writes.

**The agents' facts (AC1, the agents' coordination sprint).**
`Runtime/src/agents/facts.rs` answers, for one task of one project, what
Noon will tell its agent about the others: who else is here (`others`),
what is known about a file (`file`: other live tasks that changed or last
touched it, files one import away that they changed, predicted conflicts in
it), what the task shares (`shared`: CO1's pairs from its side, each pair's
forecast, its own forecast and place in the merge order), where a name is
(`find`) and what changed since the agent was last told (`since`). It runs
apart from the runtime (in hook commands and the MCP server, AC2–AC3), so it
only reads: the database through `Database::open_read_only` (no WAL, pragma,
migration or recovery; a 1 s busy timeout), the code graph through
`codegraph::facts` (read-only, 1 s), and two files the runtime keeps beside
the code graph for it: `forecast.json` (the forecast thread's copy of a
project's forecasts, rewritten when what a reader sees changes, at most
64 KiB) and `owners.json` (each map entity's name, written when the current
map changes, at most 1 MiB). Other projects' tasks are never named. Every
answer carries `as_of` and `behind` ("Noon hasn't indexed this project yet",
"Noon's index is being rebuilt", "some changes aren't indexed yet"). On ten
tasks of 5,000 changed and 200 added files each over a 20,000-file base, a
call's p95 (the database and code graph opened each time) is 21 ms for
`others`, 7 ms for `shared`, 3 ms for `find` and 2 ms for `file`
(`agents::tests::bench_facts_on_ten_tasks_of_five_thousand_files`).

**Noon's MCP server (AC3).** `atlas-runtime mcp` (`Runtime/src/agents/mcp.rs`)
answers one task's agent over stdio with three read-only tools from one
table (`agents/tools.rs`: `noon_status`, `noon_file`, `noon_find`), each a
rendering of the facts (`agents/text.rs`), bounded in size, each call on its
own thread with a 2 s deadline so a slow index answers "busy" instead of
stalling the agent; the process never exits on input. P1.13a: `hello`'s
capabilities come from one table (`Runtime/src/capabilities.rs`), from which
`scripts/generate_capabilities.py` writes the app's `RuntimeCapability` and
PROTOCOL's tool table (`verify.sh fast` checks both).

**The whole map (LM7).** A scene request's `level` can be `whole`:
- Every overview card (system, loose folder, the repository) is a group, and
  its frames are its children that hold files, plus its own files. They
  are sized by file count in frame bins F0–F9, each holding up to 4^k tiles
  of 24 pt, with titles distinct by path (`ArchitectureWholeScene.swift`).
- `WholeSceneLayout` packs it: frames in rows inside each group, groups the
  same, toward 1.6 : 1.
  - MS7: once the edge summary is in, it packs in a connected order: the
    most connected first, then repeatedly the one most connected to those
    placed (weights: the summary's pairs folded into frames; a group's are
    its frames' toward other groups'), so connected systems sit side by
    side. The controller keeps each project's last order and passes it back:
    it is kept while its adjacency (neighbours fully, those one apart half)
    is at least 90 % of the new order's, so a new map doesn't move things
    for a small change. Without a summary the packing is tallest first, as
    before. 1,990 nodes take about 30 ms (release).
- UI11a (`atlas.whole-pack` version 2): after a first pack, gaps scale to
  the map's extent (`gapShare`, 4.5/1,400 of it for frames, 1.5 times that
  for groups, whole points; never under 16 and 48), about 4 and 6 pt at
  fit on a 1,400 pt canvas; the area it costs grows with the map (+15 % at
  40 groups, +40 % at 300). The groups' connected order is then improved
  in two dimensions: swaps of places up to 4 apart that lower the weighted
  Manhattan distance between connected groups (`spread`), two passes, up
  to 400 groups (15–19 % less on random weighted maps); an anchored order
  is kept while its spread is at most about a tenth more.
- UI11b: the whole map's bundles are routed between the frames
  (`WholeMapRouting`): frames that hold files are obstacles on a grid
  whose cell is 0.6 of the layout's frame gap (at most 160,000 cells); each
  bundle, heaviest first, takes a weighted A* way (heuristic weight 0.7,
  again at 1 past 150,000 cells) from its frame's border to the other's, a
  cell an earlier route took costing 0.4 and a turn 3, so routes share
  channels and run straight. The controller routes off the main actor once
  per bundle set and layout (`rerouteBundles`; a newer one stops it);
  until then, and for a bundle with no way, the line is straight. Measured
  on 100 bundles of 40–300 groups (`WholeMapRoutingTests`): length over
  other frames 0.6–2.1 M pt → under 0.05 % of it, crossings 77–85 % fewer,
  about a second to route in a Debug build; the probe's fit frame 3–4 ms.
  UI11c: zoomed in, a file line between two frames follows their
  bundle's route (tile, border, channels, border, tile), each leg cut to
  the view.
- MS8: a project opens on the whole map once the runtime has one (a map
  that opened before it knew switches once), unless the user chose the
  structure for it: the grid button's choice is stored per project
  (`atlas.mapLevel.v1` in the app's preferences).
- The app's map has a Whole map button (LM7b). Drilling is a camera move
  onto a frame within the one scene: `ArchitectureMapNavigation.frames`
  holds group then frame, and Back pops a frame before a scene.
  - On the whole map, Open and Return drill to an entity's
    frame, never into a scene. A selection only highlights.
  - Fit always shows everything.
  - The camera moves only on a frame step the user took (the controller's
    `frameStep`). It follows only the project it was aimed at, in its
    scope, while it hasn't been moved away and no navigation fit is
    pending.
  - A group's own and "+N more" frames claim no entity, so agents stand on
    the group.
  - UI7: a pan or zoom moves the canvas's own camera
    (`CanvasLiveCamera`); `WorkspaceState.viewportByScope` is written
    200 ms after the last tick (a glide at once), so the store, and every
    view that reads it, hears one change per move. A stored viewport
    changed elsewhere (Reset Layout, a forgotten scope) wins over a live
    one. The canvas makes its overlays, glowing tiles and agent tokens once
    per store publication (`CanvasMemo`), not on each camera tick.
  - UI8: a glide frame draws no text (frame and group titles, tile names,
    connection labels: they return at rest); a project wholly off screen
    draws nothing; a frame's marks are sorted by tile and only the rows in
    view are drawn; a title clips only when it overflows its frame. A hit
    test reads the scene's node kinds and a 64-point grid of its routes
    (`ArchitectureLaidOutScene.edgeCells`), not every route.
  - UI9: a project's agent overlay is rebuilt from its kept drawn homes
    (each path's node, `ArchitectureDrawnHomes`, up to 262,144 paths) and
    is cleared only when that project's scene, projection or ownership
    changes. A token's identity is its session and its project's scene
    layout, not where the project's block sits.
  - UI10, MZ8: a failed read of a file's lines is asked again after the
    files' backoff (2, 6, 18, 54 s, then each minute) while the file is still
    pointed at or selected. The whole map's reads
    (files, edges, bundles, communities, the tasks' overlays) wait in a
    lane of their own (16, apart from the queue's limit) and run in a third
    slot when Changes polls hold the two shared ones.
- Counts (LM8a) are the code graph's, once its files are read.
  - While a whole map is shown, the controller reads `project.map.files`
    page by page into a `WholeMapFileSet` and sizes the scene by its
    per-owner counts.
  - It reads again after each finished code graph build (activity's
    `codegraph`). A build in progress keeps the last set.
  - A base that moves under the pages (`invalid_cursor`) starts the read
    over, three times at most.
  - Any other failure (busy, a timeout, a reconnect), and running out of
    restarts, reads again after a backoff of 2, 6, 18 and 54 s, then each
    minute, under the same status. Coming back to the whole map after a
    failure reads at once.
  - With no code graph, the publication's folder counts are used.
- **Tiles (LM8b).** Each file of the set is a tile in the frame holding its
  owner (`ArchitectureScene.frameByOwner`).
  - `ArchitectureTileGrid` is pure arithmetic: the largest pitch up to
    24 pt at which the frame's files fit below its title band, filled in
    file order. A point's tile comes back from its row and column.
  - `WholeMapTiles` is built off the main actor with each whole layout.
  - Drawing follows size on screen. Under 3 pt the occupied rows are one
    faint fill. From 3 pt each visible row is one unantialiased strip, the
    last row only as long as its files. The strips are clipped, aliased, to
    the visible columns less their gaps, so the gaps show the frame itself.
    The cost follows the rows and columns on screen, not the file count:
    about 11 ms above the renderer's fixed cost for a full 6K view at
    6 pt, in a software renderer.
  - LM11: `WholeMapTileDrawing` draws a frame's tiles, for the canvas and
    for the render probe (`scripts/measure_tile_render.sh`, in `verify.sh
    app`).
    - The probe draws a corpus whole scene holding 10,000 and 100,000
      files at fit and on the largest frame's tiles at a 4, 12 and 32 pt
      pitch (at least 2, 6 and 16 times fit), into a 1440 × 900 pt bitmap
      at 2× (its transform scaled), built `-O`, at user-interactive QoS.
    - It fails when a case draws nothing (no frames, tile cells or lit
      pixels), or when a p95 (the best of three measurements) passes 24 ms,
      three times the 8 ms budget: a real regression, not a machine busy
      with up to about one process per core (twice that can pass it).
      Past 8 ms it warns. `--strict` fails at 8 ms, for an acceptance run
      on an idle Mac. Each run is a new renderer, so its setup is counted.
    - The review measured one busy process per core pushing the p95 to
      8–12 ms, and twice that to 21–32 ms: the render is single-threaded
      and moves to the efficiency cores.
    - On this Mac the worst p95 is 6.05 ms (100,000 files at 12 pt, 4 M lit
      pixels): the margin is about 1.3×, and the cost follows the pixels
      filled. The canvas closure is under 0.1 ms.
    - A full 6K view isn't probed (about 11 ms in LM8b's measurement).
    - Frame rectangles, titles, labels, marks and tokens aren't drawn: it
      measures the layer that grows with the files.
  - From 6 pt a tile can be picked: a click selects its file and a
    double-click opens it. Below that, a click selects the frame.
  - LM8c:
    - Resting on a pickable tile (300 ms) shows its file, folder and size.
      The tile under the pointer is tracked without a redraw. The label
      shows only while the camera and the tiles are those it was found
      under.
    - From 3 pt each frame's folders are bands: consecutive tiles of one
      folder (`WholeMapTiles.Frame.folders`), alternate bands a shade
      apart.
    - From 14 pt a band's folder name sits where it starts. From 56 pt
      file names are in their tiles, nearest the middle of the view first.
    - Every frame of every project offers the names that start on screen.
      After all are drawn, the 120 nearest the middle of the view are laid
      out (about 36 µs each, measured, clipped to one line).
  - MZ8 (replacing LM8d's ambient file lines): a file's own lines. The file
    pointed at (once the hover rests, as its label shows) or else the
    selected file is asked for once per file set
    (`ArchitectureMapController.wantFileLines`, `project.map.file_edges`
    through the inspection queue's `wholeMapFileLines`; a runtime without
    `map_file_edges_v1` is never sent one and never asked again). Each
    connection is a line from the file's tile to the other end's tile, or to
    the border of the box drawn for it (`WholeMapLines.fileLines`,
    `WholeMapTileDrawing.drawFileLines`, also in the render probe), along the
    route between the two frames when there is one, each leg cut to the view:
    imports amber, importers blue, likely ones thinner. At most 200, exact
    first; the tile's label counts the rest. A file's tile is a binary search
    of the owner runs (`WholeMapTiles.tile(ofFile:)`); the runtime's
    `project.map.edges` stays for other callers.
  - MS6, bundles: once a whole map's files are read, the app asks for
    `project.map.edge_summary` at that revision (a failure retries with the
    files' backoff; a moved base waits for the files). Its owner pairs fold
    into frame pairs (`WholeMapBundleSet`: both directions together, pairs
    within one frame left out), the 100 heaviest drawn as straight lines
    between frame centres (MZ7: never replaced by file lines). Width by
    connections (log scale, 0.75–3 pt), lighter when mostly likely, bright
    when touching the selected frame, a few strokes in all
    (`WholeMapTileDrawing.drawBundles`, also in the render probe's fit
    cases). The header's legend says the totals, the likely ones, the
    unresolved imports by language; a note beside it, which outlasts it when
    the header is narrow, says the lines not drawn.
  - MS9, connections in the inspector: on the whole map, a system's
    inspector counts its imports each way from the edge summary ("at least"
    when the summary was cut), a file's reads `project.map.file_edges` at
    the shown file set's revision (each row selects the other file under its
    owner, or opens it), and the project's inspector lists the summary's
    `hubs`.
  - MS10, communities: a palette button beside the grid button (the whole
    map only, remembered per project) colours each frame by its owner's
    community (`project.map.communities`, read once per file set while on;
    a failure is retried with backoff, and a runtime without the method isn't
    asked again until it is chosen again; past 10,000 systems the header says
    so): 12 hues by rank.
    The header names the six largest by a system they hold, with their size
    and most imported files in the help. It moves nothing.
  - LM9a:
    - While a whole map is shown, the app reads `project.map.live` (LM5a)
      once, then again each time the code graph's `overlays` count moves.
      The files are read only on the base's own status (`filesKey`).
    - Each task's changed and deleted files are marked on their tiles in the
      agent's colour, at least 4 pt at any zoom, a deleted file outlined.
    - A changed path finds its file through its folder
      (`WholeMapPathLocator`, built with the tiles).
  - EM1, a task's added files (`ArchitectureMapAdded.swift`):
    - The base is the project folder's files, so a task's new files are in
      no frame: a project started empty stayed a blank box through its
      whole first task. The listed tasks' added paths
      (`WholeMapLive.addedPaths`) join the base's files after them
      (`WholeMapFileSet.adding`; the base's indexes, edges and revision
      unchanged), each owned by the publication's rule for its path
      (`ArchitectureOwnershipIndex`: its folder's group, else the
      repository), so they size their frames and get tiles that the marks,
      tokens and hover find as any other. They sit after their frame's own
      files, so a folder they share with the base is a second band.
    - The map is laid out again only when that list of paths changes (a
      new or merged file), never for an edit.
    - Drawn outlined over a faint fill in the agent's colour (a changed
      file is filled, a deleted one dashed). An ended task's added files
      stay while the app lists the task, as its other marks do.
    - A base with no files says so in the map's line (`WholeMapLoad
      .emptyBase`), with how many files the tasks added.
  - LM9b:
    - An agent's token stands on the tile of the file it last touched
      (`WholeMapTiles.place(ofPath:)`), when that tile's frame is drawn;
      otherwise on its system's frame, as before.
    - That tile glows in the agent's colour while the touch is live
      (`liveTiles`, the 5-second window). It is redrawn when the window
      ends, so there is no animation.

The **indexer child** (`atlas-runtime index --data-dir D`, LM2) writes it:
one per runtime, started on the first base the runtime wants, at background
priority (`PRIO_DARWIN_BG`), in its own process group with the clean Git
environment.
- Its input is JSON lines (`base`, `forget`, `pause`, `resume`) and its
  stdin is its lifeline: at the end of input it stops within 2 s. Its output
  is events (`ready`, `base_progress`, `base_done`, `error`, `forgotten`,
  `recycle`).
- A **base** lists the repository as the map does (`inventory::listing`, so
  past the file limit the same ranked files) and stores each file's digest in
  batches of 256, a transaction each, so another order waits at most one
  batch.
  - An interrupted build of the same map and listing goes on from its last
    committed batch: meta's `resume` and `listing_sha256`, schema 2.
  - A file whose `lstat` stamp equals the one stored when it was read is
    kept without being read again, so a new map costs a listing and a
    `stat` per file plus the changed files. A file changed in the two
    seconds before the build keeps no stamp and is read next time.
  - Files the listing no longer names are removed at the end.
  - Each file's owner is the map's (LM3a): the entity of the build's full
    publication, read and verified from `publications/`, that owns its path
    (`structure::Ownership` over all its entities and relations). It is
    re-derived from every new map, so an unchanged file a new map regroups
    moves without being read. A file that is read gets its language
    (`structure::code_language`) and line count.
  - Its edges (LM3b–LM3c, `codegraph/extract.rs`) come from the analyzers
    the map uses: imports of JavaScript, TypeScript,
    Python, Go and Rust files, and Swift's explicit type references. They
    are parsed in batches, cached by digest and runtime build, then
    resolved against the current files.
  - MS1: Swift runs in the code graph's own mode
    (`swift_index::Analyzer::for_codegraph`); the systems map's is
    unchanged. What the strict rules prove is `exact`
    (the same edges as before, a test's invariant). It adds `likely` edges:
    - conditional compilation, macros, unknown attributes and parse errors
      no longer withhold a file or its module;
    - references needing member lookup, and uppercase names called or
      navigated (`Foo()`, `Foo.bar`, one per name a file);
    - a file of no known target (an Xcode project whose membership can't be
      read) belongs to its top folder's module;
    - public types of a local module the file imports, searched only when
      its own module has nothing of that name.
    An analysis's evidence says `confidence: likely`, and a file pair is
    exact once any of its sites is. Ambiguous names stay unresolved.
  - MS5: Go runs in the code graph's own mode
    (`go_index::Analyzer::for_codegraph`): each `go.mod`/`go.work` parse
    keeps the strict verdict and a lenient one (`loose_valid`, any
    requirement version form, unknown directives and remote replacements
    ignored, local `replace`s kept); a module or workspace only the lenient
    one accepts, and modules a local `replace` names, join the search, as
    likely (an added module that would make the others ambiguous goes
    instead); `vendor/` is never read nor counted; the scan budget is 256
    MiB and the resolution work 60 million.
  - MS4: JavaScript and TypeScript run the systems map's resolver first
    (exact), then, for what failed, a permissive one with its own work
    budget (`js_index::Analyzer::for_codegraph`): a workspace member found
    by its package name (`workspace_package_likely`), and a configuration
    that extends a workspace package's (`workspace_configuration_likely`).
    Both of the code graph's resolvers remember each workspace's members
    (one search a root, not one an import); the systems map's resolver
    still searches each time, so its budget and publications don't change.
  - MS3: Python runs in the code graph's own mode
    (`python_index::Analyzer::for_codegraph`): the systems map's edges stay
    exact (a tested invariant); imports inside functions, conditions and
    `try` blocks, imports of files that change the import machinery, and an
    absolute import no package resolves but a module beside the importing
    file does (`python_sibling_module`, as a script's own folder heads
    Python's search path) are likely.
  - MS2: Rust runs the strict analyzer (`rust_index`, its edges exact) beside
    `rust_loose`, one cached parse holding both forms. The loose one builds
    each crate's module tree from its roots through any manifest (`[lib]`,
    `[[bin]]`, `src/bin`, `tests`, `examples`, `benches`, `build.rs`) and
    follows `mod` declarations (`#[path]`, inline modules), expanded `use`
    trees and qualified paths in bodies (`crate::`, `super::`, `self::`, a
    child or top-level module, another local crate by its library name) to
    the module file of their longest module prefix. A plain `mod x;`
    naming exactly one file is exact; the rest `likely`. A `use` of an
    outside crate is counted (`rust_external_crates`).
- Past 512 MiB of resident memory the child says `recycle` after a batch and
  exits.
  - RB1: memory is also checked after deltas ran, outside a build: their
    answers have gone out, and the next child goes on from there. RB2: not
    while a base is due, whose build checks between its batches, so a child
    past its limit still gets through it.
- RB1: after each new base, the runtime sends the child the project's tasks
  it has (`retain`), leaving out those whose workspace a cleanup removed
  (RB2). The child drops every other overlay (orphans of drops lost at a
  shutdown) and says so (`retained`, with the drops made and an `error` if
  one failed).
- RB2: the build hands its store back, and the child keeps it for the
  deltas that follow (no second open and `quick_check`).
- RB1: `base_done` carries the coordination counts against the new base, so
  a project followed after its tasks changed has them too.
- **Live deltas (LM4, `coordination/triggers.rs`).** The server's `LiveSet`
  keeps, per running task, the worktree paths changed since the indexer last
  heard. It is fed from what the runtime already observes: the watcher's
  edits, Git status file states, Claude's edits, and the user's own saves.
  - A watcher or Git gap, the watcher losing events, and a finished merge,
    rebase, checkout, reset or stash, ask for a re-list instead.
  - SK2a: a commit, and a listing that failed, ask for one at the task's
    pace: 10 s, or 4 times what its last listing took from its order to its
    end, at most 60 s, after the last. A commit changes nothing that differs
    from the base, but its listing sets an overlay right (a file created and
    deleted between two samples, an edit an observer missed).
  - A delta is due 1 s after a task's last change, or 3 s after its first.
    One is in flight per task, oldest first, with at most 64 paths.
  - A started task is listed after 2 s. A new base lists every task of its
    project again, ended ones included.
  - An ended task is followed for the user's saves and its Git panel
    writes (a re-list). At startup, every task whose workspace folder
    exists and wasn't removed by a cleanup is followed as ended.
  - OG6: a task whose folder is gone (deleted outside Noon) isn't followed:
    when its delta comes due its overlay is dropped, once, instead of a
    failed listing at every base; a new base's retain leaves it out too. A
    start or resume follows it again, as does the next start of the
    runtime if the folder is back. Any other failure is logged once while
    its reason holds.
  - A running task whose Git status sampler can't see (unavailable, or
    past its path limit, so deletes go unseen), or whose watcher is
    unavailable, is listed at its pace until it sees again.
  - A delta lost with the child lists its task again.
  - A task deleted, or whose workspace a cleanup removed, is dropped. The
    drop waits until the child confirms it (`dropped`), and is sent to
    each new child.
  - The child runs deltas and drops, never paused: before base work, and
    between a base's batches with the build's own store (a delta waits at
    most one batch, and the build isn't interrupted).
  - SK2a: in the child's queue, a delta naming paths goes ahead of other
    tasks' relists waiting (a relist of a 100,000-file worktree takes
    seconds). A task has one delta in flight, so none overtakes its own.
  - A delta that reaches its overlay 5 s or more after its first change is
    logged with its time in the indexer and applying it, by phase, at most
    once every 30 s a project.
- **Overlays (LM5a, `codegraph/overlay.rs`).** Each path a delta names is
  read from the task's worktree as the base reads a file (no link
  followed, the same digests) and compared with the base:
  - an equal digest, or a file gone that the base never had, is no row (a
    revert removes its row);
  - otherwise the file is `modified`, `added` (unless the repository's own
    ignore rules ignore it) or `deleted`.
  - A `relist` also asks Git for the worktree's status and for what the
    branch committed since its merge base with the base's commit.
    - It reads up to 4 MiB of each command's complete records and 10,000
      paths; `tracking_limited` is set past either.
    - The status is read leniently: a folder (an untracked nested
      repository) or a path no delta may name is skipped.
    - A listing that fails still applies the named paths, as limited.
    - The session's rows are checked again.
  - OS and editor clutter (P0.7) is never part of an overlay, nor are the
    files of a nested repository (a submodule or an untracked clone: a
    folder on the way holding `.git`), which the map doesn't hold either. A
    row written before its folder became one (`git init` in an untracked
    subfolder) goes when the path is named or listed again (RB3). A folder
    whose files the base holds isn't nested, though it holds `.git`: Git
    still lists the changes inside it, and the map holds them.
  - A path that can't be used costs only itself. A file that can't be read
    (no permission), or whose ignore check failed, keeps the row it had, and
    the overlay is `tracking_limited`. The session's row is written in the
    same transaction as its overlay rows.
  - The child keeps each project's store open for deltas (an open checks
    the whole database), closing it before that project's base is built
    and when it is forgotten. A project with no code graph gets none from a
    delta (it waits for the base, whose end lists every task again) or a
    drop (nothing to remove).
  - Unchanged rows aren't written, so a session's revision moves only when
    its overlay does.
  - An ended task, and every task found at startup, tells its overlay it no
    longer runs. The overlay is kept.
  - Only reads, with optional locks off: the agent's index and worktree are
    untouched.
  - `project.map.live` serves the overlays of the tasks the runtime still
    has.
- **Coordination (CO1, `codegraph/coordination.rs`).** Where the tasks'
  changes meet, from their overlays, so tasks are compared as changed
  against the same base. That base is the project checkout's files as of
  its newest full map: its working tree, not its HEAD.
  - The app's own overlaps compare each task with its creation baseline.
    The two agree while every task's baseline holds the base's content.
  - They differ after a merge or a commit on the project's branch until the
    next map, and on files the user changed in the checkout without
    committing.
  - A pair is two tasks that changed a same path. A `delete_modify` warning
    goes to both tasks where one deleted a path the other changed.
  - The child counts what the live tasks share after each delta that
    changed an overlay, and after a drop, in `delta_done` and `dropped`.
    `activity.read`'s `coordination` carries the counts.
  - `project.coordination.read` reads it all on the inspection lane: each
    known task's overlay and warnings, and the pairs.
    - It returns at most 16 warnings a task and 200 pairs, the most shared
      first.
    - The budget is 1 MiB, of which the tasks take at most half, so the
      pairs keep room.
  - The counts are SQL over live tasks only, computed best-effort, so a
    counting error never hides a committed delta (it is logged, RB3). The
    live tasks' rows are gathered first, so ended tasks sharing the same
    paths cost nothing: 11 ms for two live tasks sharing 10,000 paths with
    18 ended ones (130 ms before).
  - **Dependency overlap (CO2):** a file one task changed that depends,
    through imports, on a file another changed.
    - Found by walking forwards from each changed file of the dependent
      task, to depth 2 by default and 3 at most, through that task's view:
      the base's edges, with its own changed files' edges in their place.
    - A file imports a few others, so a hub's many importers cost nothing,
      and each file's walk is bounded on its own (CO2 review: one shared
      budget walked backwards starved later pairs).
    - It is read on request only (`project.coordination.read`), and the
      base's edges are cached for one read.
    - Every walk goes one level at a time (the repair's review: one budget
      spent walk by walk starved later ones at depth 3), so a cut loses only
      the deepest level reached. A walk stops at 10,000 files, and a read
      after looking at 2,000,000 edges (about 1 s at worst, 10 tasks of 5,000
      changed files each), live tasks first.
    - `activity.read`'s counts stay shared paths only.
  - The app (CO4a) reads `project.coordination.read` when a project's
    `coordination` revision or its code graph's base moves, while it has
    two tasks or more: at most every 3 s, one read a project at a time (so
    replies come in order), a failure asked again after 6, 12, 24, then
    48 s. RB1's counts with each base mean a restart reads it once the base
    is ready, tasks that ended before it included.
    - It keeps its own per-file overlaps for files both tasks changed: exact
      per file, following the checkout, and not capped at 16 paths a pair.
    - From the runtime it takes what it can't work out itself: delete/modify
      warnings and dependencies (CO2).
    - A task's row says the most serious in amber ("Deleted a file Codex
      changed", "2 files also changed by Codex", "Imports changes by
      Codex"), all of them in its help. The agent's hover card lists the
      warnings' files and up to two import chains.
  - CO4b: on the map, what two tasks' changes share is marked on the files,
    not between the agents: the lines that once linked their tokens were
    removed on the user's word (November 17, distracting); the row and the
    hover card say who shares what.
    - On the whole map, a tile two tasks marked is ringed in amber, dashed
      over a dark halo, and its frame's border is dashed in amber. Both come
      from the overlays' marks (`sharedTiles`, built with them, off the main
      actor), so ended tasks' overlays count too.
      A selected tile's solid amber square sits inside the ring.
    - The rings mark the overlays' tiles (since EM1, a file two tasks
      added too).
    - Each task's note is built once when the overlaps, the coordination or
      the tasks change (`InspectionCoordinator.coordinationNotes`), for the
      rows and the card.
    - A reconnect forgets the previous runtime's coordination.
    - **Symbols (LM10a, `atlas_syntax::symbols`, `codegraph/symbols.rs`).**
    Each file's definitions from its grammar's bundled `tags.scm`
    (`@definition.<kind>` around a `@name`; TypeScript's extends
    JavaScript's), with lines and a digest of the definition's text. Its
    range is the nearest declaring node above the name, within the capture
    (Swift's query captures a whole class around a method).
    - Only the queries' definition patterns run, without their doc-comment
      parts (quadratic in a run of comments or a call chain). A file's parse
      and query stop at 2 s, and a file over 1 MiB isn't read: both have
      none, `limited`. A panic costs only its file.
    - A definition two patterns match keeps its more precise kind (a method,
      not also a function). Its digest leaves out the definitions inside it,
      so a class whose method changed keeps its own.
    - Its container (CO6 review, `symbols-3`, schema 6) is what it is defined
      in, from the syntax tree: enclosing named declarations, a Rust `impl`'s
      type (`<Foo as Display>`), a Go method's receiver type, a Swift
      extension's type. JavaScript constructors are definitions too.
    - Each side records what its symbols came from (`symbol_files`,
      `overlay_symbol_files`: the file's digest, the extraction's version,
      what limited them). A read whose record doesn't match the file is
      `pending`, so stale or missing symbols are never shown as complete.
    - The base's are made by the indexer child after `base_done`
      (`symbols: "pending"`), as its own work: after every base due, yielding
      to any base order, in batches of 256 files, 8 MiB or 250 ms with deltas
      run between them. A recycle or crash leaves the pass to the next child,
      which the runtime sends it to (`op: symbols`) until `symbols_done`. The
      first pass parses every supported file once (about 3 ms a file here).
      A file that changed since its listing waits for the next base.
    - A task's changed file gets its own whenever its record isn't of its
      row's content and this version (a file deleted outright: none). One
      that can't be read stays `pending`, tried again at the next delta.
    - `project.map.symbols` reads them. Schema 5 adds the tables to a
      schema 4 code graph as it is.
    - LM10b: `session.symbol_changes`, a task's added, modified and removed
      definitions against the base. They are matched by name, kind and text
      first, so moved definitions are unchanged and an added duplicate
      (`__init__`) is one addition, then by name and kind in order. A file
      the base holds is compared with the base's symbols whatever its row
      says; a file pending or limited on either side isn't compared.
    - CO6: `project.coordination.read`'s pairs of running tasks list the
      definitions both changed in the files they share (`symbols`), by
      container and name, so `Foo::new` and `Bar::new` stay apart. Only
      shared paths are compared, at most 500,000 definitions a read, and a
      forecast's read skips it. A task's row, hover card and Coordination
      popover say them before the shared files ("2 definitions also changed
      by Codex: alpha, beta").
  - **A task's footprint (ND4, `session.footprint`).** Its changed files
    by the system owning them, the most changed first: a file the base
    holds takes its owner, an added one the system owning most of the
    base's files in its nearest folder with any. The Changes tab reads it
    while it shows a task, again when its changes move, and says
    "Runtime 12 · Core 3 · +2 more", each system selecting itself on the
    map (the rest in a menu).
- **Merge forecasts (CO3, `coordination/forecast.rs`).** What merging two
    live tasks, or a live task into the project's checked-out branch, would
    conflict on, from the worktrees' uncommitted state.
    - A task's state becomes a commit:
      - a private temporary index from its HEAD (`read-tree`);
      - its overlay's paths hashed from its worktree (`update-index --add
        --remove -z --stdin`, O(changed));
      - `write-tree` and `commit-tree` with a fixed identity, date and
        message (the same state is the same commit; Git 2.39's `merge-tree`
        takes commits).
    - `merge-tree --write-tree --name-only -z --messages` then forecasts the
      live pairs that share a path or a dependency, and each live task
      against the branch, parsed as the preflight's.
    - Everything a forecast writes goes to a private object store in the
      code graph's folder (`forecast/objects`, `GIT_OBJECT_DIRECTORY`), with
      the repository's own as an alternate. The user's repository never
      grows (CO3 review: unreachable objects stay two weeks). The store is
      wiped at start, past 1 GiB hashed, and with the merge memo.
    - The private index writes nothing beside the repository's
      (`core.splitIndex`, `core.untrackedCache` and `index.sparse` off; CO3
      review: a split index wrote into, and expired, the agent's gitdir).
      OS2's attribute index does the same.
    - The paths hashed are the overlay's (against the base) and what differs
      from HEAD in the worktree (`diff-index`, plumbing, which never
      refreshes the agent's index as porcelain `diff` would under its
      `index.lock`), with `--replace` for a file where a folder was.
    - The repository's objects are the alternate, C-quoted when the path
      holds a colon. The `forecast` folder is cleared at start, private
      indexes a crash left included.
    - Git runs through `GitReader`: no inherited Git variables, trace2,
      hooks or fsmonitor, and filters overridden. A forecast is never a
      task's own Git operation, and an agent's index is never touched.
    - It is unavailable, with the reason, for a merge driver, a partial clone
      (a missing object could be fetched), a filtered changed file, an
      overlay not fully tracked, a workspace no longer the repository's, or
      more than 5,000 changed paths or 256 MiB a task.
    - One `forecast` thread serves every project. The server orders a
      project when its coordination revision moves, or every 30 s while a
      task runs (the branch can move). An order waits for 3 s of quiet (at
      most 10 s). A task's commit is built afresh each time (the overlay
      lags the worktree, and a link's retarget or a mode change keeps its
      digest); merges are memoized by their commits, and two `merge-tree`s at
      most run a second.
    - `project.coordination.read` adds each live pair's `forecast` and each
      live task's `target_forecast` (`pending` before the first), and
      `forecast: {revision, stale, computed_at, target_ref, target_commit}`.
      It is a prediction, not a merge verdict.
    - CO7: the reply's `merge_order`, made from them at each read: the
      largest set of live tasks that merge cleanly into the branch and with
      each other first, then the others by fewest predicted conflicts with
      the branch and what was merged before. Only running tasks are ordered
      (CO7 review: ended ones aren't forecast again). Under the pairwise
      forecasts no order lessens the conflicts in all; this one merges the
      most before the first. The app no longer shows it (the user's
      request, November 22: the Agents list, the Repository pane and a
      task's Coordination popover showed it from CO7 and ND1);
      `CoordinationText.mergeOrder` still words it, and the agents' facts
      still give a task its place in it.
    - The app (CO5) decodes them (`Coordination.Forecast`).
      - A task's note puts predicted conflicts first: "Merging with Codex
        is predicted to conflict in 2 files", then "Merging into 'main' is
        predicted to conflict in 1 file". A predicted conflict makes the
        pair's map link solid.
      - The hover card lists them, "predicted from uncommitted changes".
      - The task's status bar gets a Coordination button when there is
        something to say. Its popover shows the forecast into the branch,
        then each other task: its forecast (conflicted paths open this
        task's file), the files both changed, the delete/modify warnings
        and the import chains. It says forecasts are predictions, and when
        they're being updated.
      - The merge line adds "With its uncommitted changes, merging into
        'main' is predicted to conflict in N files" beside the committed
        check.
- **Overlay edges (LM5b, `codegraph/live.rs`).** A delta that changed the
  view, or a relist, resolves the task's changed JavaScript, TypeScript and
  Python files again (up to 1,024 a delta, in path order) with the base's
  analyzers, in the task's view: the base without the overlaid paths, plus
  its added and modified files.
  - The analyzers observe the changed code files and the files their
    resolution reads. Every other file is only listed. The files read:
    - `package.json`, `tsconfig*.json` and `jsconfig*.json`, and every file
      their relative `extends` and `references` reach, followed as the
      resolver does;
    - `pyproject.toml`, `setup.py` and `__init__.py`.
  - A base file's parse comes from the base's parse cache when its digest is
    the base's.
  - A changed file's parse is kept in the child by path and digest (4,096 a
    language), so a delta parses only what moved: 1,024 changed files cost
    1.4 s once, then about 27 ms a delta.
  - Anything read now is fingerprinted by its own bytes, never by its row's
    digest, so no parse is filed under the wrong content.
  - The changed files' outgoing edges, unresolved imports included, are
    stored with their rows (`overlay_edges`), replaced only when they
    differ. The parse cache stays the base's.
  - An unchanged file keeps the base's edges. An edge into a file the task
    deleted is the reader's to drop, and an unchanged importer of a file the
    task added stays as the base resolved it.
  - One delta with one changed file at 250,000 files: about 67 ms
    (release).
  - Go, Rust and Swift (LM5c) resolve against every file of their language
    in the view: a Go package's members, a crate's module tree, a Swift
    module's declarations.
    - Those files are observed in their context form, without their own
      imports, `use`s or type references, so they cost no import budget.
    - A context form comes from the base's parse cache. Failing that, it
      comes from the child's own, kept by path and digest whether cacheable
      or not, so each is parsed once per process.
    - At most 512 are parsed afresh per language in one delta. Past that,
      the language's changed files keep their edges this delta
      (`overlay_edges_deferred`), and the parses done are kept for the next.
    - Not while a base is being built: its rows are stale until the relist
      after it, which then finds a warm cache.
    - A delta in a 10,000-file Go project takes about 13 ms (release).
      Manifests aren't changed files with edges.
  - A delta resolves only the languages of the paths it named or found
    (every language on a relist): a README-only delta resolves nothing.
  - Configuration a language reads by name also wakes it (LMF1): Python's
    `setup.cfg` and Rust's `.cargo/config(.toml)`.
  - A path whose presence or kind in the view changed (added, deleted,
    reverted, a link) wakes the web analysis, whatever its extension, since
    an import can reach any file (`./App.vue`). A content-only change to
    such a file doesn't.
  - **Edges equal a base built from the worktree within the analyzers'
    budgets.** Past a budget the base reached, the delta can give edges the
    base wouldn't, because its context files spend none of it, and a delta
    carries no note of the base's limit. Examples: Go's record and pair
    budgets, Rust's 50,000 records, and Swift's 50,000 references, which a
    mid-size SwiftPM app can reach.
  - **`stale`:** a build that changed the base (or resumed one) leaves every
    overlay row stale, and so does a row checked while a base is being
    built. The row is written again, not stale, when a delta checks it
    against a finished base: LM4's relist after each new base.
    `project.map.live` counts a session's stale rows.
  - A panicking analyzer costs only its language's edges this delta, which
    keep what they had (a rewritten row keeps its edges until replaced).
    Budget limits and panics are logged.
- The runtime's `codegraph::indexer::Indexer`, beside `Jobs`:
  - it wants a base for each project's newest full map (`Jobs::bases`, once
    the project was refreshed in this runtime);
  - it tells the child to pause while a map is being made;
  - it starts another child after a recycle, and after a crash at most three
    times in ten minutes (then `failed`, `indexer_stopped`);
  - a base whose Git read ran out of its time (a busy Mac) is asked for again,
    three times at most;
  - a parse stuck past its own time limit (a grammar's scanner looping inside
    one step; 30 s and 20 s of processor time) ends its process, the indexer or
    a map's worker, after noting the file's length and SHA-256 in
    `stuck-parses-v1` in the data folder: later ones skip that content, as if
    out of time, until the extractor's version changes (`atlas_syntax::stall`).
    For the indexer it isn't counted as a crash;
  - `project.remove` has it forget the project: its work dropped, its
    database closed and deleted;
  - its state rides on `activity.read` as `codegraph`
    ([PROTOCOL](PROTOCOL.md)).

### The map at any zoom (MZ0–MZ12)

Each system and frame decides what it draws from its own size on screen, so
a view can mix levels. Each threshold is entered at its value and left at
85 % of it, so a zoom resting on one doesn't flip.

| Level | When (on screen) | Boxes | Text | Connections |
| --- | --- | --- | --- | --- |
| Far | a system's shorter side is under 28 pt | one plain block per system, filled by how many files it holds; nothing inside | the names that fit, largest systems first | the heaviest lines between systems |
| Systems | a system is 28 pt or more; its tiles under 3 pt | the system and its frames as lighter areas, no outlines inside | the system's name; frames' names where they fit | lines between systems |
| Frames | tiles 3 to 6 pt | frames with their tiles as texture | names in their own space or on a backing | lines between frames |
| Files | tiles 6 pt or more | tiles that can be pointed at | titles in their bands; folder names from 12 pt; file names from 40 pt | lines between frames; the pointed-at or selected file's own lines |

Rules that hold at every level (`scripts/render_map.sh --check` reports each
as a number and gates it):

1. **Text is 10 pt or larger on screen, or absent.** It is cut with an
   ellipsis and shows at least four characters, or it isn't drawn.
2. **Text never lies over tiles, a line or other text without a backing.**
   A box's own title wins over the names inside it.
3. **What is too small to draw is drawn as part of its container, never
   dropped.** Every file is inside some drawn box, and every connection is
   in some drawn line or in the header's count of what isn't drawn.
4. **Nothing appears or disappears while the camera glides,** and zooming
   in never removes a name.
5. **A line is at least 1 pt wide and 45 % opaque at rest.** Proven and
   likely differ by pattern or colour, never by being faint.
6. **At fit, the map covers at least 70 % of the pane.**
7. **Room around everything, at every zoom** (the user, November 13:
   "too crowded in all zoom modes"). On screen, whatever the zoom: at least
   8 pt between two frames, 16 pt between two systems, 24 pt between two
   projects; 8 pt between a box's edge and what is inside it; a title at
   least 4 pt from its box's edge and from the content below; tiles at
   least 2 pt apart from 12 pt tiles. Space is spent before size: the map
   is fitted smaller rather than packed tighter.
8. **A frame of drawing stays within the render probe's 8 ms** at fit with
   100,000 files (`scripts/measure_tile_render.sh`).
