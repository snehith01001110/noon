# The SSH hosts sprint (SH0–SH8)

Written by Fable 5.1 on November 9, 2026, at the user's request ("dedicate a
sprint on the worktable to support ssh connections for noon; super simple to
the user, reliable, maintainable, scalable; only the necessary tickets so
another agent can take them over"). What is implemented so far is in
Status, below. It took "remote execution" off the worktable's deferred
list.

**Executor and reviewer: Opus 5.5 at high effort** (the user's standing
override, November 6; Fable 5.1 at high+ is the listed alternative). The
tickets are written for a session that starts with no memory of this
research: every judgment call is made here, the names and shapes are given,
and each step names its file.

## Status (updated November 12)

- **SH0, SH1 and SH2 (runtime side): implemented, reviewed, repaired and
  confirmed**, in a Linux cloud session (no Xcode), and on `main` at the
  user's instruction (November 9). The later Mac session exercised
  the Xcode phase and app tier in private Debug builds (through SP7's
  `7b429a36`). RC14 then installed Zig 0.17.1 and cargo-zigbuild 0.24.1,
  built both static Linux helpers and verified their bundled hashes, sizes,
  ELF formats and notices. The final 0.3.0 package is signed, notarized and
  published; full regression and the packaged-runtime realistic soak pass.
  Evidence is in `build/RC14/`. Without the tools, Debug still warns and
  writes an empty manifest; Release requires the helpers. The first Mac
  full-tier run found the `macos`
  versus `darwin` expectation in `test_listen.py`, fixed in `1334422a`;
  its nine tests then passed (one root-only skip). The November 10
  continuation completed the runtime tier after repairing SP6's fake-Claude
  fixture race: `verify.sh fast` and `runtime` exit 0, including listen
  (nine tests, one root-only skip) and output-wait (four tests). Product
  source is unchanged, so the passing app/private Debug evidence was reused.
  Logs and fresh reviews are in `build/Resume-20261110/`.
  Original Linux implementation/reviews used Opus 5.5 at medium effort;
  the Codex continuation has the user's explicit model override.
- **SH7's runtime half: implemented, reviewed, repaired and confirmed**
  (`session.output wait_ms`, capability `output_wait_v1`: echo 12–24 ms
  after the keystroke, a streaming task keeps its 40 ms batch). The app's two-second waited polls were already wired with SP1/SH4; the
  remaining measurements and default are now complete below.
- **Linux suites (SH0):** 44 of the runtime tier's suites pass on Linux
  (`scripts/linux/suites.txt`); 13 are listed in `skips.txt`, each with its
  reason (tests written for macOS or for a user who isn't root). Running
  the tier as a normal user is a follow-up (FOLLOW_UPS.md).
- **SH3: implemented, repaired, reviewed and checked** through `4d36c36`.
  Core's host persistence/config suggestions, owned/borrowed master handling,
  quoted installation, relay and reconnect actor pass 11 Core tests and
  three PTY tests. The actual Mac OpenSSH/Linux sshd harness passes install,
  task data/input preservation through a 1.62 s reconnect, disconnect
  survival, helper-death recovery and changed-key refusal. Private Debug,
  fast and app checks pass; full evidence and confirmed review repairs in
  `build/SH3/`. No user-facing host UI yet. Existing model override honored;
  exact model/effort unverified.
- **SH4: implemented, repaired, reviewed and checked** through `7780d01e`.
  Per-computer app models/queues, merged snapshots and explicit routes are wired.
  Fresh review confirms three repairs (cross-computer Go to File, Refresh Maps,
  local Explorer observation while a host is selected) and the observer-checker
  follow-up. Private Debug, fast and app checks pass (584 Core, 55 Terminal
  cases, affected app harnesses); actual-store two-transport probes cover input,
  search, refresh, retention, names, reconnect and local-only quit. The app gate's
  unchanged earlier stages are reused with the repaired observer control and
  all remaining stages. Full evidence: `build/SH4/`.
- **SH5: implemented, repaired, reviewed and checked** (`6ca83341`, `aa6640d2`).
  SSH picker/authentication/folder browsing, host sections and actions, remote
  path guards and safe helper removal are wired. Real OpenSSH/Linux, protected-
  key, Core/PTY and actual-store probes pass. Review's cancellation and concurrent
  persistence majors are repaired and confirmed. Repaired private Debug, fast
  and exact picker-cancel/concurrency checks exit 0; unchanged full app checks
  are reused (56 Terminal tests). Evidence: `build/SH5/`. Manual UI acceptance
  remains pending.
- **SH6: implemented, reviewed and checked** (`d623f2bb`). Saved-host launch
  restore/offline retry, injected sleep/wake, bounded heartbeat and visible state
  pass private Debug/fast/589 Core tests and actual-store lifecycle/notification
  probes. Real SSH passes 40 s forwarding pause (0.81 s recovery), takeover,
  fresh controller, helper crash/Resume, reboot, changed-key and protected-key
  handling. Linux idle/restart retains active tasks and history. Review finds no
  blockers/majors. Apple container lacks netem: a bounded private forwarding
  proxy pauses both directions instead. Evidence `build/SH6/`; manual acceptance
  remains pending.
- **SH7 is complete, repaired, reviewed and checked** (`c76f7f1a`, `a7192b55`).
  Corrected real SSH measurements read all 100,000 whole-map files and pass
  80/200 ms echo/browsing/deadline bars; compression stays off (benefit below 30%).
  Actual app models pass 3 hosts/21 writers with completed fresh Changes/output,
  healthy snapshots/activity, CPU 5.25% and bounded main-actor lag/descriptors.
  Both benchmark review majors are confirmed repaired; a no-inspection control
  correctly fails. Private Debug, affected Core/store and fast exit 0. The initial
  stale worktree cache was cleared before the passing full fast rerun.
  Evidence `build/SH7/`; manual UI/real-agent acceptance remains pending.
- **SH8 implementation is complete, repaired, reviewed and checked**
  (`27f60159`, `f5bbf365`, `d7c1f40b`, `978bc7fd`). Active old helpers keep tasks;
  atomic conditional idle shutdown and framed stdout EOF precede the new attach.
  Known newer helpers remain; unknown/legacy versions require explicit Stop.
  Real previous/current/synthetic-newer musl probes preserve task baselines,
  history and workspaces across upload/reconnect/update. Spaced-HOME pruning
  preserves running binaries. Both Linux production components, payload/installer
  inspection, strict private-app signatures/SSH smoke, private Debug, 596 Core,
  affected Terminal/store probes and fast pass. Both review majors and final
  guards/fixtures are confirmed; evidence `build/SH8/`. Terminal's five gated
  runtime/UI cases were skipped in its 56-case report; one CLI-only control case
  passes separately. Four UI/component cases were not rerun.
- **All SH3–SH8 coding/review work is complete; hands-on acceptance remains.**
  Public Noon 0.4.0 / RC15 now ships the SSH project UI (November 13).
  Its signed/notarized packaged helpers, reviewed qualified regression and
  realistic soak pass; exact evidence/limitations are in WORKTABLE.md and
  `build/RC15/`. Git 2.39 cleanup is explicitly deferred by the user and disclosed.
  Hands-on acceptance remains pending. Fixture containers and owned services stop
  after checks; no production app or user host/session was operated on.
- **What the implementation changed from the plan below** (the tickets'
  text is corrected where it matters):
  1. `fast`'s Linux check builds all targets with `cargo zigbuild --target
     x86_64-unknown-linux-musl --all-targets`: the tree-sitter grammars and
     SQLite are C, so they need a target compiler (zig). The RC14 Mac
     preflight repaired the unsupported `cargo zigbuild check` spelling;
     cargo-zigbuild is a build command, not a check subcommand.
  2. The installer isn't fed through `sh -s` (a shell can read past the
     script into the binary on the same stdin): `mkdir -p .noon && cat >
     .noon/install.sh` with the script, then `sh .noon/install.sh BUILD
     SHA256 SIZE` with only the gzip on stdin; both lines read the same in
     sh, bash, zsh, fish and csh login shells.
  3. The build a host must have is `manifest.json`'s `build` in the
     bundle (`<version>-<build>+<commit>[-dirty.<hash>]`), not the local
     runtime's `hello.build`: a plain `cargo build` (the Mac's own runtime)
     says `<version>-dev`.
  4. The platform module is one file, `Runtime/src/platform.rs`, and also
     holds what was already per-OS (`process_started`, `errno`, the atomic
     renames); musl lacks a `renameat2` wrapper, so Linux calls the system
     call. `serve --listen`, `attach` and the client I/O are in
     `listen.rs`; the host's idle and `if_idle` decisions in
     `server/hosting.rs`.
  5. An inotify limit isn't a new `observer_state` value (the app's
     validator would reject a whole activity page): the runtime's log
     names the limits and the `sysctl` fix when a host's watcher is
     unavailable.
  6. The SSH fixture runs `sshd` itself where it can (Linux as root with
     `openssh-server`); on a Mac, `test_remote_host.py` runs inside the
     Linux tier's container. A throwaway user `noon` is the login.
  7. A Debug build uses the quicker `remote-dev` profile for the host
     runtimes, and any failure there only warns, so Play keeps building.
  8. A listening runtime's control-socket path is refused, with its
     length, past `sun_path` (103 bytes on macOS, 107 on Linux): tests put
     their data folders under `/tmp`, and SH3 must say so to the user when
     a host's `$HOME` is that deep.
  9. Found by the Linux run: `ru_maxrss` is KiB on Linux;
     `platform::peak_memory` converts.

## For the executor: how to work these tickets

The working rules and the check commands are AC_SPRINT.md's "For the
executor" (workspace, review, `verify.sh` tiers, pitfalls); AGENTS.md
holds the autonomy rules. This sprint adds:

- **Linux is a target now.** `rustup target add x86_64-unknown-linux-musl
  aarch64-unknown-linux-musl` once. SH0 puts `cargo zigbuild --locked
  --manifest-path Runtime/Cargo.toml --workspace --all-targets --target
  x86_64-unknown-linux-musl` into `verify.sh fast`, so no later change
  breaks the host runtime unnoticed. Linking and the Linux suites need a
  container runtime on the Mac (Docker Desktop, OrbStack or Apple's
  `container`); if none is installed, record the tier as not run and put
  one line under Waiting on the user. Never run Linux tests against the
  user's own data.
- **The fixture is the host.** `scripts/ssh_fixture.py` (SH2) starts a
  Linux container with `sshd`, a throwaway key and an `ssh_config`. Every
  end-to-end check connects to it with `/usr/bin/ssh -F`. No real host of
  the user's is used by tests; a real host is the user's hands-on.
- **New Swift files** need entries in `atlas.xcodeproj/project.pbxproj`
  (the worktable says the last ids used); keep every file under 1,000
  lines (N9) and lower `scripts/file_sizes.txt` only for files you commit.
- **Words.** The user never sees "runtime", "attach", "ControlMaster" or
  "daemon". The runtime on a host is "Noon's helper"; a host is "a
  computer" in Help and "<alias>" (what they typed or picked) in the UI.
  Prompts belong to ssh: Noon shows them, never rewrites them.
- Logs under `build/SH<N>/` of the main checkout. Review minors go to
  FOLLOW_UPS.md the same day.

## The question

Today a project is a folder on this Mac: the app starts `atlas-runtime
serve` as a child process, talks to it over a stdio pipe, and the runtime
makes the workspaces, runs the agents in PTYs, watches the files, reads Git
and builds the map there. The user asked for what VS Code's Remote-SSH
gives: pick a host, and work on a repository that lives there, with the
agents running there, while Noon on the Mac shows everything as it does for
a local project. How, without a second code path for everything Noon does,
without a channel that fails quietly, and in a way that still works with
five hosts and twenty tasks?

## What the code says

Read on November 9 (the Explore reports; line numbers approximate).

1. **The app already talks to its runtime the way ssh carries a command:
   one JSON object per line over stdin/stdout, requests correlated by id,
   the app polling (`snapshot` 1 s, `activity.read` 500 ms, `session.output`
   100 ms per visible terminal, Changes 3 s), the runtime never pushing**
   (`Core/Sources/AtlasCore/RuntimeClient.swift` ~147–200, `Atlas/Models/
   AtlasStore.swift` ~419–522, `docs/PROTOCOL.md` "Frames"). A pipe to
   `ssh host -- atlas-runtime …` is the same pipe.
2. **The runtime owns the PTYs and keeps each task's last 1 MiB of output
   in SQLite**; the terminal view replays it from `after: 0` on every new
   presentation, resume and reconnect (`Runtime/src/supervisor.rs` ~444,
   `database.rs` ~865–937, `Terminal/Sources/AtlasTerminal/
   TerminalPresentation.swift` ~157–197). A reattached client gets its
   terminals back for free.
3. **Project and session ids are UUIDs the runtime makes; file ids are the
   path's bytes; agent discovery (`providers`, `tools.check`) and project
   validation (`project.add` → `workspace::identify`) are runtime-side.**
   Nothing in those identities or checks is tied to the Mac
   (`Runtime/src/repository_identity.rs` ~294, `tools.rs`, `AtlasStore.swift`
   ~816–832, ~893–899).
4. **What does assume the local disk** (the full list; everything else
   goes through the protocol): the `NSOpenPanel` of Add Project
   (`AtlasStore.swift:816–853`); Reveal in Finder, Open in <editor>, Copy
   Path (`DocumentView.swift:351–391`, `ContentView.swift:603–606`,
   `ProjectInspector.swift:48`, `SessionInspector.swift:222`,
   `AgentPresenceViews.swift:683`, `LiveChangesView.swift`,
   `FileInspector.swift`, `ArchitectureMapViews.swift:836`); the
   folder-missing check (`ArchitectureMap.swift:136`, `FileManager`); the
   data-folder features (the app writes `Logs/runtime.log` from the
   runtime's stderr, `agent-identities-v1.json` that the runtime reads, and
   Save Diagnostics reads logs and publications from the folder,
   `RuntimeLog.swift`, `AgentIdentity.swift:116`, `DiagnosticsBundle.swift:
   84–100`); Install Command Line Tools runs `xcode-select --install`
   (`AtlasStore.swift:926`); and the spawn of the runtime itself.
5. **There is exactly one `RuntimeClient`**, `AtlasStore.client`, used at
   54 call sites in 9 files (AtlasStore 17, RuntimeClient 18,
   ArchitectureClient 9, Files 5, LiveSessionsView 5, WholeMap 2,
   InspectionQueue 2, TerminalPresentation 2, LiveChangesView 1); the
   `TerminalRegistry` already keys terminals by client identity
   (`TerminalRegistry.swift:6`); eight narrow protocols already abstract
   loaders and writers (`InspectionLoading`, `ActivityLoading`,
   `RepositoryOperating`, `WorkspaceGitWriting`, `DocumentFileIO`,
   `TerminalTransport`, …). Projects have no grouping concept yet
   (`ContentView.swift:502–537`).
6. **When its stdin closes, the runtime stops every task** (`server.rs`
   ~3362–3392, ~3478, ~3151–3222: "Noon shut down; workspace retained").
   That is right for a child process and wrong for a host: a dropped
   connection must not end an agent's work. There is no socket listener
   today; only hook datagram sockets in `/tmp/atlas-*`.
7. **The runtime does not build for Linux today, but nearly does.** `cargo
   check --locked --workspace --all-targets` on a Linux x86_64 machine (the
   gnu target; run November 9 with Rust 1.97): 7 errors, all Darwin-only
   libc calls in two files, `background.rs:75` (`proc_listchildpids`) and
   `codegraph/index_main.rs:109–125` (`PRIO_DARWIN_*`, `proc_pid_rusage`,
   `rusage_info_v2`); plus one link-time symbol,
   `malloc_zone_pressure_relief` in `codegraph/base.rs:42`. Every dependency
   compiled for Linux, iso-code and the tree-sitter grammars included (the
   musl target is unverified until SH0 links it);
   every other `cfg(target_os)` site already has a real Linux branch
   (`merge.rs:788/807`, `file_write.rs:218–243`, `workspace_cleanup_files.rs`;
   the comment says "Linux (development and CI only)"). Portability gaps
   that compile but misbehave: `/usr/bin/git` is hard-coded in seven files
   and `tools.rs` gates Git on `xcode-select -p`; `login_env.rs:153` falls
   back to `/bin/zsh`; the Shell provider is zsh-only; `private_tmp.rs:14`
   uses `/tmp` (fine: Linux allows 108-byte socket paths, macOS 104).
8. **Hooks and the MCP server name the runtime by `current_exe()`**
   (`provider.rs` ~150–280, `codex.rs` ~494–541, `agents/mcp.rs:48–62`),
   send events over Unix datagram sockets to the supervisor, and open the
   data folder's database read-only. On a host all of that is on the host:
   it works unchanged as long as the binary's path is stable while its
   tasks run.
9. **Git on the host.** The runtime shells out to `git` only (no libgit2);
   `review.rs:898` already falls back below Git 2.40 (`check-attr --source`);
   Trace2's `af_unix:` target works on Linux; the gates say Trace2
   observation is "pinned to Git 2.54" (`.github/workflows/foundation.yml`),
   so Debian 12's 2.39 and Ubuntu 24.04's 2.43 must be checked (SH0).
10. **Release packaging** checks every file in `Contents/MacOS` with `lipo`
    and `codesign` (`scripts/release/inspect.sh:10–15`), so Linux binaries
    belong in `Contents/Resources`; the runtime is built by
    `scripts/build-runtime.sh` for Apple targets only, with
    `strip = "none"` on release for an Xcode 27 proc-macro reason that
    doesn't apply to a cross target.
11. **The vendored SwiftTerm still has `LocalProcess.swift` and `Pty.swift`
    (`forkpty`)**, so the app can run `/usr/bin/ssh` under a real PTY and
    show whatever ssh prints, including its host-key question and
    passphrase prompts, in a Noon terminal.

## What the research says

Sources at the end. Official documentation and source code were read for
every mechanism relied on; third-party write-ups are marked. Several
official sites didn't resolve from the research session, so their content
was read from the projects' GitHub sources.

1. **Every serious tool runs a server on the host and keeps the editor
   local; the ones people like use the user's own `ssh`.** VS Code's
   Remote-SSH drives an OpenSSH client (`remote.SSH.path`, the user's
   `~/.ssh/config`, jump hosts through `ProxyCommand`/`ProxyJump`) and
   installs a VS Code Server per commit under `~/.vscode-server`. Zed
   "shells out to the `ssh` on your path", inherits `~/.ssh/config`, opens
   one `ControlMaster` connection per project and multiplexes everything
   over it; it even reuses a master the user's own config already has
   (`ssh -G` → `controlpath`, then `ssh -O check`). JetBrains Gateway uses
   an in-process Java SSH client: its support staff say "the Gateway
   technology doesn't support the ProxyJump directive" (third-party
   thread). Lesson: never bundle an SSH library; the user's keys, agents
   (1Password, Secretive, FIDO), Tailscale SSH and bastions then just work.
2. **The control channel is plain stdio over ssh; the server survives the
   client.** VS Code's CLI has a `command-shell` that "runs the control
   server on process stdin/stdout"; its server listens on a Unix socket
   (`--socket-path`), waits for a reconnecting client for a grace time
   (3 h by default, `ReconnectionGraceTime`) and, with
   `--enable-remote-auto-shutdown`, exits 5 minutes after the last client
   is gone; terminals persist across the reconnect. Zed's remote command is
   `zed-remote-server proxy --identifier <id> [--reconnect]`: the proxy
   finds or starts the server (pid file, stdin/stdout Unix sockets, log),
   relays frames, and exits 90 when asked to reconnect to a server that
   isn't running ("0–78 are often taken by shells"); the server exits after
   10 minutes with no connection; the client heartbeats every 5 s and
   reconnects with buffered messages replayed. JetBrains' backend outlives
   the client and shuts down after a configurable idle timeout (300 s by
   default in Toolbox). Lesson: a long-lived host process behind a Unix
   socket, a thin stdio relay that ssh runs, an idle timeout, and a client
   that reconnects by itself.
3. **Prompts are ssh's, and the client must not get in their way.** VS
   Code points `SSH_ASKPASS` at itself so passwords, passphrases, 2FA codes
   and the host-key question ("Are you sure you want to continue
   connecting") show inside the editor; Windows' ssh "doesn't send the
   prompt messages at all" and showed "(unknown)" fingerprints, and its
   scp fallback re-prompted 2FA "with no popup" (open since 2021). Zed sets
   `SSH_ASKPASS_REQUIRE=force` and renders ssh's prompt text as is. A
   changed host key makes OpenSSH refuse; VS Code shows the warning and
   leaves `known_hosts` to the user (requests to automate it were closed).
   OpenSSH: `StrictHostKeyChecking accept-new` adds new keys but "will not
   permit connections to hosts with changed host keys"; `BatchMode yes`
   disables all prompts; agent forwarding "should be enabled with caution"
   and "a safer alternative may be to use a jump host". Lesson: a real PTY
   or an askpass; never `StrictHostKeyChecking no`; never forward the
   agent; show ssh's words.
4. **OpenSSH multiplexing is the right primitive and has sharp edges.**
   `ControlMaster yes` + `ControlPath` give every later command (uploads,
   probes, the relay) the one authenticated connection; `ControlPersist
   no` ties the master's life to its process (Zed's choice, with
   `kill_on_drop`); the socket path must fit `sun_path` (104 bytes on
   macOS; ssh dies with "ControlPath too long"), should use `%C` or a short
   hash in a directory "not writable by other users"; `ssh -O check|exit`
   manage it; `ServerAliveInterval 15` with `ServerAliveCountMax 3`
   disconnects "after approximately 45 seconds" of silence (JetBrains users
   cure VPN drops with `ServerAliveInterval 5`); `-T` disables the PTY,
   `LogLevel=ERROR` hides "Connection to … closed" while keeping errors,
   and the host belongs after `--` with the user in `-l`, so a host named
   `-oProxyCommand=…` is only a name (Zed's test). macOS 14 ships OpenSSH
   9.4p1 or later (third-party table), so every option here exists.
5. **Install by uploading over the connection you already have; match the
   version exactly; keep few copies; avoid the login shell.** VS Code
   downloads on the host and falls back to upload (`remote.SSH.
   localServerDownload`), keeps the last five server versions (145 MB each
   filled small homes), stores lock files in `/tmp` for NFS homes, and
   times out on fish/tcsh login shells (open since 2020; its bootstrap is
   `echo <script> | ssh host bash`). Zed requires the server's version to
   equal Zed's, probes `<path> version`, uploads through SFTP then SCP
   (SFTP "may disable interactive password prompts in batch mode"), then
   `gunzip`, `chmod 0755`, `mv`; it detects the platform with `uname -sm`.
   Hosts without internet are a documented VS Code pain. Lesson: upload the
   bundled binary through the master, verify a SHA-256 on the host, run
   `version` before trusting it, keep two builds, drive everything with
   `sh -c` and never a login shell.
6. **Build the host binary static (musl); fix its allocator.** VS Code's
   glibc floor (2.28 since 1.99) locked users out of older hosts and
   spawned a `patchelf` workaround; its own bootstrap CLI is a musl build.
   Zed's "official Linux release builds a musl/static remote server" and
   ships `notify` (inotify) in it. Rust's musl targets link the C runtime
   statically by default; `cargo-zigbuild` cross-compiles them from macOS
   without Docker, compiling `cc`-built crates (tree-sitter grammars,
   bundled SQLite) through `zig cc`; `cross` needs Docker. musl's malloc is
   slow under threads: ripgrep and uv swap in jemalloc on musl; jemalloc's
   compiled page size is a risk on 16 KiB-page aarch64 kernels (third-party
   snippets), so mimalloc, which needs only a C compiler, is the safer swap.
   The runtime frees the map's memory with `malloc_zone_pressure_relief` on
   macOS; mimalloc's `mi_collect` does the same job.
7. **inotify has limits and the error for them reads like a full disk.**
   Linux caps watches at `fs.inotify.max_user_watches` (1 % of memory,
   8,192–1,048,576; one watch per directory for a recursive watch, about
   1 KiB each) and instances at 128; exceeding them is `ENOSPC`/`EMFILE`.
   `notify` maps `ENOSPC` to `ErrorKind::MaxFilesWatch` and reports queue
   overflow as a rescan; VS Code's docs give the fix (`sysctl
   fs.inotify.max_user_watches=524288`) and its server prints "No space
   left on device or exceeds fs.inotify.max_user_watches?". Lesson: name
   the limit in the message, keep working without the watcher (Noon's
   Changes polls Git anyway; presence comes from the hooks).
8. **The agents run on Linux hosts as they do here.** Claude Code
   officially supports Ubuntu 20.04+/Debian 10+/Alpine 3.19+ on x64 and
   ARM64 with a native installer (`~/.local/bin/claude`) that needs no
   Node; its folder-trust dialog appears "in interactive sessions only",
   keyed on the Git root in the host's `~/.claude.json`, so it behaves on a
   host as in Play. Codex ships musl builds for x86_64 and arm64; its Linux
   sandbox needs unprivileged user namespaces (bubblewrap) and falls back
   to a bundled `bwrap`. Both find their tools on the login PATH, which the
   runtime already reads (RG1). Nothing in their documentation is
   SSH-specific.

## The decision

**A project can live on another computer. Noon connects with your own
`ssh`, puts its helper there once, and from then on the host's projects
look and work like local ones; the agents keep working there when the
Mac sleeps, the network drops or Noon quits.**

What the user does: File → Add Project over SSH…; pick a host from
`~/.ssh/config` or type `user@host`; if ssh asks anything (a new host's
fingerprint, a passphrase, a 2FA code) it appears in a terminal in the
sheet exactly as in Terminal.app; pick the repository's folder on the
host; done. The project sits under its host's name in Projects with a
connection dot. Tasks, terminals, Changes, Merge, Files, the Git panel, the
map, cleanup and notifications are the same views on the same protocol.
Reveal in Finder and Open in <editor> give way to Open in Terminal (an ssh
session in that folder). Noon updates its helper on the host when Noon
updates. Remove Host offers to remove `~/.noon` there.

1. **The runtime runs on the host; the protocol doesn't change.** The
   same `atlas-runtime`, built static for Linux x86_64 and aarch64, in
   `~/.noon/runtime/<build>/`, with its data in `~/.noon/data`. Every
   method the app uses is unchanged over ssh; the few additions are for
   what the app used to do on the local disk (`agents.identities.set`,
   `folder_present`, `logs.tail`, `host.folders`) and for latency
   (`session.output wait_ms`).
2. **A connection is the user's `/usr/bin/ssh`, nothing else.** One master
   connection per host (`ControlMaster`, a short socket under the app's
   data folder), opened under a PTY in a Noon terminal so every prompt is
   ssh's own; then every channel (`uname`, the install, the relay) rides
   the master with `-T`, `LogLevel=ERROR`, `-l user -- host`. Keepalive
   15 s × 3. No agent forwarding, no `StrictHostKeyChecking no`, no
   `BatchMode` on the master, no stored password or passphrase, no login
   shell for control commands (`sh -c`). The user's config rules (jump
   hosts, agents, `Include`) apply because ssh reads it.
3. **The helper outlives the connection.** `atlas-runtime serve --listen`
   serves a Unix socket in its data folder and keeps its tasks when the
   client goes; `atlas-runtime attach` (what ssh runs) starts it if needed
   and relays stdio to the socket. The newest client wins (the old one is
   told `replaced`). With no client and no task for 15 minutes the helper
   exits. Locally nothing changes: the app still owns its child process.
4. **The app holds one connection per host.** `RuntimeClient` takes a
   transport (the local process, or an ssh process); `AtlasStore` owns a
   `RuntimeConnection` per host and merges their projects; a project knows
   its host; every call site asks the project's or session's connection.
   Ids are UUIDs already, so nothing collides.
5. **The helper is uploaded from the app.** Both Linux builds are in the
   bundle (gzipped, about 10 MB each); the installer is a POSIX `sh` script
   fed over the master with the binary on stdin, verified by SHA-256 and
   by running `version`, placed atomically; two builds kept. Hosts need no
   internet, no `curl`, no particular glibc.
6. **Reconnect is automatic and honest.** Backoff from 1 s to 60 s, stop on
   sleep, resume on wake; the UI says "Reconnecting to <alias>…" and never
   infers a task's end; a changed host key stops everything with ssh's
   own warning. A helper that died comes back with its workspaces and the
   tasks `interrupted`, resumable, as after a local crash.
7. **Measured latency.** Terminal output long-polls so a keystroke's echo
   costs one round trip; compression is measured, not assumed; a fixture
   with `tc netem` at 80 and 200 ms RTT gives the numbers.
8. **Tested without a real host.** A Linux container with `sshd` is the
   host for every automated check: install, attach, detach, reattach, kill,
   reboot, changed key, two clients, idle exit, upgrade.

### Why not the alternatives

- **Mounting the host (SSHFS, SMB) and adding the mount as a project:**
  the agents would run on the Mac against a network file system; Git and
  the watcher over FUSE are slow and lossy; JetBrains calls NFS/SMB "not
  acceptable" for the same reason. Nothing of the ask is met.
- **A bundled SSH library (libssh2, russh):** loses `~/.ssh/config`,
  ProxyJump, agents, FIDO keys and Tailscale; JetBrains' in-process client
  is the cautionary tale. More code, less reach.
- **A TCP port with TLS and a token (JetBrains):** a second authentication
  surface and a firewall conversation; ssh already authenticates.
- **Port forwarding to a server port (VS Code's classic mode):** a
  loopback port and a connection token on the host for nothing stdio can't
  do; VS Code itself moved to stdio (`command-shell`) in 2024.
- **An askpass helper instead of a PTY (Zed):** more code (a socket, a
  script, a prompt renderer) to show what the terminal view shows already,
  and a place to get a prompt subtly wrong; Noon has a terminal.
- **Downloading the helper on the host:** needs internet, `curl` and a
  release URL per build; a copy in the bundle is always the right version.
- **One shared daemon on the Mac proxying hosts:** every host would wait
  on one process; the app already multiplexes connections.
- **The local runtime owning the ssh processes:** couples two things that
  fail independently; the app's connection layer stays in Swift where the
  UI's states are.

### Decisions taken for the user (say so if you disagree)

1. **Tasks on a host keep running when Noon quits, the Mac sleeps or the
   network drops.** Locally, quitting still stops tasks (unchanged).
2. **Hosts are Linux x86_64 and aarch64.** macOS or Windows hosts are not
   in this sprint (a Mac host could take the bundled Mac runtime later).
   Requirements on the host: `sshd` you can reach from Terminal, Git, the
   agents you want installed there, about 200 MiB free in `$HOME`.
3. **Noon's files on the host live in `~/.noon`** (`runtime/<build>/`,
   `data/`, `data/Logs/`), one folder the user can see and remove, as VS
   Code's `~/.vscode-server` and Zed's `~/.zed_server`.
4. **The app grows by about 20 MB** (two gzipped Linux runtimes); the host
   needs no internet.
5. **Noon never forwards your SSH agent to the host and never stores a
   password or passphrase.** Git on the host uses the host's own
   credentials, as it would in a shell there.
6. **One Noon at a time per host:** a second Mac connecting takes over;
   the first says "Connected elsewhere".
7. **The helper exits after 15 minutes with no tasks and no Noon.**

### Reliability (the bars)

- A dropped connection never ends a task: in every fixture case (drop,
  sleep, quit, helper killed, host rebooted, key changed, two clients) the
  task's state after reconnect is what the host's runtime says, never
  inferred by the app.
- Reconnect within 10 s of the network returning; attempts stop on sleep
  and while a prompt is shown; no attempt storm (backoff capped at 60 s).
- A client's keystroke during a reconnect fails with one visible sentence,
  never silently.
- The install is atomic: a failed or interrupted upload leaves no
  `~/.noon/runtime/<build>/`; a tampered binary is refused by checksum.
- Echo at 80 ms RTT: p95 ≤ RTT + 40 ms; no request times out at 200 ms RTT
  on a 20,000-file project; the whole map of a 100,000-file project reads
  within the inspection deadline.
- Five hosts × four tasks (the fixture, three containers suffice): the
  app's main thread as idle as the realistic soak's bar; one ssh master and
  one relay per host; the Mac's open descriptors bounded (no channel per
  request).
- No process left behind: `Remove Host` with "also remove ~/.noon" leaves
  no file and no process; without it, the helper exits on its idle timer.

### Security (the rules)

Never `StrictHostKeyChecking no`; never `-A`/`ForwardAgent yes` (pass
`ForwardAgent=no` explicitly); never echo the PTY's bytes to a log; never
build a remote command from unquoted input (one `shellQuote`, tested); the
host after `--`, the user in `-l`; the control socket 0600 in a 0700
folder, peer uid checked; `~/.noon/data` 0700; the uploaded binary verified
on the host (SHA-256 computed by the app from the bundle, then `version`);
hosts and aliases stored, nothing secret; the fixture's keys are
throwaway and never a real key.

### Maintainability (the shape)

- Runtime: `Runtime/src/platform/{mod,macos,linux}.rs` for the cfg'd bits
  (child processes, priority, footprint, memory release, the Git binary,
  the temporary root); `Runtime/src/listen.rs` (`serve --listen`,
  `attach`); `Runtime/src/host.rs` (`hello.host`, `host.folders`,
  `logs.tail`). Everything else untouched.
- Core: `Core/Sources/AtlasCore/Hosts/` (`SSHHost`, `HostStore`,
  `SSHConfigReader`, `ShellQuote`, `HostConnection`, `RuntimeTransport`);
  no AppKit.
- App: `Atlas/Models/RuntimeConnection.swift` (what `connect` did, per
  client), `Atlas/Views/Hosts/` (the sheet, the section, the host menu).
- Scripts: `scripts/linux/` (Dockerfile, suites, skips), `scripts/remote/
  install.sh`, `scripts/ssh_fixture.py`, `scripts/test_listen.py`,
  `scripts/test_remote_host.py`, `scripts/test_host_connection.sh`,
  `scripts/measure_remote_latency.py`, `scripts/build-remote-runtime.sh`.
- One text per state, in Help's voice, in `UserText.swift`.

## Where things are

| What | Where (line numbers approximate, November 9) |
| --- | --- |
| The app spawns and reads the runtime | `Core/Sources/AtlasCore/RuntimeClient.swift` ~147–200 (init, pipes, `read`), ~472–560 (`hello`), ~226–251 (`fail`), ~925–934 (`shutdown`, `deinit`) |
| The store's connect loop, reconnect, quit | `Atlas/Models/AtlasStore.swift` ~382–402 (`reconnect`), ~419–522 (`connect`), ~1225–1246 (`shutdown`); `Atlas/AtlasApp.swift` ~319–372 (quit dialog) |
| Call sites of `client` | `AtlasStore.swift`, `RuntimeClient.swift`, `ArchitectureClient.swift`, `Files.swift`, `WholeMap.swift`, `InspectionQueue.swift`, `LiveSessionsView.swift`, `LiveChangesView.swift`, `TerminalPresentation.swift` |
| Terminal output loop, keystrokes, registry | `Terminal/Sources/AtlasTerminal/TerminalPresentation.swift` ~18–45, ~157–197, ~315; `TerminalRegistry.swift` ~6–37; SwiftTerm's local PTY: `Terminal/vendor/SwiftTerm/Sources/SwiftTerm/LocalProcess.swift`, `Pty.swift` |
| `serve`: lock, stdin reader, stdout writer, main loop, shutdown | `Runtime/src/server.rs` ~3315–3400, ~3478, ~3151–3222, ~3542 |
| `hello`, capabilities | `Runtime/src/server.rs` ~250; `Runtime/src/capabilities.rs`; `scripts/generate_capabilities.py --check`; `Core/Sources/AtlasCore/RuntimeCapabilities.swift` |
| Output retention | `Runtime/src/database.rs` ~865–937 (`OUTPUT_LIMIT` in `protocol.rs:21`) |
| Darwin-only code | `Runtime/src/background.rs` ~69–86; `Runtime/src/codegraph/index_main.rs` ~105–125; `Runtime/src/codegraph/base.rs` ~40–45, ~288 |
| Git binary, Command Line Tools check, agent search paths | `Runtime/src/tools.rs` ~17–79; `/usr/bin/git` also in `workspace.rs:36`, `merge.rs:657,991`, `git_ops.rs:126`, `review.rs:752,898`, `git_panel.rs:2422`, `workspace_watch.rs:643,859` |
| Login environment | `Runtime/src/login_env.rs` ~127–245 |
| Watchers | `Runtime/src/workspace_watch.rs` ~216–326; `Runtime/src/architecture/watch.rs` ~507; `Runtime/src/graph_index.rs` ~456 |
| Hook and MCP commands (`current_exe`) | `Runtime/src/provider.rs` ~150–280; `Runtime/src/codex.rs` ~27–35, ~494–541; `Runtime/src/agents/mcp.rs` ~48–62 |
| Temporary socket folders | `Runtime/src/private_tmp.rs` |
| Add Project, confirm folder, tools, CLT install | `Atlas/Models/AtlasStore.swift` ~816–853, ~893–931 |
| Local path actions | `Atlas/Views/DocumentView.swift` ~351–391; `ContentView.swift` ~350–363, ~603–606; `ProjectInspector.swift:48`; `SessionInspector.swift:222`; `AgentPresenceViews.swift:683`; `ArchitectureMapViews.swift` ~836; `Core/Sources/AtlasCore/Files.swift` ~662–769 |
| Folder-missing check | `Core/Sources/AtlasCore/ArchitectureMap.swift` ~136–140 |
| Agent names file, diagnostics, runtime log | `Core/Sources/AtlasCore/AgentIdentity.swift` ~116–150; `DiagnosticsBundle.swift` ~84–100; `RuntimeLog.swift` |
| Projects navigator, connection label | `Atlas/Views/ContentView.swift` ~502–537, ~579 |
| Notifications' click to terminal | `Atlas/Models/AgentNotificationService.swift` ~61–166; `AtlasStore+AgentPresentation.swift` ~9–16 |
| Runtime build and release checks | `scripts/build-runtime.sh`; `atlas.xcodeproj/project.pbxproj` (phase "Build and embed Atlas runtime"); `scripts/release/build.sh`, `inspect.sh`, `embedded-checks.sh`; `docs/RELEASE_PACKAGING.md` |
| Gates | `scripts/verify.sh`; `.github/workflows/{fast,foundation,runtime}.yml`; `scripts/check_file_sizes.py` |
| Help, checklist | `docs/NOON_HELP.md`; `docs/UI_ACCEPTANCE_CHECKLIST.md` |

## Pitfalls known before starting

- **`ControlPath` is limited to 104 bytes on macOS.** `~/Library/Application
  Support/dev.thenoonlight.atlas/ssh/` is about 70; the socket name must be
  short (an 8-hex hash), never `%C` plus the alias. Assert the length in a
  test.
- **`-N -M` prints nothing on success.** Detect the master with `ssh -S
  <sock> -O check -- <host>`; don't parse the PTY.
- **A login shell can break the control channel** (fish, tcsh, a `.bashrc`
  that prints). Every remote command is `sh -c '…'` run by sshd's default
  shell for the user; the *runtime* reads the login environment itself
  (RG1), with its 5 s deadline.
- **SFTP and SCP in batch mode disable prompts** and may open a second
  authentication. Upload with `ssh -S <sock> … -- <host> 'sh -s …' <
  file.gz` over the master: one channel, no prompt.
- **`LogLevel=ERROR` keeps the "REMOTE HOST IDENTIFICATION HAS CHANGED"
  warning** (it's an error); SH3's probe confirms it reaches the terminal
  and the log.
- **Hooks reference the binary's absolute path.** Never remove a build's
  folder while a task of that build runs; the installer keeps two builds
  and the probe removes only non-running older ones.
- **inotify's `ENOSPC` is not a full disk.** Map `MaxFilesWatch` to the
  `watch_limit` message (SH0).
- **Codex's sandbox needs user namespaces**; a host that forbids them
  fails Codex's commands, not Noon. Help says so in one sentence.
- **The runtime's `/tmp` sockets** are fine on Linux (108 bytes); `/tmp`
  mounted `noexec` doesn't matter for sockets; a `noexec` `$HOME` does
  matter for the binary: the installer's `version` step catches it (exit 6).
- **The build id must not be `CARGO_PKG_VERSION`** (0.1.0 forever);
  SH2 compiles the app's version, build number and commit into the binary.
- **`cargo check` for the musl target needs the target installed but no
  linker**; linking needs zig. Keep `fast` to the check.
- **Debug (Play) builds must not need zig**: without `cargo-zigbuild` the
  remote build phase writes an empty manifest and warns, so Play still
  builds; Release requires it.
- **Both `OUTPUT_LIMIT` and `max_sessions` are per runtime, now per host.**
- **The Linux fast gate on GitHub won't run until billing is fixed**
  (Waiting on the user); the local container tier is the gate meanwhile.

---

## SH0: the runtime runs on Linux

**Goal.** `cargo test --workspace` passes for `x86_64-unknown-linux-musl`,
the runtime serves a shell task inside a Linux container, the runtime
suites that can run there run there, and `verify.sh fast` type-checks the
Linux target so macOS work can't break it.

**Steps.**
1. `Runtime/src/platform/`: move the Darwin-only code behind one module
   with a macOS and a Linux implementation of the same functions:
   - `children(parent) -> Vec<i32>` (from `background.rs:69–86`): Linux
     reads `/proc/<pid>/task/*/children` (CONFIG_PROC_CHILDREN, on every
     mainstream distribution kernel) and falls back to scanning
     `/proc/[0-9]*/stat` for the parent's pid; `PROCESS_LIMIT` kept. Test:
     a spawned `sh -c 'sleep 30 & sleep 30'` lists two children.
   - `background()` (from `index_main.rs:107`): Linux
     `setpriority(PRIO_PROCESS, 0, 19)` and `ioprio_set` to the idle class
     through `libc::syscall(SYS_ioprio_set, …)` (ignore failure).
   - `resident()` (from `index_main.rs:114`): Linux reads `Pss:` from
     `/proc/self/smaps_rollup`, else `statm` resident × page size.
   - `release_memory()` (from `base.rs:42,288`): macOS
     `malloc_zone_pressure_relief`; Linux glibc `malloc_trim(0)`; musl
     with mimalloc `mi_collect(true)`.
   - `git_binary() -> &'static Path`: macOS `/usr/bin/git` (unchanged,
     Apple's Git); Linux the first `git` on the runtime's login PATH
     (`tools::search_paths` order), resolved once per process, never from
     the current folder. The seven literal `/usr/bin/git` call sites use it.
     `tools::git_check` on Linux skips `xcode-select` and reports
     `{"available": false, "reason": "git_missing"}`; the app's text
     (SH5) says "Install Git on <alias>".
   - `temporary_root()`: `$XDG_RUNTIME_DIR` when set, a folder, owned by
     the user and 0700; else `/tmp` (keep macOS's 104-byte bound as the
     rule everywhere).
2. Allocator: `mimalloc` as `#[global_allocator]` on `target_env = "musl"`
   (`[target.'cfg(target_env = "musl")'.dependencies]`); the notices
   check (`scripts/generate-notices.py`) learns the new crate.
3. Shells: `login_env.rs:153` falls back to `/bin/sh` when `/bin/zsh`
   is missing; the Shell provider accepts `bash` when `zsh` isn't there.
4. inotify: `notify::ErrorKind::MaxFilesWatch` and `Io` with `EMFILE` in
   `workspace_watch.rs` and `architecture/watch.rs` become the failure
   reason `watch_limit`, carried where the watcher's `failed` state already
   is (name the field in PROTOCOL.md), with the text "The computer's
   file-watch limit was reached. On it, run `sudo sysctl
   fs.inotify.max_user_watches=524288`." Changes and the hooks keep
   working; only the watcher's edits stop. Test under
   `--sysctl fs.inotify.max_user_watches=64`.
5. Git versions: run the Git-observation suites (`test_git_activity`-style
   and the review's `check-attr` paths) against Git 2.39 (Debian 12) and
   2.43 (Ubuntu 24.04) in the container; record what differs from 2.54
   (Trace2 event shapes) and fix or list it in Known limits.
6. The tier: `scripts/linux/Dockerfile` (Debian 12: `git`, `python3`,
   `openssh-server`, `build-essential`, rustup with the repo's toolchain,
   the two musl targets); `scripts/verify.sh linux` builds the image, then
   runs in it `cargo fmt --check`, `clippy -D warnings`, `cargo test`,
   `cargo build`, and the suites in `scripts/linux/suites.txt` (start with
   `test_runtime.py`, `test_integration.py`, `test_workspace_ownership.py`,
   `test_files.py`, `test_git_panel.py`, `test_agent_facts.py`, the cleanup
   suites; add the rest as they pass; a suite that can't pass for a Linux
   reason goes in `scripts/linux/skips.txt` with the reason). The tier
   picks `docker`, `podman` or `container`, whichever is installed, and
   otherwise prints the sentence and exits 2. `.github/workflows/linux.yml`
   (`ubuntu-latest`, `workflow_dispatch` and pull requests) runs the same
   steps without the container; it won't run until billing is fixed.
7. `verify.sh fast` gains `cargo check --locked --target
   x86_64-unknown-linux-musl --workspace --all-targets`; the hosted
   `fast.yml` adds the target to `dtolnay/rust-toolchain` (`targets:`).

**Checks.** `verify.sh fast` (exit 0, with the new check); `verify.sh
linux` (exit 0 with its skips file, or recorded as not run with the
blocker); macOS `verify.sh runtime` unchanged (exit 0); the two new
platform tests on both OSes. **Size.** L. **Docs.** DEVELOPMENT.md
(targets, the container tier), ARCHITECTURE.md ("Processes and ownership":
the runtime builds for Linux; what the platform module holds),
PROTOCOL.md (`watch_limit`). **Probe (for the reviewer):** does any Linux
branch weaken a safety check (file_write's immutable-flag check is macOS
only: is a read-only file still refused on Linux through mode and uid?);
can `children` on Linux ever list another user's process; can
`git_binary` resolve to a `git` inside a repository or the data folder;
does the idle-class `ioprio_set` apply to the indexer only, never to
`serve`.

## SH1: a helper that outlives its connection

**Goal.** A runtime started with `--listen` keeps its tasks when its
client goes away, takes the next client, replays their output, tells a
displaced client why, and exits on its own when idle; a thin `attach`
relays stdio to it. Locally nothing changes.

**Steps.**
1. `serve --data-dir D --listen` (`Runtime/src/listen.rs`, called from
   `server.rs::run` after the lock): bind `D/control.sock` (0600; the
   folder is 0700; remove a stale socket only after a `connect` to it
   fails), accept one client at a time on a thread, check the peer's uid
   (`SO_PEERCRED`/`LOCAL_PEERCRED`) equals ours; the reader and writer
   threads (`server.rs` ~3362–3392) work on the accepted stream; on the
   client's EOF `disconnected` is not set and the loop waits for the next
   client; `diag!` lines go to `D/Logs/runtime.log` as well (rotation at
   4 MiB to `.1`, moved from the app's `RuntimeLogFile` rule to the
   runtime, used in both modes).
2. The newest client wins: a second connection makes the first receive
   `{"version":1,"id":"","error":{"code":"replaced","message":"Another
   Noon connected to this computer."}}` and its stream closes; the app
   treats `replaced` as "Connected elsewhere" (SH3).
3. Idle exit: no client for 15 minutes (`IDLE_EXIT`, debug knob
   `ATLAS_IDLE_EXIT_SECS`) and no session `preparing|running|stopping`, no
   merge, cleanup or repository operation running → log "idle, exiting"
   and take the normal `shutdown` path. Decide under the control loop, so
   a `session.start` arriving at that moment is served or refused, never
   lost.
4. `shutdown` accepts `{"if_idle": true}` (capability
   `shutdown_if_idle_v1`): refused with `{stopped: false, reason:
   "tasks_running", count}` while a task runs; SH8's update uses it.
5. `attach --data-dir D [--start | --no-start]`: connect to
   `D/control.sock` and relay bytes both ways (no parsing; frames are
   lines), exit 0 when either side ends. With `--start` and no listener:
   spawn `<current_exe> serve --data-dir D --listen` detached (`pre_exec`
   `setsid`; stdin `/dev/null`; stdout and stderr to `D/Logs/runtime.log`;
   cwd `/`), wait up to 10 s for the socket, then relay; a start that
   fails prints the log's last 20 lines to stderr and exits 92.
   `--no-start` with no listener exits 90. `attach` never takes the lock.
6. `version` prints the build id (SH2 compiles it in; until then
   `CARGO_PKG_VERSION`); `hello` gains `build` and `host: {os, arch,
   hostname, user, home}`; capability `serve_listen_v1`. `logs.tail
   {bytes ≤ 262144}` → `{text}` (capability `logs_tail_v1`) reads the
   runtime's own log for Save Diagnostics (SH4).
7. Tests, `scripts/test_listen.py` (added to the runtime tier and
   `scripts/linux/suites.txt`): `serve --listen` in a fixture data dir;
   `attach`, `hello`; a shell task printing a counter every second; kill
   the `attach` process; 5 s later `attach` again: the task is `running`
   and `session.output` from 0 holds the lines printed meanwhile; two
   attaches at once: the first reads `replaced`; `--no-start` without a
   listener exits 90; idle exit with `ATLAS_IDLE_EXIT_SECS=2` after the
   task ends; `shutdown` stops the task and the process; `shutdown
   {if_idle}` refused while it runs; a stale socket file is replaced;
   SIGTERM to the listener behaves as today; a connection from another uid
   is refused (run the probe as `nobody` in the container).

**Checks.** cargo tests for `listen.rs`; `test_listen.py` exit 0 on macOS
and in the Linux tier; `verify.sh fast`; the runtime tier unchanged (stdio
mode untouched). **Size.** M–L. **Docs.** PROTOCOL.md (a "Connections"
paragraph: stdio or `--listen`; `replaced`; `shutdown.if_idle`;
`logs.tail`; `hello.build`, `hello.host`), ARCHITECTURE.md ("Processes and
ownership": listen mode is for hosts; locally the app still owns the
process; what a displaced client sees). **Probe:** can a half-closed client
leave the accept thread stuck; is `replaced` written and flushed before the
close; does the idle timer count a `preparing` task as idle; does `attach
--start` race another `attach --start` (both try to spawn: the lock makes
the loser exit; the loser must then connect, not fail).

## SH2: the bundle carries the host runtime, and a host to test against

**Goal.** Noon.app holds static Linux runtimes for both architectures with
a build id, the installer puts the right one on a host over an existing
ssh connection and refuses anything wrong, and an automated Linux `sshd`
fixture proves install → attach → `hello` with the real `/usr/bin/ssh`.

**Steps.**
1. Build id: `Runtime/build.rs` embeds `NOON_BUILD` =
   `<MARKETING_VERSION>-<CURRENT_PROJECT_VERSION>+<short sha>[-dirty]`,
   passed by the build scripts from Xcode's variables (a plain `cargo
   build` embeds `0.0.0-dev+<sha>`); `version` prints it; `hello.build`
   reports it; the app takes its own build from the local runtime's
   `hello` (same bundle) as the build every host must have.
2. `scripts/build-remote-runtime.sh`: `cargo zigbuild --locked --profile
   remote --target x86_64-unknown-linux-musl --target
   aarch64-unknown-linux-musl` (`brew install zig`; `cargo install --locked
   cargo-zigbuild`; the targets from the executor section). `[profile.
   remote]` inherits `release` with `strip = true`, `lto = "fat"`,
   `codegen-units = 1` (the `strip = "none"` reason is the Xcode 27
   proc-macro dylib on the Mac, not a cross target). Output:
   `Contents/Resources/remote/atlas-runtime-linux-x86_64.gz`,
   `…-aarch64.gz` and `manifest.json` `{build, files: {<name>: {sha256,
   size}}}`. A new Xcode phase after "Build and embed Atlas runtime":
   Release fails without the tools (one sentence); Debug runs it when
   `cargo-zigbuild` is on PATH, else writes an empty manifest and warns, so
   Play builds without zig. Budget: each gz ≤ 12 MiB; record the sizes.
3. `scripts/remote/install.sh` (POSIX sh, bundled as a resource, read by
   the tests from the repository): run on the host as `sh -s -- <build>
   <sha256> <size>` with the gz on stdin. Steps, each with its exit code:
   `uname -sm` must be `Linux x86_64` or `Linux aarch64` and `getconf
   LONG_BIT` 64 (3, "unsupported"); `$HOME` writable with ≥ 200 MiB free
   (4); `mkdir -p ~/.noon/runtime/<build>.tmp` and `cat` stdin to
   `atlas-runtime.gz` there; `sha256sum` or `shasum -a 256` equals (5);
   `gunzip`, `chmod 755`, `./atlas-runtime version` prints `<build>` (6:
   wrong binary or `noexec` home); `mv` the folder to
   `~/.noon/runtime/<build>`; remove older build folders beyond the newest
   two whose `data/control.sock` isn't answering (never the one `current`
   points to); `mkdir -m 700 -p ~/.noon/data`; print `installed <build>`
   last. `set -eu`, every path quoted, no `eval`.
4. `scripts/ssh_fixture.py`: builds `scripts/linux/Dockerfile` with
   `openssh-server`, a user `noon`, starts the container with port 2222 →
   22, generates an ed25519 key pair in the fixture folder, authorizes it,
   writes `ssh_config` (`Host noon-fixture`, `HostName 127.0.0.1`, `Port
   2222`, `User noon`, `IdentityFile`, `UserKnownHostsFile
   <fixture>/known_hosts`, `StrictHostKeyChecking accept-new`), waits for
   `sshd`; `--stop`; `--count N` for several hosts (SH7); `--netem <ms>`
   (SH7). Without a container runtime it exits 2 with the sentence.
5. `scripts/test_remote_host.py` (its own tier entry, `verify.sh remote`,
   not part of `full` until SH8): through the fixture and `/usr/bin/ssh -F
   <fixture>/ssh_config`: a master (`-N -M -S sock -o ControlPersist=no`),
   `-O check`; the installer with the x86_64 gz (from step 2, or from a
   plain `cargo build --target x86_64-unknown-linux-musl` inside the
   container when zig is missing; the test says which); `attach --start`
   over the master: `hello.build` equals, `hello.host.os == "linux"`;
   `project.add` of a repository made in the container; a shell task;
   detach; reattach; `shutdown`; a tampered gz exits 5 and leaves no
   `~/.noon/runtime/<build>`; a shadowed `uname` printing `Linux armv7l`
   exits 3; an interrupted upload (close stdin early) leaves only the
   `.tmp` folder, and a retry succeeds.

**Checks.** `verify.sh fast`; the Debug build with and without zig on
PATH; `test_remote_host.py` exit 0, or recorded as not run with the
blocker (then Waiting on the user: a container runtime). **Size.** L.
**Docs.** DEVELOPMENT.md (zig, zigbuild, the fixture, `verify.sh remote`),
RELEASE_PACKAGING.md (the `Resources/remote` files; `inspect.sh` additions
land in SH8). **Probe:** can the installer write outside `~/.noon`; can
a path with a space or quote break it; is the checksum the app sends
computed from the bundled file at install time (not copied from the
manifest); does a retry after exit 6 clean the `.tmp` folder.

## SH3: the host connection

**Goal.** Core connects to a host with the user's own `ssh`, shows ssh's
prompts in a Noon terminal, installs the helper when it's missing, hands a
`RuntimeClient` the relay channel, reconnects by itself and names its
state; proven against the fixture, including a changed host key and a
killed helper.

**Steps.**
1. `Core/Sources/AtlasCore/Hosts/SSHHost.swift`: `SSHHost {alias,
   hostName?, user?, port?}` (identity: alias), `HostStore` persisting
   `<data>/hosts-v1.json` (`{"schemaVersion":1,"hosts":[…]}`, ≤ 64 KiB);
   `SSHConfigReader` reads `~/.ssh/config`: `Host` entries without
   patterns (`*`, `?`, `!`), `Include` with `~`, globs and paths relative
   to `~/.ssh`, recursion depth ≤ 8; `/etc/ssh/ssh_config` is not read.
   Golden tests on fixture configs (including a `Match` block, ignored).
2. `ShellQuote.swift`: single-quote a string for `sh`; tests with `'`,
   spaces, `$`, backticks, newlines, an empty string.
3. `RuntimeTransport.swift`: `.local(executable, dataDirectory)` (today's
   spawn, unchanged) and `.process(executable, arguments, environment,
   logName)`; `RuntimeClient.init(transport:)` (SH4 moves every caller).
4. `HostConnection.swift` (an actor), states `idle, connecting(step),
   connected(build), reconnecting(attempt, nextAt), connectedElsewhere,
   failed(reason)`; steps `master → probe → install → attach`:
   - **master:** `/usr/bin/ssh -N -M -S <data>/ssh/<8-hex> -o
     ControlMaster=yes -o ControlPersist=no -o ServerAliveInterval=15 -o
     ServerAliveCountMax=3 -o ForwardAgent=no -o ConnectTimeout=20 -o
     LogLevel=ERROR [-p N] [-l user] -- <hostname>`, run under a PTY with
     SwiftTerm's `LocalProcess` behind a `TerminalTransport` so the sheet
     (SH5) and the harness show and answer it; the 8-hex name is a hash of
     alias, user, host and port; the folder `<data>/ssh/` is 0700; a test
     asserts the socket path stays under 104 bytes for the longest data
     folder the app can have. Connected when `ssh -S <sock> -O check --
     <hostname>` exits 0, polled every 250 ms with no deadline while the
     PTY shows a prompt (a prompt is any output after the last newline
     ending in `: ` or `? `; otherwise 60 s). If the user's own config has
     a live master (`ssh -G <hostname>` → `controlpath`, then `-O check`
     exits 0), use it and skip this step.
   - **channels:** `/usr/bin/ssh -S <sock> -o ControlMaster=no -o
     LogLevel=ERROR -T [-l user] -- <hostname> <command>`; every command is
     `sh -c '<fixed text>'` with variables through `ShellQuote`.
   - **probe:** `uname -sm; test -x ~/.noon/runtime/<build>/atlas-runtime
     && ~/.noon/runtime/<build>/atlas-runtime version` → decide install.
   - **install:** SH2's script with the matching gz on stdin, progress by
     bytes written, 10-minute cap; exit codes mapped to one sentence each
     (3: "Noon supports Linux on Intel and ARM computers; <alias> is
     <uname>"; 4: "Not enough space in the home folder on <alias>"; 5 and
     6: "Noon's helper couldn't be installed on <alias>" with the code).
   - **attach:** the channel `~/.noon/runtime/<build>/atlas-runtime attach
     --data-dir ~/.noon/data --start` becomes the `RuntimeClient`'s
     transport; its stderr (ssh's and the remote `attach`'s) goes to
     `<data>/Logs/hosts/<alias>.log` (4 MiB, one `.1`), never the PTY's
     bytes.
5. Reconnect: on the channel's EOF, the master's exit, or the client's
   120 s watchdog: `reconnecting`, backoff 1, 2, 4, 8, 16, 30, 60 s (±20 %
   jitter), each attempt `-O check` (a live master is reused) then attach
   `--start`; the PTY is shown only when ssh prints a prompt;
   `NSWorkspace.willSleepNotification` stops attempts, `didWake` tries at
   once (Core takes the notifications through an injected source, so the
   tests drive them). After `replaced`: `connectedElsewhere`, no automatic
   attempt. Disconnect: `ssh -S <sock> -O exit -- <hostname>`, then
   SIGTERM to the master; the helper keeps running. "Stop Noon's helper on
   <alias>": `shutdown` through the protocol, then disconnect.
6. Tests: Core unit tests with a scripted `scripts/test_fixtures/fake-ssh.sh`
   (records its arguments; plays a master that asks "Are you sure you want
   to continue connecting (yes/no/[fingerprint])?" and succeeds after
   `yes`; one that exits 255 "Connection refused"; a channel that answers
   `hello`) covering the argument order (`-l user -- host`, no `user@host`),
   the socket path length, the backoff sequence, sleep/wake, `replaced`,
   and that no PTY byte reaches the log. `scripts/test_host_connection.sh`
   (a Swift harness like `test_inspection_coordinator.sh`) against the
   fixture when a container runtime exists: first connection with an empty
   `known_hosts` (the question appears on the PTY; the harness types
   `yes`), install, attach, `hello`; `-O exit` on the master → `reconnecting`
   → `connected` within 10 s; `docker exec pkill -f 'serve --data-dir'` →
   reconnected with the task `interrupted`; the fixture's host key
   regenerated → `failed` with ssh's "REMOTE HOST IDENTIFICATION HAS
   CHANGED" text in the state and the log, never auto-accepted.

**Checks.** Core tests; the harness (exit 0 or recorded); `verify.sh fast`
and `app`; Debug build. **Size.** L. **Docs.** ARCHITECTURE.md, a new
section "Hosts over SSH" (the pieces, the states, the socket folder, the
rules in "Security" above verbatim). **Probe:** can a passphrase or 2FA
code reach any log or crash report; is the hostname ever interpolated into
a shell string; can two reconnect paths run at once (master EOF and
channel EOF); does `LogLevel=ERROR` hide the changed-key warning (it must
not: verify with the regenerated key); does a cancelled connection leave a
master process or a PTY behind.

## SH4: many runtimes in one app

**Goal.** `AtlasStore` runs one `RuntimeConnection` per host beside the
local one; a project knows its host; everything the app shows for a local
project it shows for a host project; the local path is unchanged (the app
harnesses pass as before).

**Steps.**
1. `Atlas/Models/RuntimeConnection.swift` (≤ 1,000 lines): what
   `connect(firstLaunch:reusing:)` does per client (`AtlasStore.swift`
   ~419–522: handshake with retries, `loadTools`, capabilities, the 1 s
   refresh loop, inspections start, workspace recovery, commits, files and
   repository connects, `onLateLaunchFailure`) moves here, parameterized by
   `RuntimeTransport` (SH3) and a `HostID?`. `AtlasStore` keeps `local:
   RuntimeConnection` and `hosts: [HostID: RuntimeConnection]`, merged
   `projects` and sessions with `AtlasProject.host: HostID?` and the
   session's host through its project; `client(forProject:)` and
   `client(forSession:)` replace `store.client` at the 54 call sites.
   `InspectionCoordinator.start(client:)` runs per connection (one
   `InspectionQueue` each, as it already takes a client); `TerminalRegistry`
   is keyed by client already; `providers`, `git`, `rescanning` become per
   connection and the agent menu of a task shows its host's agents.
   `AtlasStore.swift` shrinks: lower its limit with `--lower`.
2. Protocol for what the app did on the local disk: `agents.identities.set
   {agents}` (capability `agent_identities_v1`; the runtime writes
   `agent-identities-v1.json` in its data folder; the app uses the method
   whenever offered, locally too, and writes the file only for older
   runtimes); `snapshot`'s project record gains `folder_present: bool`
   (the runtime stats the path each snapshot; `ArchitectureMapStatus.
   folderMissing` reads it, keeping the `FileManager` check only when the
   field is absent).
3. Save Diagnostics: per host, `logs.tail` into `hosts/<alias>-helper.log`
   and the app's `Logs/hosts/<alias>.log`; publications of host projects
   are left out with a line saying so; redact the host's home
   (`hello.host.home`) as the Mac's is.
4. Notifications, selection, focus: session ids are UUIDs across hosts;
   `focusTerminal(sessionID:)` finds the session's connection; the
   notification identifier is unchanged. Quit: the dialog counts local
   tasks only and adds "Tasks on <aliases> keep running"; hosts are
   disconnected (`-O exit`), nothing stopped.
5. Reconnect UI plumbing: a host's state is published for SH5's section;
   requests to a reconnecting host fail with "Reconnecting to <alias>…";
   the terminal shows that sentence once per episode.
6. Tests: a Core test with two scripted transports proving projects merge
   without collision and `session.input` reaches the right one; `verify.sh
   app` and the harnesses (`test_session_inspector.sh`,
   `test_inspection_coordinator.sh`) unchanged; a runtime test for
   `agents.identities.set` and `folder_present` (rename the project folder
   under a fixture runtime: the next snapshot says `false`).

**Checks.** Debug build; `verify.sh fast` and `app`; the harnesses; the
runtime test; the file-size gate. **Size.** L. **Docs.** ARCHITECTURE.md
("Processes and ownership": the store owns one connection per host),
PROTOCOL.md (`agent_identities_v1`, `folder_present`). **Probe:** does any
view still read `store.client` or a single `providers`; is a session's
connection found through its project at every site (a removed project's
task?); does the local flow change anywhere (read the diff for the local
branches; run the app harnesses); does `folder_present` cost a `stat` per
project per second on a host with a slow home (acceptable; say so).

## SH5: Add Project over SSH

**Goal.** File → Add Project over SSH… connects to a host picked from
`~/.ssh/config` or typed, shows ssh's prompts, lets the user choose a
repository folder on the host, and adds it; host projects sit under their
host with a connection dot; local-only actions give way to Open in
Terminal; Help explains it. Visual acceptance is the user's.

**Steps.**
1. Runtime: `host.folders {path?, hidden?}` (capability `host_folders_v1`,
   `Runtime/src/host.rs`): the folders directly under `path` (default the
   user's home), each `{name, path, git_repository, symlink, readable}`,
   hidden ones only with `hidden: true`, byte order, at most 2,000, a 5 s
   deadline, on the inspection slots; refuses a file, a NUL, a relative
   path; follows a symlinked folder for listing and marks it; never lists
   inside `.git`. Test in `scripts/test_host_folders.py`.
2. The sheet, `Atlas/Views/Hosts/AddHostProjectSheet.swift` with a
   `HostPickerModel`: step 1, the config's aliases and a "user@host[:port]"
   field; step 2, the master's terminal (an `AtlasTerminal` view on SH3's
   `TerminalTransport`) with one status line under it ("Connecting to
   <alias>…", "Installing Noon's helper (8.4 MB)…", "Connected") and
   Cancel; the first install says in one sentence what goes on the host
   ("Noon puts its helper in ~/.noon on <alias>; agents run there, in their
   own workspaces"); step 3, a column browser from `host.folders` starting
   at home, repositories marked, Add enabled on a repository; `project.add`
   errors shown as locally. Escape cancels a connection in progress (the
   master is ended, nothing installed stays half-installed: SH2).
3. Projects navigator (`ContentView.swift` ~502–537): local projects first
   with no header (the look is unchanged when there are no hosts), then a
   section per host: alias, a dot (aqua connected, amber reconnecting or
   connecting, red failed; the state in the tooltip: BRAND.md's one meaning
   per colour), its projects; the host's context menu: Reconnect,
   Disconnect, Stop Noon's helper on <alias>… ("This stops N tasks"),
   Remove Host… (refused while it has projects; offers "Also remove ~/.noon
   on <alias>" with explicit confirmation; needs a connection). A host badge
   on the task row and the task header ("on <alias>").
4. Local-only actions for host projects and their tasks hidden: Reveal in
   Finder and Open in <editor> at every site in "Where things are"; Copy
   Path copies `<alias>:<path>`; Open in Terminal (new; local projects get
   it too) opens Terminal.app on `ssh -t [-l user] -- <hostname> 'cd
   <quoted> && exec "$SHELL" -l'` through a 0700 `.command` file in
   `<data>/ssh/` that deletes itself. The Git row (`FirstRunView`,
   `ContentView` ~1035) per host: "Install Git on <alias>" as a sentence,
   no button; the agent rows per host.
5. Help: NOON_HELP.md section "Working on another computer (SSH)" after
   "Getting started": what you need there (ssh access that works in
   Terminal, Linux on Intel or ARM, Git, the agents you'll use), what Noon
   does (`~/.noon`, the helper, tasks keep running when Noon quits), the
   prompts (ssh's own; Noon never stores a password), what's different (no
   Finder or editor; Open in Terminal), updates, removing. The release's
   bundled-help check covers it. `check_plurals.py` and
   `check_failure_colours.py` pass.
6. Checklist: UI_ACCEPTANCE_CHECKLIST.md gets a section "Hosts over SSH":
   connect with a passphrase key, a new host's fingerprint question, a
   wrong host name, a host without Git; add a project; a task with each
   agent; Changes, Merge, Files, the Git panel and the map on it; Open in
   Terminal; Stop the helper; Remove Host with and without `~/.noon`.

**Checks.** Debug build; `verify.sh fast` and `app`; `test_host_folders.py`;
`test_remote_host.py` extended with `host.folders`. **Size.** L. **Docs.**
as above plus ARCHITECTURE ("Hosts over SSH": the sheet's steps).
**Probe:** can a local path action still be reached by shortcut or menu
for a host project; are the texts in Help's voice with correct plurals;
can the `.command` file be read by another user; does the browser ever
list `.git`'s contents; is Remove Host's "also remove ~/.noon" impossible
while any task of that host runs.

## SH6: staying connected

**Goal.** A host project behaves predictably through every interruption,
with the right words on screen and no inferred state, and the fixture
proves each case.

**Cases** (each a test in `scripts/test_host_connection.sh` or
`test_remote_host.py`, and a checklist row):
1. Network drop (`docker pause` 40 s): within 45 s the host's dot turns
   amber and the section says "Reconnecting to <alias>…"; its tasks keep
   running; after `unpause`: connected within 10 s; terminals show the
   output printed meanwhile; Changes and the map resume.
2. Sleep and wake: attempts stop on sleep and one is made on wake
   (injected notifications).
3. Noon quits and relaunches: host tasks continue (SH4's dialog); at
   launch every stored host reconnects by itself; running tasks show as
   running with their history.
4. The helper dies (`pkill`): reattach starts a new one; tasks are
   `interrupted` with the runtime's recovery text; Resume works
   (workspaces retained on the host).
5. Host reboot (`docker restart`): as 4 through ssh's reconnect.
   A changed host key: the connection fails with ssh's own warning in the
   terminal and the state; nothing is accepted for the user; Help says
   what to check and the `ssh-keygen -R` step.
6. Two Macs (two attaches): the second wins; the first shows "Connected
   elsewhere" with Reconnect, and takes over when pressed.
7. Idle exit: no tasks and Noon disconnected for the timeout → the helper
   exits; the next connect starts it; nothing lost.
8. Disconnect or Remove Host while tasks run: Disconnect allowed (tasks
   continue; the section says so); Remove Host refused with the count;
   Stop the helper asks ("This stops N tasks on <alias>").
9. Notifications across a reconnect: NT1's one-alert-per-task rule holds
   (the injected notification center sees no duplicate).

**Checks.** The harness and the fixture tests (exit 0 or recorded); Core
tests for the state machine's transitions; Debug build; `verify.sh fast`.
**Size.** M–L. **Docs.** NOON_HELP.md ("If the connection drops"),
ARCHITECTURE.md ("Hosts over SSH": the states and what each means).
**Probe:** does any path show a task as ended before the host's snapshot
says so; can a `session.input` during reconnect be dropped without the
sentence; can the master's EOF and the channel's EOF start two reconnects;
is the idle exit ever reached while a task is `preparing`.

## SH7: latency and scale

**Goal.** Typing, browsing and the whole map stay usable at 80–200 ms RTT,
and five hosts with twenty tasks don't load the Mac; measured, with bars.

**Steps.**
1. `session.output` gains `wait_ms` (0–5,000; capability `output_wait_v1`):
   the reply waits, off the control loop (a condvar the output writer
   signals), until output after `after` exists or the time passes;
   `TerminalPresentation`'s loop uses `wait_ms: 2000` when offered (locally
   too: fewer wakeups), else today's 100 ms sleep; `session.stop`'s effect
   isn't delayed (stop wakes waiters). Echo becomes about one RTT.
2. Compression: measure `-o Compression=yes` on the relay for a whole-map
   read of a 100,000-file project and for typing; on by default if the map
   read is ≥ 30 % faster and echo isn't worse by more than 5 ms; else off.
   Record either way.
3. Budgets over ssh: the handshake 60 s (a cold start reads the login
   environment, up to 5 s, and opens the database); the install has its own
   progress and a 10-minute cap; inspection 25 s and `activity.read` 5 s
   stay unless the measurement says otherwise.
4. `scripts/measure_remote_latency.py`: the fixture with `--netem 40` (80 ms
   RTT) and `--netem 100` (200 ms): echo p50/p95 for 200 characters
   (`session.input` → `session.output` arrival), `files.list` of a
   20,000-file repository, a whole-map read, the per-second `snapshot`;
   then `--count 3` hosts × 7 shell tasks each writing every second, the
   app's load through the inspection-coordinator harness or
   `measure_load.py`. Report in `build/SH7/`. Bars: echo p95 ≤ RTT + 40 ms;
   `files.list` ≤ 2 × RTT + its local time; no timeout at 200 ms RTT; main
   thread as idle as the soak's bar.

**Checks.** The runtime test for `wait_ms` (wakes on output, returns at
the deadline, ignored by older clients, never holds an inspection slot);
the report; `verify.sh fast`; Debug build. **Size.** M. **Docs.**
PROTOCOL.md (`wait_ms`), ARCHITECTURE.md ("Terminals and output").
**Probe:** can a long-poll hold the control loop or a slot; do twenty
waiting polls cost twenty threads (use one waiter list); is the `more`
fast path kept.

## SH8: updates, packaging and release readiness

**Goal.** A host's helper follows the app's version without the user
doing anything, the release scripts and checks cover the Linux binaries,
and the docs say what's supported.

**Steps.**
1. Update flow (in SH3's probe): no `~/.noon/runtime/<app build>` →
   install (SH2). A helper of another build running: attach to it anyway
   (the protocol negotiates capabilities, as the older-runtime upgrade
   probes prove for data folders); the host's tooltip says "Noon's helper
   on <alias> is from <build>; it updates when its N tasks end"; when the
   snapshot shows no task, `shutdown {if_idle: true}` (SH1), then attach
   `--start` with the new build's exact path. A newer helper than the app
   (another Mac updated first): attach, same words, "update Noon". Older
   builds beyond two are removed by the installer when not running.
2. Release: `scripts/release/build.sh` requires the Linux binaries;
   `inspect.sh` lists `Contents/Resources/remote/`, runs `file` on each
   (ELF 64-bit LSB, statically linked, stripped), checks each SHA-256
   against `manifest.json` and the size budget; `embedded-checks.sh` runs
   `test_remote_host.py` against the extracted candidate's gz files when a
   container runtime exists; `codesign --verify --deep --strict` passes
   with the ELF resources (sealed as resources; write the fact in
   RELEASE_PACKAGING.md). RC14's published 0.3.0 package has already passed
   notarization with both ELF resources; its evidence is in `build/RC14/`.
   Future notarization uploads still need the user's release instruction.
3. Upgrade probe: a data folder on the fixture made by the previous
   build's musl runtime, attached by the new build with a task running:
   the old helper serves until the task ends, then the update happens and
   `hello.build` is the new one.
4. Docs: RELEASE_PACKAGING.md (zig on the release Mac, the files, the
   checks), NOON_HELP.md ("What you need" gains the host requirements;
   "Upgrading" says hosts update themselves), the worktable's Release scope
   gains a "Hosts" row (Linux x86_64 and aarch64 over SSH; macOS and
   Windows hosts not supported), the checklist's host rows complete, the
   Install row gains "first connection to a clean host".

**Checks.** `test_remote_host.py` upgrade case; `inspect.sh` on a local
Release build; `verify.sh fast`; Debug build. **Size.** M. **Probe:** can
the update ever stop a task (only `if_idle`, and the attach to the new
build happens only after the old one exited); does a half-updated host
(new build installed, old running) reconnect correctly after a drop; are
two builds really kept when the user runs two Noon versions in turn.

## Order

SH0 → SH1 and SH2 in parallel → SH3 → SH4 → SH5 → SH6 → SH7 → SH8. About a
week of executor days. SH0–SH2 touch no app code and can land while the
map's polish leftovers wait on the user.

## Done when

- `verify.sh fast` type-checks the Linux target; `verify.sh linux` and
  `verify.sh remote` pass (or their blockers are recorded with the
  sentence).
- Every case in SH6 passes against the fixture; the SH7 report meets its
  bars or records the misses with numbers.
- A host project in Play: added through the sheet with ssh's own prompts,
  a task with a real agent on it, Changes, Merge, Files, the Git panel and
  the map working, Noon quit and relaunched with the task still running
  (the user's hands-on; the checklist's "Hosts over SSH" rows).
- Help, ARCHITECTURE, PROTOCOL and RELEASE_PACKAGING describe it; the
  worktable's Release scope has its Hosts row; the deferred list no longer
  says "remote execution".

## Sources

Read on November 9, 2026. Official documentation and source first;
third-party write-ups are marked. Some official sites were unreachable
from the research session and were read from their GitHub sources.

- VS Code Remote-SSH documentation (microsoft/vscode-docs):
  https://raw.githubusercontent.com/microsoft/vscode-docs/main/docs/remote/ssh.md,
  https://raw.githubusercontent.com/microsoft/vscode-docs/main/docs/remote/troubleshooting.md,
  https://raw.githubusercontent.com/microsoft/vscode-docs/main/docs/remote/linux.md,
  https://raw.githubusercontent.com/microsoft/vscode-docs/main/docs/remote/faq.md,
  https://raw.githubusercontent.com/microsoft/vscode-docs/main/docs/setup/linux.md
  (inotify); release notes v1_37, v1_39, v1_47, v1_51, v1_68, v1_88, v1_93,
  v1_94 under `remote-release-notes/`.
- VS Code server and CLI source (microsoft/vscode): `cli/src/commands/args.rs`
  (`command-shell`, `--reconnection-grace-time`), `cli/src/tunnels/
  control_server.rs`, `code_server.rs`, `paths.rs`, `src/vs/server/node/
  serverLifetimeService.ts` (5-minute auto-shutdown), `remoteExtension
  Management.ts`, `src/vs/base/parts/ipc/common/ipc.net.ts` (grace times),
  `resources/server/bin/helpers/check-requirements-linux.sh`.
- VS Code issues: microsoft/vscode-remote-release #1195 (host-key
  prompt), #1525, #1722 (bootstrap), #2509 (fish/tcsh), #3096 (persistent
  session), #4427 (scp re-prompt), #4683/#8668/#9172 (changed key), #6326
  (five versions), #7503 (inotify), #8753, #9986, #10902 (exec-server
  logs); microsoft/vscode #203375 (glibc floor);
  https://github.com/microsoft/vscode/wiki/File-Watcher-Issues;
  https://github.com/microsoft/vscode-remote-release/wiki/Remote-SSH-Troubleshooting.
- Zed remote development: https://raw.githubusercontent.com/zed-industries/zed/main/docs/src/remote-development.md;
  source `crates/remote/src/transport/ssh.rs`, `crates/remote/src/
  remote_client.rs`, `crates/remote/src/proxy.rs`, `crates/remote_server/
  src/server.rs`, `crates/askpass/src/askpass.rs`, `crates/auto_update/src/
  auto_update.rs`, `crates/paths/src/paths.rs`, `script/bundle-linux`,
  `.github/workflows/release.yml`, `crates/fs/Cargo.toml`.
- JetBrains Gateway (read as search snippets; third-party where noted):
  https://www.jetbrains.com/help/idea/remote-development-overview.html,
  https://blog.jetbrains.com/blog/2021/12/03/dive-into-jetbrains-gateway/,
  https://www.jetbrains.com/help/rider/2025.1/Prerequisites.html,
  https://blog.jetbrains.com/idea/2025/01/updated-system-requirements-for-linux-gnu-c-library-glibc/,
  https://www.jetbrains.com/help/toolbox-app/remote-agent-timeout-machanism.html;
  ProxyJump unsupported: https://intellij-support.jetbrains.com/hc/en-us/community/posts/32281820786194/comments/33043600143634
  (support thread).
- OpenSSH manuals (openssh/openssh-portable): `ssh_config.5`
  (ControlMaster, ControlPath, ControlPersist, ServerAliveInterval,
  StrictHostKeyChecking, BatchMode, ForwardAgent), `ssh.1` (`-O`, `-T`,
  `-l`, `-A`), `mux.c` ("ControlPath too long"); `sun_path` 104 on macOS
  (apple-oss-distributions/xnu `bsd/sys/un.h`), 108 on Linux (man-pages
  `unix.7`).
- Rust: platform support (musl targets, tier 2 with host tools, static
  CRT by default): https://raw.githubusercontent.com/rust-lang/rust/master/src/doc/rustc/src/platform-support.md;
  cargo-zigbuild: https://raw.githubusercontent.com/rust-cross/cargo-zigbuild/main/README.md;
  cross: https://raw.githubusercontent.com/cross-rs/cross/main/README.md;
  ripgrep's jemalloc-on-musl: `crates/core/main.rs`; uv's allocator crate;
  mimalloc_rust README; min-sized-rust (third-party).
- Linux inotify: man-pages `inotify.7`, `inotify_add_watch.2`,
  `inotify_init.2`; kernel `fs/notify/inotify/inotify_user.c`; notify-rs
  `notify/src/inotify.rs` (`MaxFilesWatch`), `notify/src/lib.rs`.
- Claude Code: https://code.claude.com/docs/en/setup,
  https://code.claude.com/docs/en/permissions,
  https://code.claude.com/docs/en/security,
  https://code.claude.com/docs/en/hooks,
  https://code.claude.com/docs/en/tools-reference.
- Codex: https://github.com/openai/codex/blob/main/README.md,
  https://raw.githubusercontent.com/openai/codex/main/docs/install.md,
  https://raw.githubusercontent.com/openai/codex/main/codex-rs/linux-sandbox/README.md,
  release assets of rust-v0.167.0.
- macOS OpenSSH versions (third-party table):
  https://applech2.com/archives/20250513-openssh-9-9p2-on-macos-15-5-sequoia.html.
- Noon's own code and docs as cited in "What the code says"; the Linux
  type-check run on November 9 on a Linux x86_64 machine (`cargo check
  --locked --workspace --all-targets`, Rust 1.97: 7 errors in
  `background.rs` and `codegraph/index_main.rs`).
