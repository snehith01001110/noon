# Atlas worktable

The resume point: release scope, current state, what's next, what waits on
the user and the known limits. [AGENTS.md](../AGENTS.md) has the working
rules. Keep this file short: finished work goes in a commit message and, in
a line, under State; `git log` is the history. Every session loads this whole
file, so State keeps only the latest few entries: when you add one, remove the
oldest that are finished, after checking that their commits hold the detail and
moving anything still open to Next, Waiting on the user or Known limits. The
finished sprint and
ticket files and HISTORY.md (finished tickets with their checks and reviews
until November 9) were removed on November 20, 2026; they are in Git, as
`git show b53c49ae:docs/<name>.md` (AC_SPRINT, ACROSS_PROJECTS_SPRINT,
FOLDERS_SPEED_SPRINT, HISTORY, LAUNCH_SPRINT, MAP_ZOOM_SPRINT, SSH_SPRINT,
TERMINAL_SPRINT, TICKETS).

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. The launch user (the user's answer, November 14): a developer who already runs Claude Code or Codex in a terminal, fluent in Git, wanting several agents at once; the promise is seeing every agent. |
| Hardware / OS | Apple Silicon only; macOS 14 (Sonoma) or later from the next release (the user's decision, November 2; 0.1.0 and 0.1.1 need 27.0). Tested on 27.0.1; 14 and 15 are tested by the user on a second Mac before a release claims them. Future macOS versions are maintained as they ship, never claimed in advance. Intel is deferred. The public launch claims macOS 27 only (the user's decision, November 14). |
| Hosts | Linux x86_64/aarch64 over SSH in the next release; macOS and Windows hosts unsupported. Manual SSH/real-agent acceptance pending. |
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`, and new Claude Code releases with `scripts/check_claude_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. The user's decision, November 14: merged workspaces are also freed automatically, under PL13's added rules (on `main` since November 16; off until the user chooses the days). |
| Distribution | Signed, notarized direct download from noon-releases. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. The source is public at github.com/snehith01001110/noon (renamed from `atlas`, November 30). |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. Agents look at the UI through off-screen renders: the map's, and from PL0 the other screens' (the user's decision, November 14). The reference look is Zed and Ghostty. |
| Prompts and transcripts | Today Noon reads neither, so a task row shows no generated title or last message. The user's decision, November 14: Noon reads the title an agent gives its conversation (PL6), and the promise never to read prompts or transcripts is withdrawn from the docs and the site when PL6 lands; nothing else of them is read. |
| After a task | A local merge today. The user's decision, November 14: also a pushed branch with a readable name and its pull request opened in the browser (PL12). |
| Business | Free now, paid later (the user's decision, November 14). The site no longer says so: its buttons read "Download Public Beta" and the free/paid line is gone (the user's request, November 19). No accounts or billing before launch. Open source under Apache-2.0 since November 30 (the user's decision; [OPEN_SOURCE_SPRINT.md](OPEN_SOURCE_SPRINT.md)). Anything paid can only come from what isn't the code: signed builds, the Noon name, services. |
| Feedback | No analytics. Opt-in feedback and crash reports sent only on a click, a public issue tracker and a support address at thenoonlight.com (the user's decision, November 14; PL23). |

## State (December 22, 2026)

- **The side-panel dividers stay plain under the mouse** (the user's report,
  December 22; `2dd47a1b`): a drag lit them amber and a click left them lit.
  Now only keyboard focus does. Checks exit 0: `test_panes.sh`, Core
  `--filter PaneLayout`, `verify.sh static`, a private Debug build
  (`build/Divider/`). One fresh review: no blockers or majors. Sonnet 5.6
  (untagged).

- **The phone reliability sprint is under way**
  ([PHONE_RELIABILITY_SPRINT.md](PHONE_RELIABILITY_SPRINT.md); the user's
  word, December 22: "execute this sprint"). On `main`:
  - **PH16 and PH18, versions needn't match and the phone tells the truth**
    (`493650ec`, repairs `4c4c178f`, and the commit before this entry): the
    two apps name what they can do (`features`; the version stays 2, so each
    works with the other's 0.6.0); a terminal whose computer is away says so and
    comes back instead of "ended"; typing is confirmed, or said to be lost or
    unsure; a phone no longer paired stops dialling and offers Pair Again;
    Settings says why the gateway can't run. Rules: PHONE.md.
    - Checks exit 0: Core `--filter Phone` (113, 11 skipped),
      `test_phone_link.sh`, `--interruptions` (before the repairs),
      `test_phone_versions.sh` (new, in `verify.sh app`: 0.6.0's phone and
      gateway with today's Mac, and the reverse), `test_phone_terminal.sh`,
      noon-link's cargo test, clippy and fmt, Terminal's tests, `verify.sh
      static`, a private Debug build, the iPhone simulator build
      (`build/PH18/`).
    - One fresh review: four majors (a Mac's only phone, removed, dialled for
      ever; a size set too early never applied; typing answered late told as
      lost; an ended task on a slow computer without its history), repaired
      and confirmed, with its minors. Not checked: a real iPhone, a real 0.6.0
      app window. Opus 5.6 (untagged).
  - **PH17, a pairing is never lost** (`a6d38b7d`, repairs `e78c01e5`,
    `b732ded1`): the Mac never saves over a list of phones it couldn't read
    (it says so, tries again, and sets a damaged file aside); the phone tells
    "no pairing" from "can't read it now", changes its Keychain in place, and
    keeps the Mac it has until a new one accepts; a long home folder name
    pairs; why a phone is turned away travels as a code (0.6.0's words are
    still understood).
    - Checks exit 0: Core `--filter Phone` (102, 11 skipped),
      `test_phone_link.sh`, `--interruptions`, noon-link's cargo test, clippy
      and fmt, `verify.sh static`, a private Debug build, the iPhone simulator
      build (`build/PH17/`).
    - One fresh review: one major (a phone pairing again with the Mac that
      removed it was told it was still paired), repaired and confirmed, with
      its minors; the merge with PN1 was looked at too (one sentence
      added). Not checked: a real iPhone.
      Opus 5.6 (untagged).

- **Follow-ups cleared, six batches** (the user's word, December 22;
  `02896f5f`, `0cb2145e`, `ead9c763`, `b3e8c6c1`,
  `f10f0010`, repair `35c42d3a`; `3e2498fa`): items no other running task held; the rest stay in FOLLOW_UPS.md.
  - Runtime: a task's watcher ends its Git with the task; signals are handled
    before the login shell starts; an ending host runtime admits no other
    client; skills and a worktree's `commondir` never wait on a FIFO, and an
    unreadable `.git` marks the skills cut; automatic freeing keeps a
    workspace when the running processes can't be listed; titles drop hidden
    text; a waiting task's bad request is refused when it's made.
  - Maps: a source file that hangs its parser is noted and skipped, instead of
    stopping every project's code graph (ARCHITECTURE.md, `stuck-parses-v1`);
    a code graph that failed because Git was slow is asked for again.
  - App: an activity record of an unknown kind is left out, not the whole page;
    switching to an ended terminal can't evict it; resizing Settings no
    longer holds the map; Add Project over SSH passes on the "Project added"
    notice; an emoji's joiner stays in agents' notes.
  - Tools: `check_file_sizes.py` refuses a limit raised by hand; six tests
    prove more or no longer fail by chance.
  - Checks exit 0: cargo test (macOS; Linux in the container), clippy, fmt, 19
    affected runtime suites, `test_panes.sh`, `test_store_hosts.sh`,
    `test_store_idle.sh`, `test_architecture_map.sh`, the affected Core and
    Terminal tests, `verify.sh static`, a private Debug build
    (`build/FollowUps2/`). Six suite cases timed out at a load of 66 and
    passed on rerun, on this runtime and the old one; after the last merge of
    `main`, two more timed out in their set-up and passed on rerun. The
    fifth batch: cargo test, Core's tests, eight affected suites and a private
    Debug build; five code graph cases, before and after its change, hit the
    Git timeout under load and passed on rerun, which the sixth is for
    (cargo test, the four suites side by side, a private Debug build).
  - A fresh review of each: one major (the fifth's: seven of the map's parses
    weren't guarded), repaired and confirmed; minors to FOLLOW_UPS.md. Not
    checked: the live app, the fifth and sixth batches on Linux. Opus 5.6 (untagged).

- **The managed agents sprint is under way**
  ([MANAGED_AGENTS_SPRINT.md](MANAGED_AGENTS_SPRINT.md), its Status table; the
  user's word, December 22). Opus 5.6, high (the user's statement). On `main`:
  - **MG1, news reaches the main agent** (`9456d815`, `36c753ad`): Claude
    Code's hooks fire for subagents too, and a reviewer's read could take a
    landing its task then never heard. A subagent now gets only the notes on
    its own files. Checks exit 0: cargo test (`git_ops`' signal test failed
    once under load and passes alone), clippy, fmt, two cases of
    `test_outside_merge.py` (the new one fails without the change) and of
    `test_agent_facts.py`, `test_parallel_scenario.py`, `verify.sh static`, a
    private Debug build (`build/MG1/`). One fresh review: no blockers or
    majors. Not checked: a real Claude Code subagent.
  - **MG2–MG4, news on time and true** (`0d1a5101`…`3f83e7b9`; landed
    together, MG2's repair needs MG4's scan): a landing reaches the agent at
    its next finished tool call, whatever the tool (0.26 ms at p95). Git
    tracing outlives a test suite's thousands of Git fixtures. What a task took
    is read from its branch, traced or not, and a landing's news waits about
    two seconds while the branch has just moved. Checks exit 0: cargo test (806;
    `git_ops`' signal test fails beside other work and passes alone, 3 of 3),
    clippy, fmt, `test_outside_merge.py`'s nine affected cases (the new ones
    fail on the old build), `test_workspace_watch.py`, `test_git_activity.py`,
    `test_codex_activity.py`, two cases of `test_agent_facts.py`,
    `test_parallel_scenario.py` (one case timed out under load and passed
    alone), `verify.sh static`, a private Debug build (`build/MG2/`,
    `build/MG4/`). Two fresh reviews: two majors (an agent that had just
    merged `main` told that its copy was old; an idle test that checked
    nothing), repaired and confirmed. Not checked: a real agent, Linux, a
    reftable repository.
  - **MG5, said once, by name** (`57a765b9`, `791b2023`): a note names its
    file, a dependency is told once for each task and changed file, a renamed
    task is said to be the same one once, where there is room, and lists that
    are cut say how much is left. Checks exit 0: cargo test, clippy, fmt, two
    cases of `test_agent_facts.py`, five of `test_parallel_scenario.py`, two of
    `test_task_copies.py`, `test_mcp.py`, `verify.sh static`, a private Debug
    build (`build/MG5/`); the installed Codex and Claude Code give
    their models the new note (`check_codex_hooks_installed.py`, all passed on
    a rerun after one wait ran out under load;
    `check_claude_hooks_installed.py`, all but its folder-trust check, PL4:
    FOLLOW_UPS.md). One fresh review: two majors (a rename could cut a
    forecast for good; a task and its copy read as renamed at every note),
    repaired and confirmed. Not checked: a real agent.
  - **MG6, a warning before a script edits a contested file** (`863bf79b`, repairs
    `ed3f9358`, `a7fac12d`): before a shell command that can write runs, its agent
    hears which files it names another running task changed. Its gate, December
    21's five agents replayed: 1.0 to 1.6 times the notes (at most 2 allowed), and
    contested writes nobody was warned of fall from 8 to 3. Checks exit 0:
    cargo test, clippy, fmt, two cases of `test_agent_facts.py`,
    `test_parallel_scenario.py`, `test_codex_activity.py`, `test_mcp.py`,
    `verify.sh static`, a private Debug build (`build/MG6s/`, `build/MG6m/`,
    `build/MG6f/`). One fresh review: majors in three rounds (commands that only
    read taken as writes, and contrived commands that took too long to read),
    repaired and confirmed. Not checked: a real agent.

- **Notifications for Noon for iPhone: PN1 passed, not live yet** (the user's
  request and answers, December 21: "both", through their server; `708b7897`,
  repairs `d3dbe06a`, `31f2aa1e`): alerts when an agent finishes, needs you or
  hits an error, and a live card on the Lock Screen and in the Dynamic Island,
  while the app is closed; off until turned on in the app. The Mac seals the
  words with the phone's key; `noon-push` (`noon-phone/push`, `deploy/push/`)
  holds Apple's push key and can't read them. Rules: PHONE.md, "Notifications".
  - Checks exit 0: Core `--filter Phone`, `test_phone_link.sh`, noon-push's
    tests and clippy, its Linux build, swift test Terminal, `verify.sh static`,
    a private Debug build, the iPhone simulator and unsigned device Release
    builds, renders of the card and Settings (`build/PN1/`).
  - One fresh review: eight majors (among them: silent after pairing again, a
    card that never ended, an old alert over a newer one, task names shown
    against the Mac's setting, privacy words that weren't exact), then one in
    the repair (a card nothing updates with an older Mac), repaired and
    confirmed. Not checked: a real delivery or a tap (no Apple key yet), a
    signed build with the new capability. Opus 5.6 (untagged).

- **A runtime that exits early leaves no login shell stuck** (the user's
  word, December 21, the FOLLOW_UPS ticket; `9083262e`, `3df14560`): the
  shell read at start ends whenever the runtime stops serving, gets none of
  Terminal's variables, and gets through its exit hooks when the runtime is
  killed outright. The `atlas-g07-real` fixture ends the Git it left behind
  each run (18 other suites that block a Git read leave none). It reaches
  the app and hosts with the next release.
  - Checks exit 0: two new tests (5 of 5 cases fail on the old runtime; 10
    of 10 runs pass), cargo test (795 + 76), clippy, fmt, twelve affected
    suites, `test_inspection_coordinator.sh`; on Linux clippy,
    `test_listen.py`, `test_host_remove_data.py` and a probe of the four
    exits with bash; `verify.sh static`; a private Debug build
    (`build/LoginShell/`). Two timing tests failed once under load and
    passed on rerun (FOLLOW_UPS.md).
  - One fresh review: no blockers or majors; one minor taken, one to
    FOLLOW_UPS.md. Not checked: fish. Opus 5.6 (untagged).

- **The iPhone's terminal scrolls and its keyboard hides** (the user's
  report, December 21; `b412309f`, repair `9e8943f0`): a drag or flick goes to
  an agent that draws the whole screen (Claude Code's full-screen mode) as the
  Mac sends a trackpad's (`PhoneTerminalView`); elsewhere output after a flick
  no longer pulls the screen back. The key bar's keyboard key hides the
  keyboard (it showed a function-key pad). The Mac's relay joins scroll input
  that waits into one request, never typing.
  - Checks exit 0: `test_phone_terminal.sh` (new, in `verify.sh app`: 14
    checks of the real view in a simulator process), `test_phone_link.sh`,
    Core `--filter Phone` (70, 10 skipped), Terminal (64),
    `check_swiftterm_vendor.py`, `verify.sh static`, the iPhone simulator and
    device builds, a private Debug build (`build/PhoneScroll/`).
  - One fresh review: one major (on a far host a flick stood seconds ahead
    of the next key), repaired and confirmed. Not checked: a real iPhone.
    Opus 5.6 (untagged).

- **A pull request merged on GitHub shows by itself** (the user's report and
  word, December 21: a merged task still listed changes and offered Merge…;
  `a9f97716`, repairs `fbcb3939`): while a pushed task isn't in its project's
  upstream, the runtime fetches that one remote-tracking branch after an
  agent's turn ends and every five minutes (longer after failures), never
  prompting, giving way to the user's own operation; `git config
  noon.autoFetch false` turns it off. Changes drops Merge… for work already
  there. This replaces OG8's "no fetch".
  - Checks exit 0: `test_upstream_fetch.py` (8, new, in the runtime tier),
    `test_repository.py`, `test_branch_push.py`, `test_outside_merge.py`,
    `test_git_activity.py`, `test_workspace_commit.py`,
    `test_inspection_shutdown.py`, cargo test, clippy, fmt, Core
    ProtocolTests, `test_task_rows.sh`, `verify.sh static`, a private Debug
    build (`build/UpstreamFetch/`). `git_ops`'
    `stopping_escalates_from_interrupt_to_terminate_to_kill` failed in four
    full runs on a loaded Mac (once with a merge lock test) and passes alone.
  - One fresh review: two majors (a branch deleted right after its merge was
    missed; a fetch a minute, without end after a squash), repaired and
    confirmed; its minors taken. Not checked: a real GitHub remote, an SSH
    key that asks for approval. Opus 5.6 (untagged).

- **A task open on the Mac and the iPhone fits both screens: PH15 passed**
  (the user's report, December 21; `8f0d1313`, repairs `bc025366`): the Mac's
  terminal looked cut off while the phone had the task open. Now the device
  used last sets the terminal's size (opening the task, typing, or a button),
  and the other one draws that screen whole, scaled to fit, saying whose size
  it is. Rules: PHONE.md, "The terminal's size" (`TerminalSizeBook`).
  - Checks exit 0: swift test Terminal (64), Core `--filter Phone` (69, 10
    skipped), NoonPhoneKit, `test_phone_link.sh` (also `--interruptions`),
    `test_store_idle.sh`, `verify.sh static`, a private Debug build, the
    iPhone simulator build, an off-screen render of the Mac's view
    (`build/PH15/`).
  - One fresh review: three majors (the Mac stuck at the phone's grid after
    opening the task, or after its window was hidden; choosing a row didn't
    take the size), repaired and confirmed. Not checked: a real iPhone.
    Opus 5.6 (untagged).

- **Noon for iPhone on TestFlight: PH14's app side is on `main`** (the
  user's word, December 21; `dc4886ff`…`313ff87e`;
  [TESTFLIGHT.md](TESTFLIGHT.md)): a Licenses screen, a Privacy link
  (thenoonlight.com/privacy/, live), the privacy manifest, and corrected
  notices for both apps (only linked crates, and Rust's standard library; a
  release stops on stale ones). A program in the phone's terminal can't write
  its clipboard. 0.1.0 build 1 was uploaded from `313ff87e` on the user's
  yes; the next upload needs a higher build number and a new yes.
  - Checks exit 0: the signed iOS Release archive, `verify.sh static`
    (`build/PH14/` of the main checkout). One fresh review: five majors,
    repaired and confirmed. Not checked: a real iPhone. Opus 5.6 (untagged).

- **Noon for iPhone from anywhere: PH13 passed; PH6–PH13 done** (December
  18; `9b101606`, repairs `a72aa280`): `scripts/test_phone_link.sh
  --interruptions` (in `verify.sh app`, about two minutes) runs what
  interrupts the path through the real gateway: two phones on one task
  hold its size until both leave; a frozen phone is let go past the silence
  limit (its hold given back, a pinging one kept); a relay restart under a
  relay-only phone (it says it can't reach the relay, both ends come back);
  a gateway restart (back with its key alone, not paired again); a phone
  moving from the relay to a direct path on one connection; a relay-only
  phone working; a frozen Mac let go and found again. For them
  `local_relay` restarts a relay on its port and certificate, the probe
  pings, NoonClient takes a silence limit and relay-only, and the Mac's
  30 s rule moved into Core (`PhoneRelay.letGoIfQuiet`, unchanged).
  - Checks exit 0: `--interruptions` four times (Core 2, NoonPhoneKit 5),
    the plain `test_phone_link.sh` (NoonPhoneKit 14), cargo test, clippy,
    fmt, swift test `--filter Phone` (67, 10 skipped), `verify.sh static`,
    a private Debug build, the iPhone simulator build (`build/PH13/`).
  - One fresh review: one major (the quiet-phone test counted from the
    stop, not the phone's last byte: it failed with a 600 ms pause), and a
    re-pairing check that couldn't fail, repaired and confirmed. Not
    checked: a direct path lost mid-session (needs a firewall rule, root;
    the checklist's Wi-Fi to cellular row). Opus 5.5 (untagged).

- **Noon for iPhone from anywhere: PH12 passed** (December 18; `da6c1019`,
  repairs `0fc2298e`): staying reachable. Settings → iPhone → Reaching this
  Mac reads "Reachable from anywhere through <relay>" or "Not reachable
  from other networks: <relay> can't be reached", and offers "Keep this Mac
  awake while it's plugged in" (on by default: an idle-sleep assertion on
  power while a phone is paired; the lid and Sleep still sleep the Mac).
  The Mac says `bye` before it sleeps and as Noon quits, and `back` when it
  wakes with a phone still connected. The phone tells apart no network,
  the Mac asleep or Noon closed (with the time), the relay unreachable
  (new `noon_link_relay_connected`) and the Mac not answering, and keeps
  those words while it retries. A closing phone connection keeps itself
  until its last words are written (it was freed with its socket open).
  - Checks exit 0: cargo test (7 unit, 6 FFI, 18 gateway), clippy, fmt;
    swift test `--filter Phone` (65, 8 skipped); `test_phone_link.sh`
    (NoonPhoneKit 14); `verify.sh static`; a private Debug build; the
    iPhone simulator build; renders `settings-iphone`,
    `settings-iphone-unreachable` (`build/PH12/`). A gateway exit test
    failed once under load (5 s; the gateway exits in 0.19 s) and passed
    in two full reruns.
  - One fresh review: one major (a sleep the link survived was still given
    as the reason hours later), repaired with `back` and confirmed, with
    five smaller points taken; the rest to FOLLOW_UPS.md. Not checked: a
    real iPhone, real sleep, Airplane Mode (the checklist). Opus 5.5
    (untagged).

- **Noon for iPhone from anywhere: PH11 passed** (December 18; `37023a80`,
  repairs `61a0299f`): `deploy/relay/` is everything to run your own relay
  (iroh-relay 1.7.0): `relay.toml` (Let's Encrypt, a per-client limit, only
  clients with your token, no metrics), a sandboxed systemd unit, a
  Containerfile (unprivileged, the binary alone may bind 80 and 443),
  `start-relay.sh` (refuses an unreadable config, which iroh-relay would
  replace with an open relay, and a missing or placeholder token),
  `check-relay.sh` and a README. A relay that wants a token is
  `https://<name>/?token=<token>` in Settings, the code and `relay`;
  noon-link's `Relay` sends it as a bearer token, and Noon hands it to the
  gateway in `NOON_RELAY_TOKEN`, not its arguments.
  - Checks exit 0: `scripts/test_relay_kit.sh` (new, in `verify.sh fast`:
    the shipped config with the real iroh-relay, also under macOS's
    LibreSSL); the image built and run with Apple's container (healthy,
    uid 65532 with only `cap_net_bind_service`, the token gate, refusals);
    cargo test (7 unit, 5 FFI, 17 gateway), clippy, fmt; swift test
    `--filter Phone` (59, 8 skipped); `test_phone_link.sh`; `verify.sh
    static`; a private Debug build; renders (`build/PH11/`).
  - One fresh review: four majors (a token change order that stranded
    phones, Podman steps that failed or fell back to an open relay, the
    kit check under LibreSSL, limits iroh-relay ignores), repaired and
    confirmed; minors to FOLLOW_UPS.md. Opus 5.5 (untagged).

- **Noon for iPhone from anywhere: PH10 passed** (December 18; `259ca654`,
  repairs `c278d563`, `41cc6777`): the Mac's SSH side is gone
  (PhoneAuthorizedKeys, SSH-era phones in PhoneBridge and the book, `rekey`
  and `rekeyed`, version 2 codes); Settings → iPhone no longer mentions SSH.
  At start Noon removes the `noon-iphone:` lines an older build wrote in
  `~/.ssh/authorized_keys` for its own data folder (`PhoneSSHCleanup`: a
  line must have Noon's form, tag and that folder's socket; every other
  line kept byte for byte, written to a file beside it and renamed, a link
  stays a link; nothing written when nothing matches).
  - Checks exit 0: swift test `--filter Phone` (58, 8 skipped; 5 new
    cleanup tests), `scripts/test_phone_link.sh`, `verify.sh static`, a
    private Debug build, renders `settings-iphone`, `iphone-relay`
    (`build/PH10/`).
  - One fresh review: one major (Help's privacy text called the relay a
    fallback; both ends stay connected to it, so it sees both IP addresses,
    device keys and connection times), repaired and confirmed, with its two
    wording points; SECURITY.md's scope names the gateway. Opus 5.5
    (untagged).

- **Noon for iPhone from anywhere: PH9 passed** (December 18; `df4b4269`,
  repair `c1acc5b0`): the iPhone app reaches the Mac over iroh from any
  network, with nothing else installed on either device. It scans a version 3
  code, presents the secret until the Mac accepts it, then dials with its own
  key (Keychain, this device only), directly or through the Mac's relay;
  follows a relay change (kept before it's answered); shows the Mac's words
  when turned away (new `noon_link_close_reason`) or "Can't reach <Mac>". A
  version 2 code says it's from an older Noon. The phone's SSH is gone
  (SSHLink, swift-nio-ssh, `test_phone_ssh.sh`); the Mac's since PH10.
  **Build the app after `scripts/build-noon-link-xcframework.sh`**
  (the framework isn't in Git). The gateway now lets a phone it allows in
  with its spent code (cut off before it kept "paired"). Release app 15 MB.
  - Checks exit 0: `scripts/test_phone_link.sh` (Mac pairing 3, probe 5 and
    kit 8 through the real gateway and two local relays); cargo test (16
    gateway, 5 FFI), clippy (also portmapper), fmt; swift test `--filter
    Phone` (60, 8 skipped); the iPhone simulator, device and Release builds;
    `verify.sh static`; notices; a private Debug build; by hand through n0's
    public relay, the probe paired then came back with its key
    (`build/PH9/`).
  - One fresh review: one major (ARCHITECTURE.md described the SSH path),
    repaired and confirmed; a route read racing close() guarded.
  - Not checked: a real iPhone. Opus 5.5 (untagged).

- **Noon for iPhone from anywhere: PH8 passed** (December 18; `8d6de29d`,
  repairs `3bd6761e`, `af4b3abd`): the Mac pairs over iroh. Settings →
  iPhone needs no Remote Login. Pair iPhone… settles the relay (yours, the
  pinned one while a phone depends on it, else the nearest default measured
  by the gateway's `--pick-relay`), starts the gateway and shows a version 3
  code (endpoint, relay, addresses, a one-time secret, no key). A Relay row
  with Change… shows whether the Mac reaches it; a change keeps only the
  phones that confirm it (`relay_heard`), the rest pair again. Core's
  `PhoneLinkController` and `PhoneLinkBook` hold this; PhoneBridge serves
  the sockets.
  - Checks exit 0: `scripts/test_phone_link.sh` (new, in `verify.sh fast`:
    the real gateway, two local relays and a phone stand-in; pair, reconnect,
    spent code, restart, relay change, removal); cargo test (16 gateway),
    clippy, fmt; swift test `--filter Phone` (60, 8 skipped); NoonPhoneKit;
    the iPhone simulator build; `verify.sh static`; notices; a private Debug
    build; renders `settings-iphone`, `iphone-relay`, `iphone-preparing`,
    `iphone-pair`, `iphone-paired` (`build/PH8/`).
  - One fresh review: four majors, each repaired and confirmed:
    - a relay change could stop halfway (choice saved, relay not pinned);
    - a code could carry no relay, and "can't be reached" never cleared;
    - a phone told of a new relay but suspended was stranded;
    - words false until PH9 (one advised removing a working phone).
    Smaller points: two taken, the rest in FOLLOW_UPS.md.
  - Opus 5.5 (untagged).

- **Noon for iPhone from anywhere: PH7 passed** (December 18; `844aca22`,
  repairs `a49972d1`, `af2a7890`, `cafd67e4`): `noon-phone-gateway`, the
  Mac's side over iroh, is built and embedded beside `atlas-runtime`
  (signed, hardened runtime), and Core's `PhoneGateway` runs it. Nothing
  the user sees changes until PhoneBridge adopts it (PH8). Its protocol is
  in PHONE.md, "The gateway".
  - It holds the Mac's key (0600, written whole and linked into place), lets
    in only the allowed phones or one with an open pairing's secret (spent
    once, 15 minutes at most, on a clock that counts sleep), and joins each
    to its phone's socket. It exits when Noon does, SIGKILL included.
  - Checks exit 0: cargo test, debug and release (4 unit, 5 FFI, 14 gateway
    tests against the real binary and a local relay), clippy, fmt; swift
    test `--filter Phone` (39, 5 SSH skipped), `generate-notices --check`,
    `verify.sh static`, a private Debug build (`build/PH7/`). The release
    gateway is 6.8 MB.
  - One fresh review: four majors, each repaired and confirmed:
    - the app's last words before closing were lost 3 times in 10;
    - a used pairing came back after a gateway restart;
    - strangers could take the gateway from 23 MB to 316 MB while a
      pairing was open (now 24 MB);
    - the gateway's 247 crates had no license notices (293 components
      added to THIRD_PARTY_NOTICES.md).
    Its four smaller points were taken and confirmed.
  - Opus 5.5 (untagged).

- **Noon for iPhone from anywhere: PH6 passed** (the user's request,
  December 18: no Tailscale, nothing else to install;
  [PHONE_ANYWHERE_SPRINT.md](PHONE_ANYWHERE_SPRINT.md); `b05ee0d0`, repairs
  `278a9423`, `54ca4ab9`). `noon-phone/link` is a crate over iroh 1.7.0
  with a blocking C API for the phone.
  - Bars: a cold connect through a relay takes 8–17 ms locally and
    223–238 ms through n0's relay; the relay adds under 0.1 ms an echo; the
    iOS app grows 9.1 MB and the gateway is 5.3 MB. An iOS simulator
    process dialled a Mac process by key (`scripts/ios_probe.sh`).
  - Findings:
    - the Mac pins exactly one relay (iroh otherwise moves its home relay
      on its own);
    - the nearest relay matters (an echo took 54 ms through US West, 336 ms
      through Europe);
    - `strip = true` breaks proc macros when cross-building.
  - Checks exit 0: 5 FFI tests (debug and release), clippy, fmt,
    `verify.sh static`; `verify.sh fast` now runs the crate's tests.
  - One fresh review: two majors (the moving home relay; the probe's
    cleanup), then one in the repair's doc (a pairing re-pinning the
    relay), each repaired and confirmed.
  - Opus 5.5 (untagged). Evidence: `build/PH6/`.

- **Published: Noon 0.6.0 / build 11 / RC26** (December 21, frozen
  `a18ac579`; the user's word: "ok new release please", 0.6.0 build 11,
  n0's public relays for now, the iPhone in the release notes only):
  everything on `main` since 0.5.1, led by Noon for iPhone's Mac side,
  EM1, the hook limit and Sparkle 2.9.6. Gates exit 0: the candidate
  (upgrade probe from 20 older runtimes), the full regression (3,818 s),
  the Linux tier (46 suites, 371 s), the realistic soak (worst-task p95
  4.66 s; load flagged inconclusive as before), notarization, the signed
  appcast; the latest `noon-releases` v0.6.0, downloaded back and verified;
  ZIP SHA-256
  `ed544f2247147762da6949fa7661a9694ba439a45d9b40dfabaefb49e6f3d092`; site
  `3a23850` (live checked), tap `1a75fef` (`build/RC26/gates.txt`). As
  before, no gate opens the app: its first launch is the user's.
  - RC23, RC24 and RC25 weren't shipped: a store forward (`08b19e6d`), a
    test stand-in's reply (`2929fb97`), a test's time bound (`a3f301ab`) and
    a test runtime cache shared by macOS and Linux (`e38f11e5`,
    `c896cdf7`).
  - Release runs unset `TERM_PROGRAM`, `TERM_PROGRAM_VERSION` and
    `TERM_SESSION_ID`, use `caffeinate -i` and `ATLAS_SUITE_JOBS=4`, and
    need the Mac on power with the lid open. A new Sparkle version's
    `generate_appcast` waits for the user in a keychain prompt.

- **An agent's hook always ends in time** (the user's report and word,
  December 21: Claude Code on a host showed "UserPromptSubmit hook … timed
  out after 2s"; for 0.6.0; `545ace58`, `84f270a6`): the hook's 0.5 s limit
  was only looked at between its reads, so one stalled read of Noon's data
  (a slow disk or home folder on the host; which, isn't known) held it. The
  work of `claude-event` and `codex-event` now runs in a forked child
  (`hook_limit.rs`); what the agent waits for ends 0.5 s after the events
  are sent, 1.5 s in all, silently, and the next hook tells what wasn't
  told. Measured: a stalled look ends at 0.51 s, a stall before the events
  at 1.51 s; an ordinary hook takes 5.6 ms (was 4.1). It reaches a host
  once its helper updates.
  - Checks exit 0: cargo test (795; `git_ops`' signal test failed once
    beside a build and passed alone and in the full rerun), clippy, fmt,
    seven affected suites and `test_activity_places.py`, on Linux (the
    `noon-linux` container) clippy and `test_agent_facts.py` (8, the new
    stall test included), a private Debug build (`build/HookLimit/`).
  - One fresh review: no blockers or majors; two of its minors taken, two
    to FOLLOW_UPS.md. Not checked: a real stalled disk, a real Codex run.
    Opus 5.6 (untagged).

- **Noon for iPhone** (PH1–PH5, the user's request and answers, December 17;
  [PHONE.md](PHONE.md); `fb93c402`, docs `992b3217`, repairs `65ea51a6`,
  `2e453c5c`): an iPhone app (`noon-phone/`, renamed from `Phone/` on the user's word in
  `5f43d4da`; `dev.thenoonlight.noon`, built from
  source, not distributed) lists the Agents list's tasks live, opens one's
  terminal live and types to its agent. It reached the Mac over SSH (Remote
  Login; Tailscale away from home; iroh since PH9): each paired phone's key is restricted to
  `nc -U` into its own socket in the data folder, which the app serves and
  relays to the runtime; no port, runtime unchanged. Pairing: Settings →
  iPhone → QR code; the code's key works once (the phone swaps in its own).
  While the phone has a task open the PTY takes its size (tmux-style hold).
  Checks exit 0: Core phone tests (28), `test_phone_ssh.sh` (a private sshd:
  Core 5, kit 6), the Terminal hold test, `verify.sh static`, a private Debug
  build, the iOS simulator and device builds, renders. Two fresh reviews:
  first five majors and one borderline (silent re-pairing by link, a reusable
  QR key, no dead-phone detection, Debug builds adopting the app's phones,
  shell-dependent forced command, fd lifetime), repaired; the second found a
  blocker in the repair (a rekeyed key could add an unrestricted line),
  repaired and confirmed by a third. Not checked: the real phone, real Remote
  Login pairing, Tailscale. Waiting on the user's word: install on the
  phone, a Mac release, the site and noon-releases mentions, and third-party
  notices before any distribution. Opus 5.5 (untagged).

- **A task's added files are on the whole map** (EM1, the user's request,
  December 1; `070c6e3f`, repair `3b472149`): Tempo began as an empty
  repository and its map stayed a blank box through a task's 100 commits
  (the map is the project folder's files; the agent pushed straight to
  `origin/main`; the folder was pulled on the user's word). Now the listed
  tasks' added files (from `project.map.live`) are tiles after the base's
  own, each in the frame of its path's owner by the publication's rule,
  outlined in the agent's colour ("Added by …", opened from that task's
  workspace); the map is laid out again only when that list changes. An
  empty project folder says so in the map's line with how many files its
  tasks added. Checks exit 0: Core `swift test` (727, two new),
  `test_architecture_map.sh`, `measure_tile_render.sh`, `render_map.sh
  --check --agents 6` on the atlas fixture, `verify.sh static`, a private
  Debug build (`build/EM1/`). `render_map --check` on the new `empty-base`
  fixture fails two gates that aren't EM1's (`rule6`: a 32-file map at the
  200 % fit cap, failed without tasks too; `mz5_strokes`: CO4b's shared
  border under 12 pt). One fresh review: one major (an added tile opened
  the project folder's missing path), repaired and confirmed. Not checked:
  the live app; relayout cost on a very large project. Opus 5.5
  (untagged).
- **Noon is open source** (OP0–OP8, November 30; the user's request and
  answers; [OPEN_SOURCE_SPRINT.md](OPEN_SOURCE_SPRINT.md); `50c101a2`,
  `42c0d20e`, repair `99cf2274`, `280b7fa9`):
  - **Public:** the repository is at github.com/snehith01001110/noon,
    renamed from `atlas`. The old URL redirects, and `origin` points to the
    new one. It is under Apache-2.0, with its full history.
  - **The app's terms:** About and the Terms in Help and the guide say
    Apache-2.0.
  - **New documents:** README for outside readers, CONTRIBUTING, SECURITY,
    CODE_OF_CONDUCT, a pull request template, and an issue config that
    sends issues to noon-releases.
  - **AGENTS.md:** it says which rules bind contributors, and that a
    contributor's work is untrusted (read, never run here).
  - **GitHub:**
    - private vulnerability reporting, secret scanning, push protection and
      Dependabot alerts are on;
    - every outside contributor's workflow run waits for approval;
    - two merged leftover branches are deleted;
    - two alerts for Excalidraw's public key in a fixture are dismissed as
      used in tests.
  - **Outside this repository:** noon-releases (`e54e1f0`: LICENSE, NOTICE,
    README) and the site (`4680cb1`, `b2b16ab`, checked live): the FAQ
    says yes, the footers link Source and License, and so do the home
    page's and blog's headers. Under the download button: "Free and open
    source under Apache-2.0 · Source on GitHub" (the user's request).

  Checks:
  - a scan of every blob in history (10,441): no secret and no Sparkle key
    (`build/OP0/`);
  - a clean clone with no exclude file: `cargo fetch --locked`,
    `verify.sh fast` (795 + 76 tests), a Debug build, and a build with its
    own bundle identifier, each exit 0 (`build/OP4/`);
  - `verify.sh static`, and every changed Markdown link;
  - an anonymous clone and the logged-out pages;
  - the hosted Fast gate on the public repository passed (run
    46600467194, 8.5 min).

  One fresh review found four majors, each repaired and confirmed:
  - test-data advice that would have opened an installed Noon's data;
  - a fork's updater;
  - a logo claim the license didn't make;
  - contributors' code reaching the user's credentials.

  The logo question went to the user: Apache-2.0 like the rest. Opus 5.5
  (untagged; session metadata).
- **A task's terminal on a host no longer waits for Stop's process looks**
  (ST10, `fdb9eaab`, repair `3c3c56ed`; the user's report: the whole
  terminal slow on a large shared host, "faster a few releases ago"):
  since 0.4.1 each supervisor looked at the process tree on the loop that
  carries its terminal; the looks now run on a thread of their own, on
  Linux read the boot time once (not `/proc/stat` per process) and search
  only the account's own processes (root: all, as before); Stop ends what
  it ended before. Reaches a host only in a release, and then as ST2 says
  (the helper updates when the host is idle). Checks exit 0 on macOS and
  Linux (the `noon-linux` container): `stop_tree` (9, three new), cargo
  test (795 / 796), clippy, fmt, `test_stop_tree.py`,
  `test_terminal_busy.py`, `test_terminal_shutdown.py`; `test_terminals.py`
  on macOS; `verify.sh static`; a private Debug build (`build/ST10/`).
  One fresh review: one major (a look in flight at Stop recorded what
  started after it), repaired and confirmed; its minors taken. Not
  measured: the user's own host. Opus 5.5 high (the sprint's tag).
- **Typing over SSH is still slow on 0.5.0** (the user's report, November
  23: "unusable"); reviewed and planned, nothing built:
  [SSH_TYPING_SPRINT.md](SSH_TYPING_SPRINT.md) (ST0–ST11). Not reproduced
  (this Mac's Noon has no hosts). Most likely: the host still runs the
  pre-0.5.0 helper, which updates only when no task runs there (an agent
  idle at its prompt counts) and none of Noon's terminals is open. Also
  found: one stream for everything, a page of output a round trip, no
  lanes for Noon's own terminals, disk work around a key on the host; the
  92 ms figure came from a local relay, one key at a time. Ruled out by a
  probe: Nagle on the Mac (`TCP_NODELAY` is set), `ssh`'s traffic class.
  The container fixture can't shape real traffic (no `netem`); its relay
  can model delay, bandwidth and stalls. Later the same day the user
  added that resizing, resuming and scrolling are slow too and that "it
  was faster a few releases ago": since 0.4.1 each supervisor on Linux
  looks at the process tree on the loop that carries its terminal's bytes
  (PL22; every 5 s every process on the machine, `/proc/stat` read again
  for each), cheap in the fixture, unknown on the user's host (ST10); and
  a resumed or newly opened terminal fetches its whole history, about
  1.4 MB, before the agent's new screen (ST11). Fable 5.2 high (session
  metadata).
- **Settings' code font size follows ⌘+ and ⌘−** (PL21's review, November
  23, `7eb8357f`): with Settings open, the stepper showed the old size and
  its next click set the size from it; it now follows the store. Checks
  exit 0: a private Debug build, `render_screens.sh --only
  settings-appearance`, `verify.sh static` (`build/SettingsSize/`). Not
  checked: the live behaviour (yours from Play). One fresh review: no
  blockers or majors; a comment minor taken. Opus 5.5 (untagged).
- **Claude Code options that leave Noon are refused; cleaner titles**
  (November 23, `4d828196`, `650a6b30`, `aa3e3801`): a task's options
  can't resume another session or run the agent outside Noon's terminal
  and workspace: `-pc`-style clusters, `-w`/`--worktree`, `--from-pr`,
  `--teleport`, `--fork-session`, `--tmux`, `--bg`, `--cloud`,
  `--environment`, `--remote-control` (checked against Claude Code
  2.1.330; at start only, so stored tasks still resume). Titles and names
  also drop the remaining invisible characters (U+061C, U+180E, U+2060–64,
  Hangul fillers…), emoji kept. Two stale docs fixed (ISO.md's pin,
  `NOTES_ENV`). Checks exit 0: cargo test (792; the `listen::` socket test
  failed once and passed rerun, recorded as flaky), clippy, fmt,
  `test_agent_options.py`, `test_integration.py`,
  `test_workspace_cleanup_finish.py`, `verify.sh static`, a private Debug
  build (`build/SmallFixes/`). One fresh review: one major (pre-existing:
  the options above), repaired over two rounds and confirmed; minors to
  FOLLOW_UPS.md. Opus 5.5 (untagged).
- **Four review leftovers cleared** (November 23, `c6154dbf`, `61a034a9`):
  empty exception keys on a synchronized Xcode folder (as Xcode writes on
  re-save) no longer drop Noon's own `atlas → atlas-runtime` launch link;
  Changes' dead File-preview views and setter are gone (the coordinator's
  File-mode reads stay, FOLLOW_UPS.md); the map's agent-lines setting is
  read in its own modifier, so a window move or resize no longer re-runs
  the map canvas; `verify.sh` names ARCHITECTURE.md. Checks exit 0: cargo
  test `launch::` (14), clippy, fmt, `test_commit_controls.sh`,
  `test_file_viewer.sh`, `test_inspection_coordinator.sh`, `verify.sh
  static`, a private Debug build (`build/FollowUps/`). One fresh review:
  no blockers or majors; minors to FOLLOW_UPS.md. Opus 5.5 (untagged).
- **A task merged on GitHub reads as merged there** (OG8, the user's
  report, November 23; `db10921b`, `e4c8af28`, `c8bff458`):
  `session.changes` also reports `target_upstream`, the project branch's
  upstream read from the remote-tracking ref on disk (no fetch, no
  network): its name, how far `main` is behind it, whether the task's HEAD
  and work of its own (its branch's reflog, OG1's rule) are in it;
  additive. A task ahead of `main` whose own work is in it reads "In
  origin/main" on its row instead of the figures (tooltip and VoiceOver:
  "Merged into origin/main. main is 21 commits behind it; pull main to
  bring it in."); with uncommitted files the figures stay, with the note;
  Changes says the same and offers the Repository pane's Pull. After the
  pull, OG1 records the landing (a test proves it). Checks exit 0: 8 Rust
  cases on a repository with a bare origin, an OG1 case, cargo test (791),
  clippy, `test_task_rows.sh`, Core ProtocolTests, `verify.sh static`, a
  private Debug build, `render_screens.sh --only agents-upstream`
  (`build/OG8/`). One fresh review: one major (a task that only caught up
  with `origin/main` read as merged), repaired and confirmed; its minor
  taken. Opus 5.5 high (untagged).
- **The suggested merge order is gone from the app** (the user's request,
  November 22, `e67a5955`): not under the Agents list's running tasks,
  above the Repository pane's branches or in a task's "Where its changes
  meet". The runtime still computes it (CO7) and the agents' facts still
  give a task its place in it. Checks exit 0: `test_task_rows.sh`,
  `test_repository_pane.sh`, `verify.sh static`, a private Debug build
  (`build/NoMergeOrder/`). One fresh review: no blockers or majors. Opus
  5.5 (untagged).
- **Noon has no menu bar icon** (the user's request, November 22:
  "unnecessary"; `0eb751a8`, `a9ca4ddd`): the `MenuBarExtra` and its menu
  are gone (each item is in the main menus). Closing the window still
  leaves Noon running; the Dock icon reopens it through the window scene's
  own action (a minimized one is restored), as does Window → Noon. Checks
  exit 0: a private Debug build, `verify.sh static` (`build/MenuBarRemoved/`).
  One fresh review: no blockers or majors; its two optional points taken
  and confirmed. Opus 5.5 (untagged).
- **Closing the last terminal hides the panel, with no "No such
  terminal" alert** (the user's report, November 22, `82e35fac`): a
  terminal list asked before × and answered after it brought the closed
  terminal back as the active tab, whose output poll failed. The panel
  now remembers what it closed until a list leaves it out, and an
  emulator for a terminal the runtime no longer has ends quietly.
  Checks exit 0: `test_terminal_panel_model.sh` (fails on the old code),
  the Terminal package tests (60), `verify.sh static`, a private Debug
  build (`build/TerminalClose/`). One fresh review: no blockers or
  majors. Opus 5.5 (untagged).
- **New Terminal opens in the project's own folder** (the user's request,
  November 22, `02fd2dd9`): never a task's workspace (its folder and
  branch, named by an ID, read as a new worktree); the selected task's
  project, else the one in focus. The arrow beside + still offers task
  workspaces. Checks exit 0: Core FileLookupTests, `verify.sh static`, a
  private Debug build (`build/TerminalRoot/`). One fresh review: no
  blockers or majors. Opus 5.5 (untagged).
- **A project hidden from the map reads as hidden** (November 22, the
  user's report: the eye's two greys were too alike): in the Projects
  list a hidden project's icon, name, badge and systems fade to 42 % and
  its eye is struck through; a shown one's eye is filled and bright;
  VoiceOver reads the state (`MapScopeRowLook`). Render
  `render_screens.sh --only projects-hidden` (also `--accessibility`) and
  `verify.sh static` exit 0 (`build/ProjectsEye/`). One fresh review: no
  blockers or majors. Opus 5.5 (untagged).
- **A new Swift file needs no Xcode project entry** (OG7, November 21):
  `Atlas/Models` and `Atlas/Views` are synchronized folders (objectVersion
  77), so two tasks adding files no longer conflict in `project.pbxproj`.
  A private Debug build compiles the same 117 objects, a Release build the
  same sources (the reviewer's); a scratch file compiled with no project
  edit; renders and `test_swift_graph.py` pass. Noon's own map: the
  `atlas` card owned `Atlas` and now owns `Atlas/Models` and `Atlas/Views`
  (115 of the app's 116 Swift files); `AtlasApp.swift`, `Info.plist`, the
  assets and `Resources/elk` sit in an `Atlas` folder group beside it
  (AM3's rule). One fresh review: one major (three docs describing the old
  map), repaired and confirmed. Opus 5.5.
- **Questions asked mid-operation are sheets** (OG5, November 21): the
  9.69 s "freeze" of November 20 was "Remove this task?" from runModal()
  inside an operation's task, which holds every main-queue block until the
  dialog closes (`scripts/test_modal_hold.sh` proves it). Nine such
  questions (removing a task or project, erasing Noon's data, Confirm
  Project Folder, a failed Save Diagnostics, the crash report offer, the
  cleanup list's erase notice) now drop down as sheets on the front window,
  or on a sheet already up, whether or not Noon is active (`AlertSheet` in
  AtlasCore); quit after Save All re-enters from a callout; every other
  runModal() says why it is safe (`check_modal_calls.py`, static tier).
  Checks exit 0: Core AlertSheetTests and MainThreadWatchdogTests, the
  proof, the static tier, the session inspector, store idle and store
  hosts harnesses, a private Debug build (`build/OG5/`). One fresh review:
  two majors then a blocker (no window while Noon was in the background;
  quit from a task; the walk stopping at a SwiftUI sheet's window, which
  would have queued the question for good), repaired and confirmed. How
  the sheets look is the user's (checklist OG5 row). Opus 5.5.
- **A task that took `main` itself isn't told about it** (OG2, November
  21): when a task's own commit, merge, pull, rebase, reset, checkout,
  switch or cherry-pick finishes (Trace2) and a merge lists it, a worker
  checks its own branch: a merge it contains leaves its news (kept in the
  row's new `took_sessions`), one it took and lost (a reset) comes back;
  each row changes in one statement. Checks exit 0: cargo test (782),
  clippy, `verify.sh static`, six suites two at a time, a private Debug
  build (`build/OG2/`). One fresh review: three majors (a conflicted merge
  ended by a commit, HEAD instead of the branch and one way only, a lost
  update), repaired and confirmed; a minor taken. Opus 5.5.
- **What Git writes isn't an agent's edit** (OG3, November 21): while the
  agent's own merge, checkout, reset, rebase, stash or pull (Trace2), or
  Noon's own Git write, rewrites a task's workspace, and 500 ms after, the
  watcher journals nothing, so no token jumps, no "last edited" names a file
  Git wrote. A command whose process is gone without its exit (killed, its
  trace cut off by macOS's 2 KiB datagram limit) ends and reads failed; a
  failed moving command relists. 50 runs each of a 200-file fast-forward, a
  1,000-file switch, a reset and a stash: no edit. Files at their limits
  split (`git_activity/tests.rs`, `workspace_watch/tests.rs`,
  `supervisor/control.rs`, `server/own_writes.rs`).
- **The code graph forgets tasks whose folder was deleted by hand** (OG6,
  November 21): such a task's overlay is dropped once instead of a failed
  listing at every move of `main`; only nothing at the path counts.
- Checks for OG6 and OG3 exit 0: cargo test (773), clippy, the eleven
  affected suites two at a time, `verify.sh static`, a private Debug build
  (`build/OG3/`). Reviews: OG6 one major (any stat error counted as gone),
  OG3 two then one (a lost exit silencing the watcher for 10 minutes; no
  relist after a failed command; a 60 s hold; a queued exit losing to the
  reap), each repaired and confirmed. Opus 5.5 (the sprint's tag).
- **A task merged in a terminal is merged for Noon** (OG1, November 21):
  main moved 11 times on November 20, all by agents' own `git merge`, and
  Noon's merge journal stayed empty, so no running task heard of a landing
  and waiting tasks (PA5) could never start. The runtime now watches each
  project's checked-out branch (ref files each second, a look a minute,
  one at a time on a worker; `outside_merge.rs`, `server/landed.rs`) and
  writes a completed `outside:<task>:<commit>` row for each task that
  landed: one whose commits it made itself arrived (its branch's reflog),
  not one that only caught up. Labels, merge news, waiting tasks and
  automatic freeing's days follow. 20 landings recorded each in 0.5–0.6 s
  (p95 0.63 s, bar 5 s); the released 0.4.3 runtime reads the rows.
  Checks exit 0: 12 Rust who-landed cases, `test_outside_merge.py` (7),
  the affected suites two at a time (seven at once timed out waiting for
  map bases under load; rerun two at a time they pass), clippy, cargo
  test, a private Debug build (`build/OG1/`). One fresh review: three
  majors and a lasting failure (a task that only caught up counted, one
  project starving the rest, PROTOCOL wrong twice, a vanished commit),
  repaired and confirmed. Opus 5.5 (the sprint's tag; session metadata).
- **Tasks land with one command** (OG4, November 21): `scripts/land.sh`,
  run in a task's workspace, refuses with the reason unless the branch is
  clean and contains `main` and origin's `main`, the main checkout is clean
  and on `main`, `scripts/verify.sh static` passes and no commit it would
  push touches the Sparkle key; then fast-forwards `main` to the checked
  commit, pushes it, deletes origin's task branch only when what landed
  contains it, and moves Play (exit 3: Play not updated; 4: not pushed).
  AGENTS.md: the worktable is edited only in a task's last commit, after
  taking `main`. `scripts/test_land.sh` (36 checks, in the fast tier) and
  `verify.sh fast` exit 0. One fresh review: five majors (origin ahead,
  the key in history twice, an unchecked commit landing, a remote copy
  deleted with unlanded work, the resume steps), repaired and confirmed.
  Opus 5.5 (the sprint's tag; session metadata).
- **The parallel agents sprint is on `main`** (PA0–PA8, November 20–21;
  [PARALLEL_SPRINT.md](PARALLEL_SPRINT.md)): a running task is told, once,
  what a merge changed in its work and how to see it (PA1), at its next tool
  call (PA2), and what an Update brought (PA7); a dependency on another
  running task is named and clean forecasts read "no text conflicts" (PA3);
  New Task shows who is working where (PA4) and can start a task after
  another is merged (PA5); finished work others build on says to merge it
  first (PA6); names can't break out of their quotes (PA8); PA0 is the
  measuring scenario (`scripts/test_parallel_scenario.py`,
  `test_start_after.py`, in the runtime tier). Each ticket had one fresh
  review; every major (18 in all) was repaired and confirmed. Opus 5.5 high
  (the sprint's tag; session metadata). Not measured with real agents yet:
  PA9 and PA10 (Waiting on the user).

- **The regression takes 21 minutes, not 86** (the user's request,
  November 20: "taking too long to run the full suite and to release …
  fix it"). Measured cause (RC17's log): the runtime tier's 74 suites ran
  one after another (54 min) and 28 app harnesses each compiled AtlasCore
  from scratch on one core (about 15 of the app tier's 28 min). Now
  `scripts/run_suites.py` runs `scripts/runtime_suites.txt` six at a time
  (latency, load and `/tmp` suites alone after; long suites in shards),
  and `scripts/harness_modules.sh` builds each module variant once
  (`build/harness-modules/`). Runtime tier 13 min, app tier 12 min cold;
  `verify.sh` prints each step's time (`build/verify-times.txt`). A clean
  passing `full` run is recorded with its logs (`build/verify-passed/`);
  `release/verify-run.sh` reuses it for a candidate with the identical tree
  and tools (`ATLAS_VERIFY_REUSE=0` runs anyway), so running `verify.sh` on
  `main` ahead of a release takes the regression off the release's path
  (taken as the user's word on November 19's proposal; probed into a
  scratch folder). Full runs exit 0 (1,262 s and 1,284 s,
  `build/Speedup/`); one fresh review found two majors (a record not
  saying what was tested; a suite that never started counted as passed),
  repaired and confirmed. Not run: the Linux tier with the parallel runner
  (next candidate). The soak stays 15 min and alone (it flags load).
  Opus 5.5 (untagged; session metadata).

- **Published before: Noon 0.5.1 / build 10 / RC21** (November 23, frozen
  `a5adb201`, the user's word: "yes ship 0.5.1"): everything on `main`
  since 0.5.0, led by ST10 (a task's terminal on a host no longer waits
  for Stop's process looks). Gates exit 0: the candidate (upgrade probe
  from 19 older runtimes, 0.5.0's included), the full regression (2,925 s),
  the Linux tier (Debian 12), the realistic soak (worst-task p95 4.74 s),
  notarization (Accepted, stapled, Gatekeeper), the signed appcast;
  published as the latest `noon-releases` v0.5.1, downloaded back and
  verified; ZIP SHA-256
  `25d7e3603189e9d4b6da65f96de7170fe39e3e974dfb36650bc22083e0ba07d9`; site
  `e9586c7` (live checked) and tap `be82911` (`build/RC21/gates.txt`). As
  before, no gate opens the app: its first launch is the user's. The SSH
  fix reaches a host once its helper updates (no task or Noon terminal
  running there).
- **Published before: Noon 0.5.0 / build 9 / RC20** (November 21, frozen
  `90af7417`, the user's word: "drop a new release"; 0.5.0 build 9 chosen
  in the question they answered): everything listed below as on `main`
  since 0.4.3. Gates exit 0: the candidate (upgrade probe from 18 older
  runtimes), the full regression (3,015 s), the Linux tier (Debian 12),
  the realistic soak (worst-task p95 4.47 s), notarization (Accepted,
  stapled, Gatekeeper), the signed appcast; published as the latest
  `noon-releases` v0.5.0, downloaded back and verified; ZIP SHA-256
  `e7d98552f9de0f0373029a7a5fc887e97b8c95b6c14fbf54f12f2bf236f093bb`; site
  `252f5c0` (live checked) and tap `51f3b81`. RC19 (`94b19555`) wasn't
  shipped: its regression and Linux tier failed five suites from the
  outside Git sprint, fixed in `6d95c9ac` (`build/RC19/gates.txt`). As
  before, no gate opens the app: its first launch is the user's.
- **Published before: Noon 0.4.3 / build 8 / RC18** (November 19, frozen
  `801a05e3`, the user's word: "Only ship 0.4.3"). It fixes 0.4.2's freeze
  at launch on every Mac: "Show Noon in the menu bar" bound
  `MenuBarExtra(isInserted:)` to `@AppStorage`, so the scenes re-ran
  forever (`45981b89`; `check_app_scenes.py`, in the fast tier, fails on
  such a binding). Notarized, stapled, Gatekeeper accepted; ZIP SHA-256
  `3b2afe038b3a2c7a645f6e8e6724ba584e596ca7300047f1014ba76710756ec1`; site
  `78d9c53` and tap `43eae7e` pushed. Copies on 0.4.2 can't update
  themselves (frozen before Sparkle runs): the notes say to download by
  hand. No gate opens the app; the user confirmed from Play that it gets
  past "Connecting…" (November 20). The user declined a launch check in
  the release gates (November 20): agents still never launch the app, so
  a candidate's first launch stays the user's. Earlier: 0.4.2 (RC17, `11f0f080`, freezes at launch), 0.4.1
  (RC16, `ea5f28ff`), 0.4.0 (RC15, `732fc75c`), 0.3.0 (RC14,
  `4bc1f6f385`), 0.2.0 (RC13, `05436ed`), 0.1.0 (RC10, `d054465`); each
  release's gates and evidence are in `build/RC<N>/` of the main checkout.
- **In 0.5.0, since 0.4.3** (each commit carries its checks and review;
  acceptance is the user's, below):
  - The terminal panel (T1; the user's request, November 20: "a small
    indicator at the bottom that opens up the terminal panel … new shells";
    reliability, scalability, maintainability first): a status bar whose
    Terminal button (View → Terminal, ⌃`) shows a panel under the map and
    files, a tab per shell, New Terminal (⌃⇧`, +) in a project's own folder
    (since November 22; the arrow chooses a task's workspace). Shells are the runtime's, never tasks
    (`terminal.*`, `terminals_v1`; memory only; PTY on its own threads;
    16 at most); × and quitting end what ran in them, a program ignoring
    SIGHUP included; on a host they outlive a dropped connection; a cleanup
    and a helper's if-idle shutdown are refused while one runs. One fresh
    review: four majors (a reused process id signalled; HUP-ignoring
    programs surviving × and quit; a helper update ending host terminals; a
    Linux PTY keeping a closed terminal's threads), repaired and confirmed
    (`741c362c`…`69470134`); checks exit 0 in `build/Terminals/`;
  - Find in Files (FF1; the user's request, November 20: search across files
    as VS Code does, "prioritize reliability, scalability, and
    maintainability"): Edit → Find in Files… (⇧⌘F) and a Search tab in the
    sidebar with Match Case, Whole Word, Regular Expression, files to include
    and exclude, and the project or task searched; a result opens its file at
    the match. The runtime searches (`files.search`, its own lane; a newer
    search stops an older one; bounded by 2,000 lines, 250,000 paths, 15 s);
    Kubernetes (31,435 files) 0.6 s release (`build/FindInFiles/`). One
    fresh review: four majors over two rounds (CRLF `$`, a reveal re-applied
    on every tab return, a stop not seen while a filter skips the listing),
    repaired and confirmed (`56849b20`…);
  - The Repository panel is the project's overview and Changes opens diffs
    as tabs (GH1, GH2; the user's requests, November 20): a header card,
    counts, no Removed tasks, Most imported files or task setup in it (setup
    is a sheet from the details' … menu), every commit grouped by day and
    read 100 at a time as it scrolls; a click opens the commit as a tab as
    GitHub shows one. Changes lists files only (the clicked one stays
    marked); a double-click opens its diff as a tab. New runtime reads
    `project.repository.log`, `.commit`, `.commit_diff`
    (`repository_history_v1`). `7265f940`, review repairs `a1ba0380`,
    `fee8235d`: one fresh review, three majors (a commit's reply could
    pass the app's 8 MiB line and drop the connection; the new reads on
    the shared slots showed "Two repository reads are still pending" in
    the panels; a commit tab's memory had no cap) and two in the first
    repair (a spin for reads asked for once; forecasts never retried),
    repaired and confirmed; checks exit 0 in `build/GH1/` (renders in
    `build/GH1/screens/`);
  - the sidebar's Tasks tab is now **Agents**, with roomier rows (the user's
    request, November 20): name, what it does, then the agent and project
    beside its Git work (+added −removed, files, ↑ ahead / ↓ behind its
    branch); "Noon told it N×" moved to the row's tooltip; nothing is cut
    at the narrowest sidebar (`f0e46b49`, review repairs `c7af7bbb`,
    `7a05a681`: line totals only when every file was counted, no figures
    on ended merged rows; one fresh review, three majors repaired and
    confirmed; checks exit 0, renders in `build/AgentsPanel/`);
  - Workspace Cleanup reads at a glance and works as its buttons say (the
    user's request, November 20): one sentence on what a workspace is, a
    summary bar, rows that show their size or reason (a lazy list kept their
    "checking" spinners), and a selected workspace's state, what freeing it
    deletes and keeps, and its own action (Free This Workspace…, Check
    Again); nothing in a … menu; a refused Free is reported; a Free waits
    up to 60 s for one of the runtime's two inspection slots while the
    window's checks pause, so they don't end "Needs another check". The model
    is driven against a real runtime by `test_workspace_cleanup_model.sh`
    (app tier); renders and logs in `build/Cleanup/` of the main checkout;
  - Agent attention, Subtle / Bold / Loud (the user's request, November
    20: "option for it to be obnoxious"): Settings → Notifications → "In
    the window". Bold widens a working token's glow and lights a row whose
    agent stopped for you until opened; Loud draws a working token as a
    60 pt beating disc and flashes that row in its colour (`3a0d656e`;
    `render_screens.sh --only attention-levels`). With it, `e1c62900`
    repaired two checks failing on `main` since PA4/PA5b (the row
    harnesses didn't compile, `check_store_observers` failed). One fresh
    review: one major (an `@AppStorage` in ContentView re-ran the window's
    body at each move and resize step), repaired in `460e9cd3` and
    confirmed; checks exit 0 in `build/Attention/`;
  - a working agent's token is plainly unlike an idle one (the user's
    report, November 20: the glow "barely looks different"): a halo of its
    colour and a ring leaving the mark's edge every 1.5 s, drawn under
    every token and legible on its own lit tiles (`3c1b34b0`, review repair
    `6f7aa0cf`; checks exit 0 in `build/TokenPulse/`, one fresh
    review's two majors repaired and confirmed);
  - agents' tokens keep their size at every zoom (`403cc626`, `a8eb43c2`;
    `render_screens.sh --only map-tokens`);
  - the terminal sprint, TP0–TP5 (`7e51226d`): output served from memory,
    the agents' records batched, the supervisor woken by each read, eight
    keys in flight. Over SSH (80 ms RTT, four noisy agents, 20 ms commits)
    echo p95 11.8 s → 92 ms; locally 17 → 0.4 ms; bars in ARCHITECTURE.md;
  - the task box starts a host's own agent (`b9fee965`);
  - one name for a task and its agent, no "Agent N" or slot numbers;
  - the task box's model and effort stick, and `/model` or `/effort` in a
    task's terminal becomes the project's remembered choice (`110fe579`,
    `agent_choice.rs`); Resume still relaunches with the options the task
    started with;
  - full screen beside the camera, a setting, off by default (`46f36e00`,
    `1a5800b5`);
  - shell edits before a subshell or `$(…)` are told, and shell writes into
    a task's copy get their note (`1be04fd8`); the November 20 follow-ups;
  - the terminal sprint's leftovers (`51b1eb09`): `test_runtime_health.py`
    and `test_output_ring.py` join the Linux tier (pass on Debian 12), and
    four review minors fixed (a supervisor spin once both wake senders are
    gone, empty input chunks never queued, the journal written before
    shutdown's `stopping`, a survivor check that waits 1 s). One fresh
    review: no blockers or majors.
- **Every sprint is implemented and on `main`:** the systems map, the
  agents' coordination (AC0–AC6), hosts over SSH (SH0–SH8), folders and
  speed (FD1–FD3, SP0–SP7), across projects (XP0–XP11), the map at any zoom
  (MZ0–MZ12), the public launch (PL0–PL27; PL28 is the user's), the UI
  polish pass and the terminal sprint. Their hands-on acceptance is the
  user's (Waiting on the user); none is inferred.
- **Published: the blog's first post** (November 20, the user's word):
  "How Noon's agents learn about each other",
  https://thenoonlight.com/blog/agents-dont-talk-to-each-other/ (site
  `main` `1f04109`; live files identical to it). The site now has `/blog/`,
  an Atom feed, a post template with a contents column (`blog/blog.js`)
  and `tools/check-site.py` (README, "Writing a post"). Every number is a
  row of `build/Blog1/claims.md`; two fresh fact-checks, their findings
  repaired and confirmed (`build/Blog1/review.md`). BL0–BL5 done.
- **The site's header, pushed** (November 20, the user's word; site `main`
  `6249991`, Pages deployed, live checked): top links Blog, Feedback (mail
  to the support address), Issues, Releases; the buttons read "Download
  Mac Beta"; the blog's index has no title or description; the intro's
  swarm now also draws the lede and the bottom Release notes line, which
  showed before the rest. A support address at thenoonlight.com stays
  optional: free forwarding (ImprovMX, MX records at GoDaddy) is the
  user's to set up; then the site's and the app's Gmail address change.
- **Codex's upstream review is done through 0.169.0** (November 19: nothing
  Noon reads changed; `build/CodexUpstream/review.md`). **Incident (XP0,
  November 13):** a measurement run accepted Codex's "Update now" and
  upgraded the global Codex from 0.167.0 to 0.169.0; not reverted
  (`npm install -g @openai/codex@0.167.0` restores it). The scripts now turn
  Codex's update check off.
- **Stale task workspaces removed by hand** (the user's request, November
  20): 13 archived Atlas tasks' worktrees and 2 tigermonkey ones (about
  105 GB), dead entries pruned in paloma and snehithnayak.github.io; the
  project now holds 5 worktrees. Nothing was lost: branches are kept;
  uncommitted edits (`8a4aefe2`, `ce8dcbb0`, `cb6b8682`, tigermonkey
  `2ea34982`) are commits under `refs/backup/worktree-cleanup/<id>` and
  patches in `build/FromWorkspaces/`; `7135591b`'s unmerged `003ac30`
  (named capsules) keeps its branch and a backup ref. Noon still lists
  these archived tasks, but their folders are gone (Known limits,
  Workspace Cleanup).
- **CI:** the hosted fast gate runs on pull requests and by hand only (the
  user's decision). Since the repository went public (November 30), hosted
  runs are free and start again; the billing block applied to the private
  repository. The local gate still runs before every merge.
- **Pushed as we go** (AGENTS.md): `origin/main` equals `main`.
- **`main` is protected on GitHub** (the user's request, November 16): the
  ruleset "main protection" (id 27432917) requires a pull request approved
  by the code owner (`.github/CODEOWNERS`, the user), re-approval after a
  new push, and refuses force-pushes and deletion. The repository admin
  (the user, and agents pushing as them) bypasses it. Outside contributors'
  workflow runs wait for the user's approval (November 30).

## Next

0. **The release pipeline, then TestFlight** (the user's word, December
   21, in this order):
   - **A visible release pipeline:** one GitHub page with every stage
     (waiting, running, passed, failed) and one command that starts a
     release and resumes after a failed stage when the source is the same.
     (1) Tests, Linux included, on GitHub's hosted runners, as many as can
     run there; (2) build, sign and the full Mac checks on the user's Mac;
     (3) the user's Approve on GitHub; (4) notarize, publish, site and tap
     from the Mac. The signing and Sparkle keys never leave the Mac, and it
     runs no GitHub runner (the repository is public): it asks GitHub for
     the approval and reports results. First: which Mac tests hosted
     runners can run (Xcode 27).
   - **PH14, TestFlight:** the app side is done (State). Left: the public
     link on the site once it exists. Theirs, in App Store Connect: the
     encryption and privacy answers (the privacy one is open,
     TESTFLIGHT.md), and a short video for outside testers' review.

Opus 5.5 at high effort is the standing executor and reviewer selection
(November 6); a tagged item follows AGENTS.md's model check. Each item goes
as AGENTS.md says: in a Noon task, the task's own workspace (outside Noon,
a worktree from `main`), checks, one fresh review, then the worktable in the
last commit and `scripts/land.sh` (merge, push, the Play checkout; never
launching it).

1. **The phone anywhere sprint**
   ([PHONE_ANYWHERE_SPRINT.md](PHONE_ANYWHERE_SPRINT.md), PH6–PH14; the
   user's request, December 18: the iPhone app works from any network with
   nothing else installed, no Tailscale): iroh replaces SSH, a Rust
   gateway on the Mac, pairing v3. PH6–PH13 passed (December 18): the
   phone pairs and connects over iroh, the SSH side is gone,
   `deploy/relay/` runs your own relay, the Mac stays reachable (and the
   phone says why when it isn't), and interruptions are checked. Left, all
   the user's: the hands-on, Noon's own relay as the default (0.6.0 ships
   n0's public relays, the user's choice for now), PH14 (TestFlight, App
   Store) only at their word.
   Then **the phone reliability sprint**
   ([PHONE_RELIABILITY_SPRINT.md](PHONE_RELIABILITY_SPRINT.md), PH16–PH24;
   the user's request, December 21): the review of the iPhone app (21
   findings, the main ones reproduced; `build/PhoneReview/`), then "execute
   this sprint" (December 22). Stage 1 (PH16–PH18) is done; PH19 (slow
   networks) is being built, then PH20–PH24 in order.
2. **The SSH typing sprint** ([SSH_TYPING_SPRINT.md](SSH_TYPING_SPRINT.md),
   ST0–ST11; [Opus 5.5 or Fable 5.2, high+]): ST10 is on `main`
   (November 23); ST1 (a measurement that can fail) next, ST2 and ST8
   beside it; ST3–ST7 and ST11 are kept or cut by ST1's numbers. ST0 is
   the user's (Waiting on the user).
3. **The managed agents sprint**
   ([MANAGED_AGENTS_SPRINT.md](MANAGED_AGENTS_SPRINT.md), MG1–MG13; the
   user's request, December 22; [Opus 5.5 or 5.6, high+]): under way in task
   `e7599d1d`; its Status table says what is done. Nothing in it waits for the
   user.
4. **The outside Git sprint is done** (OG1–OG7 on `main`, November 21;
   [OUTSIDE_GIT_SPRINT.md](OUTSIDE_GIT_SPRINT.md)): its acceptance rows and
   one choice wait for the user. Its "Left out" list holds what comes next
   if wanted (news when `main` moves without a task landing, the journal's
   mix).
5. **PA9 and PA10, the paid measurements** (PARALLEL_SPRINT.md), at the
   user's word (Waiting on the user): build the paid driver first (free),
   one paid run to measure the cost, then the runs.
6. **The terminal sprint's full regression** (runtime, app and Linux
   tiers) runs with the next release candidate. TP8 waits for a Release
   performance report (the user's); TP2, TP6, TP7 are now the SSH typing
   sprint's ST7 and ST3.
7. **Later blog posts** only at the user's word (BLOG_SPRINT.md, "Later
   posts"); each is a copy of `tools/post-template.html`.
8. **[FOLLOW_UPS.md](FOLLOW_UPS.md)**, newest first.

App files sit at their size limits (N9; `scripts/file_sizes.txt` has each
one's): split before adding (a new Swift file under `Atlas/Models` or
`Atlas/Views` needs no project entry: they are synchronized folders since
OG7; one directly in `Atlas/` still does), and stage
`scripts/file_sizes.txt` lowerings only for the files being committed.
Review minors go to [FOLLOW_UPS.md](FOLLOW_UPS.md) or Known limits the same
day.

**Decisions that hold:**
- **How Noon declares its MCP server (N4):** read-only, its tools
  pre-approved in the runtime's own options (Claude Code `--mcp-config`
  and `--allowedTools`; Codex `-c mcp_servers.noon.*` and
  `default_tools_approval_mode="approve"`); no tool that writes.
- **How agents learn about each other** (the
  [provider contract](PROVIDER_RELEASE_CONTRACT.md), "What Noon tells
  agents"): agents never message each other; Noon tells each agent what
  the others do, from observed facts, through the hooks it already has (a
  brief at session start, a delta at each prompt, a one-line note when it
  touches a contested file), and answers three read-only MCP tools on
  demand. Facts first and only: the user accepted AC6's conclusion
  (November 6, `build/Agents/ac6-research/CONCLUSION.md`): no intents or
  claims, no holding or denying edits.
- **The overview isn't drawn from the code graph** (CG5 stays out,
  November 5).
- **The release gate is the realistic soak** (`verify.sh soak`). The stress
  profile (`--profile stress`: 100,000 files × 8 agents × 30 minutes) is
  reported, never required for v1.
- **Hosts over SSH** (November 9): the runtime runs on the host unchanged
  (static musl builds in the bundle, uploaded over the user's own `ssh`,
  in `~/.noon`); one `ControlMaster` per host, prompts shown as ssh prints
  them, no agent forwarding, no stored secrets; the helper serves a Unix
  socket and outlives the connection; the app holds one connection per
  host; no bundled SSH library, no TCP port, no mounts.
- **Model tags:** a ticket tagged with a model needs it (AGENTS.md's model
  check), reviewed by one fresh Opus-or-stronger subagent.
- **Across projects** (November 13): the map's scope is a set of projects;
  a touch is a place (project, which checkout, file); a task's copy of
  another project is a task record of its own with its own workspace and
  branch, declared when the task starts; `iso-code` and the ownership
  checks don't change; Noon shows and tells, never blocks, when an agent
  edits a project's own folder.
- **The public launch** (November 14): the launch is for developers
  already running agents in a terminal, and leads with the map; Noon does
  itself what is mechanical and certain in Git and hands the agent what
  needs judgement as a message the user sends (pasted, never sent for
  them); a setup command is the user's own and never read from the
  repository; one cleanup proof, which automatic freeing only narrows;
  Noon never stops an agent to free its workspace; a task's local branch
  stays `atlas/<id>` and the readable name is the pushed one; no GitHub
  API, token or `gh`; internal names that tools read stay.
- **The map at any zoom** (November 13; ARCHITECTURE.md, "The map at any
  zoom"): each box decides what it draws from its size on screen (far,
  systems, frames, files); text is 10 pt or absent and never over tiles;
  what is too small is drawn as part of its container; connections are
  drawn at the level the boxes are; the check is an off-screen render,
  never a screenshot.

**Future releases still need explicit instruction.** RC26 / 0.6.0 build 11
is the latest. Raise the build for the next candidate (Sparkle compares
it). Use `scripts/release/` and `docs/RELEASE_PACKAGING.md`, preserve the
old runtime upgrade probes, freeze/check/notarize, publish ZIP and signed
feed as the latest release, then update the website and matching tap
checksum. Site is `snehith01001110/theNoonLight`, tap is
`snehith01001110/homebrew-noon`. Verify anonymous download/signature and
Pages/live content. Pending manual acceptance stays recorded, never
assumed passed. Do not expand macOS claims to 14/15 before second-Mac
acceptance. The release Mac needs zig and cargo-zigbuild (the app carries
the Linux host runtimes; a Release build fails without them), and the
Linux-tier VM needs `-m 12G` (`build/RC16/`).

## Waiting on the user

- **Side-panel dividers, acceptance:** from Play, drag and click both: no
  amber during or after. With Keyboard navigation on, Tab to one: amber, and
  Left/Right resize (clicking it first no longer does). The terminal panel's
  divider still turns amber while dragged; say if it shouldn't.
- **A subfolder added over SSH, acceptance:** from Play, Add Project over SSH
  and choose a folder inside a repository: "Project added" should name the
  repository once the sheet closes (only a live window can show it).
- **Scrolling and hiding the keyboard on the iPhone, acceptance:** build the
  phone app again (PHONE.md) and go through the checklist's "Scrolling" and
  "Hiding the keyboard" rows. Above all a Claude Code task that has run for
  hours, and that a touch stopping a flick doesn't also click. Decisions taken
  for you: a drag in a full-screen agent scrolls and doesn't select text; the
  function-key pad is gone from the phone.
- **The hook that timed out on a host, two checks there:** `df -T ~/.noon`
  and `time ~/.noon/runtime/<version>/atlas-runtime version`, while it is
  slow. 0.6.0 reaches the host once its helper updates. If the second takes over half a second, the program's own start is
  slow and 0.6.0 won't end every timeout (FOLLOW_UPS.md has the remedy).
- **The phone reliability sprint, one answer before PH23**
  ([PHONE_RELIABILITY_SPRINT.md](PHONE_RELIABILITY_SPRINT.md)): the default
  relay for everyone (recommended: Noon's own, with n0's as the spare). Best
  before outside testers: Stage 1 (PH16–PH18) in both apps.
- **Noon for iPhone from anywhere, the relay later**
  ([PHONE_ANYWHERE_SPRINT.md](PHONE_ANYWHERE_SPRINT.md), "Waiting on the
  user"): 0.6.0 uses n0's public relays (your choice, December 19: free,
  meant for testing, fine while only developers build the phone app).
  Before the phone app reaches others: (A) Noon's own `iroh-relay` on a
  small server, about $5 a month plus a DNS record at GoDaddy
  (recommended; `deploy/relay/` has everything, putting it on a server is
  yours), or (B) n0's shared relays, $19 a month. Five decisions taken for
  you are in the sprint (iroh over a relay of our own, SSH retired, our
  own wrapper built from source, the relay's address in the QR code, no
  notifications while the app is closed).
- **Notifications on the iPhone (PN1), what's left, yours:**
  1. Done (December 22): the push key, for Sandbox & Production (Key ID
     P5XM6P364S). The first one (8G8J8H57U2, Sandbox only) can be revoked.
  2. Done (your yes, December 22): `noon-push` runs on the relay server, port
     8443 open (firewall rule `noon-push`). Apple takes the key for alerts and
     cards on both its systems (checked with made-up tokens).
  3. **Your yes to a new TestFlight upload** (build 2): the app's ID gains Push
     Notifications and two extension IDs. Before it, the privacy answer about
     the push token (TESTFLIGHT.md) and a line on the privacy page.
  4. **A Mac release:** an installed 0.6.0 doesn't send notifications.
  Then the checklist's alerts, live card and unpairing rows. Decisions taken for
  you (say if any should change): off until turned on; alerts wait while you use
  Noon on the Mac; a card starts after 20 s of work and goes 10 minutes after
  all are done; every Mac sends through your server, whatever its relay.
- **One task on both screens (PH15), acceptance:** the checklist's "One task
  open on both" row, with the phone app built from `main`. It reaches your
  installed Mac app and TestFlight only with a new release of each, on your
  word.
- **Noon for iPhone, hands-on (now possible):** build the app
  (`scripts/build-noon-link-xcframework.sh`, then PHONE.md's commands; it
  uses n0's public relays until you choose), pair from a Debug build's
  Settings → iPhone, and go through the checklist's "Noon for iPhone" rows,
  cellular included: since PH12–PH13 also Reaching this Mac, Keep this Mac
  awake, the phone's words when the Mac sleeps, Noon quits or the network
  goes, Wi-Fi to cellular mid-session and an office network. Installing it
  on your phone is your word (PH1–PH5). Decision taken for you (say if it
  should change): "Keep this Mac awake while it's plugged in" is on by
  default.
- **A task's new files on the map (EM1), acceptance and three choices:**
  from Play, the checklist's "A task's new files (EM1)" row (an empty
  repository with a task adding files; a project with files and a task
  adding to an existing and a new folder). Decisions taken for you, say if
  any should change: an ended, unmerged task's added files stay drawn while
  Noon lists the task, as its other marks do; a new folder gets no frame of
  its own (the ticket's "new frame" was cut: frames stand for what the
  map's analysis found), its files show as a folder band in their owner's
  frame; added files sit after their frame's own (a shared folder is two
  bands).
- **Open source ([OPEN_SOURCE_SPRINT.md](OPEN_SOURCE_SPRINT.md)), yours:**
  - **Acceptance from Play:** About Noon reads "Copyright © 2026 Snehith
    Nayak. Licensed under the Apache License 2.0.", and Help → Noon Help's
    Terms say the same (the checklist's About row).
  - **Decisions taken for you** (the sprint's list; say if any should
    change):
    - issues stay in noon-releases;
    - no license header in each file;
    - the Contributor Covenant, by reference;
    - security reports by private advisory or your Gmail, private for
      90 days, the reporter credited;
    - the maintainer's agent rules stay public, with a preface;
    - the `archive/*` tags stay.
  - **Two choices:**
    - Should the README say that commits before `42c0d20e` are Apache-2.0
      too? They carry the old "all rights reserved" LICENSE.
    - Should the collaborator `kGeee` keep write access now that the
      repository is public? They can push branches, but not `main`.
  - **Pull requests from outside** come to you for the code owner's review.
    Agents only read them (AGENTS.md).
- **Typing over SSH (SSH_TYPING_SPRINT.md), yours first (ST0):** on the
  computer where it is slow, read the host's status line. "Noon's helper
  on … updates when …" means that host still runs the old runtime: stop
  its tasks, close its Noon terminals, reconnect, type again. On the
  host, three numbers: `nproc; ls -d /proc/[0-9]* | wc -l; time (for i in
  $(seq 200); do cat /proc/stat > /dev/null; done)`. Say which scrolling
  is slow (the terminal's own history, or inside the agent's screen) and
  whether tasks on the Mac itself are slow too. If it says "Connected"
  and is still slow, Help → Troubleshooting → Save Diagnostics while it
  is slow, and say where the file is. Five decisions taken for
  you are in the sprint's "Decisions taken for the user" (an Update Now
  button that stops the host's tasks on your click; hidden terminals on a
  host catch up when shown; no typing prediction; no second SSH
  connection; a hosted test server optional and yours to make).

- **Merged on GitHub, acceptance:** from Play, have a task's agent push, open
  and merge a pull request and press nothing: its row reads "In origin/main"
  soon after its turn ends, Changes offers Pull main… and no Merge…, and
  after the pull it reads "Merged into main". Decisions taken for you (say if
  any should change): on by default with no switch in Settings (only `git
  config noon.autoFetch false`; an SSH key that asks for approval at each use
  would ask); Noon never pulls by itself; the label "In origin/main".

- **No menu bar icon, acceptance:** from Play, no Noon icon in the menu
  bar; close the window and click the Dock icon (it comes back), minimize
  it and click the Dock icon, and Window → Noon.

- **Noon's own map after OG7, one choice:** the `atlas` card now holds
  `Atlas/Models` and `Atlas/Views`, and the app's entry point, plist,
  assets and layout helper sit in an `Atlas` group beside it. Kept as is;
  say if `AtlasApp.swift` should move into a synchronized folder (or the
  map's rule change) to put them back on the card.

- **Questions mid-operation as sheets (OG5), acceptance:** from Play, the
  checklist's OG5 row: remove a finished task with an agent working, from
  Noon and with another app in front; the question drops down as a sheet
  and the map keeps moving behind it.

- **Merged in a terminal (OG1), acceptance:** from Play, the checklist's
  "Merged in a terminal (OG1)" row: land a task with `git merge --ff-only`
  in the project's folder while another runs; its row reads "Merged into
  main" within seconds and the other agent is told once.

- **The terminal panel (T1), acceptance:** from Play, the checklist's "The
  terminal panel (T1)" row: the status bar's Terminal, ⌃` and ⌃⇧`, your
  prompt and PATH as in Terminal, `npm run dev` and ⌃C, several tabs, ×,
  `exit`, resizing, a host terminal across a reconnect. The off-screen
  render draws the panel and status bar but not the emulator's text, so the
  look of a running shell is yours to judge. Decisions taken for you (say
  if any should change): the panel lives under the map and files, not the
  whole window; × and quitting Noon end what ran in a terminal (after a
  2 s hang-up), except jobs started with `nohup … &`; `exit` closes the tab,
  a failing shell keeps it; closing the last tab hides the panel, and
  showing it again shows an empty panel with New Terminal (VS Code opens
  a new terminal there instead); terminals aren't reopened after a quit on this
  Mac; a host's terminals don't keep its helper running (they end 15
  minutes after Noon leaves, with no task); at most 16 at once; the shell
  is your login shell with `-l`, `TERM=xterm-256color`; no split panes,
  terminal profiles or moving the panel.
- **Find in Files (FF1), acceptance:** from Play, the checklist's "Find in
  Files (FF1)" row: ⇧⌘F, typing, the three switches, files to include and
  exclude, a result opening at its match, a large repository. Decisions
  taken for you (say if any should change): no Replace across files yet;
  results don't follow later edits (the arrow searches again); at most 2,000
  lines a search (VS Code's default is 20,000); regular expressions are
  ripgrep's (Rust `regex`), one line at a time; Whole Word is VS Code's rule;
  Noon reopens on Explorer after a quit with Search showing (older Noons
  can't read a Search tab in the saved layout).
- **The Repository overview and diff tabs (GH1, GH2), acceptance:** from
  Play, the checklist's rows "Repository pane (GP4)" (its GH1 part),
  "Changes lists files; a diff opens as a tab" and "A diff tab": scroll a
  long history to its first commit, open a commit and a merge, double-click
  files in Changes (also with Focus Details). Decisions taken for you (say
  if any should change): Setup for New Tasks moved to a sheet from the
  details' … menu rather than going away; Changes' File mode is gone (Open
  File or View File opens the whole file as a tab); a single click marks a
  file and a double-click opens it (no VS Code preview tab); diff and
  commit tabs aren't reopened after quitting; a merge shows its first
  parent's diff, as GitHub does; authors show initials, no pictures
  fetched; Split appears when a tab is 760 pt or wider.
- **The outside Git sprint (OUTSIDE_GIT_SPRINT.md), done; yours:**
  - **Free some workspaces:** the project holds 18 of its 20 worktrees
    (November 21), mostly archived tasks already in `main`; each new task
    takes one. File → Workspace Cleanup…, or choose the days for automatic
    freeing.
  - **Seven decisions taken for you, as shipped** (its "Decisions taken
    for the user"): a task merged in a terminal counts as merged; only a
    task landing is recorded, not your own commits or pulls; a squash or
    rebase in a terminal isn't recognised; what Git writes isn't an edit;
    tasks land with `scripts/land.sh` and edit the worktable last
    (AGENTS.md); confirmations asked mid-operation are sheets; the Xcode
    project lists `Atlas/Models` and `Atlas/Views` as folders. Say if any
    should change.
  - **An old task branch:** `atlas/8eb0ff31…` ("UI5: text that is
    right", two weeks old, not merged) edits `project.pbxproj` the old way;
    merged now it would conflict there. Free or drop it if it's done with.

- **The Agents list, acceptance:** from Play, the checklist's "The Agents
  list" row with a few agents, one of them merged: whether the rows feel
  roomy but not too large, and whether the Git figures say what you need.
  Decisions taken for you: menu verbs keep "Task" (Open Task, Remove Task…);
  the line totals hide while an agent's new file isn't added to Git (its
  lines aren't counted); the suggested merge order is gone (November 22).
- **Agent attention, acceptance and three choices** (`3a0d656e`): from
  Play, Settings → Notifications → Agent attention, the checklist's "Agent
  attention" row with three or four agents: whether you can tell at a
  glance who works and who is done, and whether Loud is loud enough.
  Decisions taken for you (say if any should change): the names Subtle,
  Bold and Loud, default Subtle; the row also lights or flashes when the
  agent waits for an answer or approval or failed, not only when it
  finished; it stops when you open the task (as the amber dot does); Loud's
  disc covers the tiles under it, never another agent's token. Not added:
  bouncing the Dock icon under Loud while Noon isn't in front.
- **Projects shown or hidden, acceptance:** from Play, hide and show a
  project with its row's eye (and from the toolbar's map menu): a hidden
  row should be plainly faded with a struck-through eye. Say if it should
  fade more or less (42 % now), or say "Hidden" in words.
- **Agents' tokens, acceptance:** from Play, the checklist's "Agents' tokens
  at any zoom" row: zoom from half of Fit to the closest with a few agents
  working and one waiting; say if the mark (16 pt, cream border) or the tag
  should look different, and whether a working mark (halo and travelling
  ring) now reads at a glance, on its own lit tiles too (try Reduce Motion
  once). `scripts/render_screens.sh --only map-tokens` draws the gallery
  (`NOON_RENDER_PULSE=0.7` for another moment of the pulse).
- **The blog (BLOG_SPRINT.md), published; still yours to decide:**
  - **Decisions taken for you** (its "Decisions taken for the user"): the
    first post's subject; the series' name, "Design notes"; Claude Code
    and Codex named with their measured behaviour; no roadmap in the post;
    one "Blog" link on the home page; an Atom feed and nothing else.
  - **Whether an agent may render the blog pages off screen** (a headless
    browser, no window) to check the layout. Until you say, the looks are
    yours from the local preview.
- **The parallel agents sprint (PARALLEL_SPRINT.md), on `main`:**
  - **Paid runs (PA9, PA10), your word needed:** build the real-agent
    driver (free), then one paid run to measure the cost a run, reported
    before any more. Estimate: PA9 about 60 runs (two timings, the brief's
    sentence on and off, three pairings, five each); PA10 about 140 (three
    arms, four pairings, two timings, five each, plus the "after" timing).
    No paid run has been made.
  - **Acceptance from Play:** the checklist's rows "Merges and updates told
    to running agents (PA1–PA3, PA7)", "Running now in New Task (PA4)",
    "Start a task after another is merged (PA5)" and "Merge finished work
    first (PA6)".
  - **Six decisions taken for you** (its "Decisions taken for the user"):
    Noon never updates a running task's files by itself; a merged change
    is shown to an agent by pointing at it, never summarised; "Start
    after … merges" is built (the largest ticket); New Task shows what
    running tasks change and never refuses a start; idle agents aren't
    woken; paid runs wait for you. Say if any should change.
  - **Paid measuring runs (PA9, PA10)** start only on your word, after a
    cost estimate.
  - **One product question it leaves to you:** whether a task may be told
    another task's full instruction (worth much in one study; today Noon
    tells only a task's name).
- **Workspace Cleanup, acceptance:** from Play, File → Workspace Cleanup…
  with a merged task, a kept one and a running one (the checklist's
  "Workspace Cleanup" rows): rows stop spinning once checked, Free This
  Workspace… frees only that one, Check Again after merging a kept one.
  Say if the summary bar, the "Deleted / Stays" lists or the wording should
  change.
- **One name per task, acceptance:** from Play, the checklist's "One name
  for a task and its agent" row: no "Agent N" anywhere, Rename… changes the
  name everywhere, empty goes back to the agent's own title.

In the order that unblocks the most:

- **The slow terminal over SSH, fixed on `main`:** reproduced on the SSH
  fixture (20 ms commits and four busy agents: 10 s echoes) and fixed
  (92 ms; locally 17 → 0.4 ms). It reaches the work computer only in a
  release, on your word, and its helper updates when that computer runs no
  task. From Play: type in a local task (it should feel instant).
  Decisions taken for you (say if any should change): a power cut on a
  computer can lose about the last five seconds of terminal output and
  activity records; no typing prediction; no warning about a slow disk
  (the disk no longer reaches typing).
- **Full screen beside the camera, acceptance:** from Play, turn on
  Settings → Appearance → "Use the area beside the camera in full screen"
  and press the green button on the built-in display (the checklist's row):
  no black strip, no toolbar button under the notch, Exit puts the window
  back. Say if it should become the default.
- **UI polish, acceptance:** from Play, open Noon → Settings… (its four
  tabs and the new switches) and look over the main window, sheets and
  messages for anything now too terse or missing; say what to bring back.
- **Agents' files on the map (AL1), acceptance:** from Play, with an agent
  working, its token's tile shows that file's lines; pointing at another
  file brings that one forward; Settings → Map turns it off. Say if the
  new line look (arcs, rounded corners, dots, the ring) or the defaults
  (on, 70 %, 120 lines) should change.
- **The public launch, yours to do or decide:**
  - **Optional for the launch:** issue templates in `noon-releases`, a
    recording of sixty to ninety seconds for the site. Support mail goes
    to the user's own Gmail for now (the user's decision, November 16; the
    app, Help, the install guide and the site); a mailbox at
    thenoonlight.com would need the domain's DNS (GoDaddy).
  - **Decisions taken for you; say if any should change:** Noon pastes a
    prepared message into the agent's input and never sends it (PL11);
    Commit and Merge… reaches merged in two clicks, freeing the workspace
    is off until ticked and then adds a third (PL10); automatic freeing is
    off until you choose, then waits the days you choose, never stops an
    agent, and keeps any workspace holding an ignored file Noon doesn't
    recognise, a program working in it, or no commits of its own (PL13);
    pull requests open in the browser with no GitHub sign-in in Noon
    (PL12); a project's setup command is never taken from the repository
    (PL3); the spacing scale's starting values (PL17); Stop keeps shared
    servers an agent started (ssh, watchman, gpg-agent, tmux…) and names
    them (PL22); an editor outside Noon holding unsaved text without the
    file open can't be seen before an automatic freeing (PL13). Later, for
    you: renaming local task branches to `noon/<id>` (a change in
    `iso-code`).
  - **At the end, the launch walk-through (PL28):** a stranger's first
    hour on the candidate build, about ninety minutes; every finding
    becomes a ticket. (1) A new macOS account on macOS 27: download from
    the site, open it, no Command Line Tools, no agents; follow the guide's
    install buttons. (2) The guide on a real project: trust once, the setup
    suggestion, two tasks, the tokens, an agent waiting, a notification.
    (3) Read a change, then Commit and Merge in two clicks; the workspace
    freed. (4) Push Branch and Open Pull Request on a test repository.
    (5) Stop a task that started a dev server; nothing is left running.
    (6) Send Feedback; the offer after a forced quit. (7) Install an older
    release, update to the candidate through Check for Updates; history
    kept; the map shown while it updates. (8) A Debian 12 host: add it, run
    a task, clean up. (9) The window beside PL0's pictures
    (`render_screens.sh`). Before any marketing, also yours: the Sparkle
    key (below), the support mailbox, the report endpoint, the tracker's
    templates and the recording.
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
- **The map at any zoom, five decisions taken for you, as shipped:**
  file-to-file lines only for the file you point at or select (MZ8; it
  also answers UI11's open question about lines inside one frame); likely
  connections told apart by a second colour, not faintness (MZ2); a system
  holding one frame is one box with one name (MZ3); far out a small system
  is a plain block (MZ5); zooming out stops at half the fitted size (MZ10).
  Say if any should change.
- **Across projects acceptance** (XP1–XP11 are on `main`; Play builds
  them): the checklist's XP2, XP3, XP5, XP9 and XP10 rows: tick projects
  on the map, several projects packed, a token crossing projects, a task
  started with "Also works in" (its copies on the row, in Changes and
  merged), and what a task with copies is told. The four decisions taken
  for you are what shipped: copies ticked at the start and remembered per
  project; copies as separate folders, not arranged like the originals
  (`../backend` doesn't reach one; the agent is told where they are);
  Claude Code loads the copies' `CLAUDE.md`; Noon tells, never blocks, an
  edit in a project's own folder. Say if any should change.
- **Folders and speed acceptance:** the folder-setup checklist and the
  Release performance reports from Play (the checklist's "Performance
  routine (SP0)"; the report fills the bars, `PerformanceReport.bars`).
  All FD/SP implementation is on `main`; offline harness numbers do not
  prove the user's on-screen performance. Decisions taken for you, as
  shipped (say if any should change): the bars are judged on the **Noon
  (Release)** scheme, never Debug; you measure, agents never launch the
  app; no animation on Focus Map, Focus Details or Fit; hidden terminals
  keep their parsers but stop polling on a timer; Changes polls a task
  that is off screen and not selected every 15 s instead of 3 (UI10's
  trade-off, one constant), so its row's counts can lag that much. The
  folder setup's choices (a real repository, `.gitignore`, author, `main`,
  no remote) are described in Help.
- **The window's rows, sheets and tabs (PL18–PL20), acceptance:** from
  Play, the tab look (flat text, the current one on a thin amber line) in
  the sidebar, Changes, a task's Terminal/Changes and the document tabs;
  the dividers (a hairline, amber while dragged or focused); one row look
  in every list (PL19: heights, one selection, one hover, counts
  monospaced); one sheet layout with buttons at the bottom right and one
  amber primary per group (PL20). With Full Keyboard Access on, Tab must
  reach the sheets' buttons (custom button styles). The checklist has rows
  only for PL18b and PL18c; before and after pictures of PL18
  and PL19 are in `build/PL18/` and `build/PL19/` of the main checkout.
- **SSH hands-on acceptance:** from Play, add a real Linux host through
  SSH's own prompts; run Claude Code/Codex there; check Changes, Merge,
  Files, Git, maps, reconnect/quit/relaunch and helper-update words, using
  the checklist's Hosts over SSH rows. Automated evidence uses private
  Linux hosts and shell/provider stand-ins; no visual or real-agent pass
  is inferred. Decisions taken for you, as shipped: tasks on a host keep
  running when Noon quits, the Mac sleeps or the network drops; hosts are
  Linux x86_64 and aarch64; Noon's files on the host live in `~/.noon`;
  the app grows by about 20 MB and the host needs no internet; Noon never
  forwards your SSH agent or stores a password or passphrase; one Noon at
  a time per host (a second Mac takes over, the first says "Connected
  elsewhere"); the helper exits after 15 minutes with no tasks and no Noon.
- **Effort, notifications' wording, skill suggestions (EF1, NT2, SK3):** from
  Play, the checklist's Effort (EF1), notification (NT1/NT2) and "Skills in
  the task box (SK3)" rows: a task at high and xhigh effort; a banner reads
  the task's short name and project; typing `/` (Claude Code) or `$r`
  (Codex) lists your skills, Return uses one, the task runs it. Decisions
  taken for you, as shipped (say if any should change): Effort lists low
  to max for both agents, Codex's `ultra` through Other options; Noon reads
  your skills' names and descriptions where the task runs and keeps none;
  not listed (typing still works): built-in commands, Codex's plugin
  skills, Claude Code's project-scoped plugins, skills only in "Also works
  in" projects; map systems chosen for a task are added after your text,
  so they become a skill's arguments.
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
     0.1.0, 0.2.0, 0.4.0, 0.4.1 or 0.4.3 to the now-published 0.5.0 (0.4.2
     can't update itself). Remove an old Atlas.app first (one bundle id).
  6. **macOS 14 and 15 (OS1):** a Developer ID Release build on the second
     Mac (the latest 14.x or 15.x), the checklist's "Older macOS (14 and
     15)" with its `git --version`, and the Git row's LFS and sparse cases
     (OS2). Until it passes, the docs say tested on 27.0.1 only.
- **The Sparkle update key:** move `noon-sparkle-key.txt` out of the
  repository root to offline storage, and back up the key (created October
  28) with `generate_keys --account dev.thenoonlight.atlas -x <file>`;
  losing it means installed copies can't be updated. `.gitignore` names it
  since November 30 (OP3), and GitHub's push protection checks what is
  pushed. With the source public, the key beside the checkout is also why
  a contributor's code never runs on this Mac (AGENTS.md).
- **P1.14c, removing the rest of the legacy graph:** still a decision (you
  accepted P1.14b on November 16 and PL5 removed New Task's area picker). It
  removes the legacy area inspector; the legacy graph's types are shared with
  the canvas's connection filter.
- **Rust pinning (P0.10):** whether to pin Rust locally with
  `rust-toolchain.toml` (rustup would download 1.94.1 beside `stable`
  before the next build, Play's included).
- **The 20-worktree limit (decision only):** the project held 5 worktrees
  after the November 20 removal and 18 that evening (13 of them merged,
  archived tasks). The limit of 20 is fixed inside iso-code
  and counts every worktree of the project, yours included; raising it
  means a change in ISO-Framework and a push there, which waits for your
  word.

## Known limits

- **Scrolling on the iPhone (December 21):** the phone knows an agent scrolls
  itself from codes it prints when it starts; if a long task's history was
  trimmed past them and the agent doesn't print them again when resized, a
  drag scrolls only the phone's own lines (not measured). A Mac on 0.6.0 or
  older still sends a flick's lines to a far host one by one.
- **Notifications on the iPhone (PN1, December 22):** none while the Mac sleeps
  or Noon is closed (a card then says "Not updated lately" after 20 minutes);
  before iOS 17.2 a card starts only from the open app; unpaired on the phone
  with the Mac out of reach, fixed-word alerts ("An agent finished") can still
  come until the Mac removes it; an app someone builds under another bundle ID
  needs its own server.
- **One task on both screens (PH15, December 21):** over a slow link, the
  phone laying itself out again can take the size back from someone typing
  on the Mac, until their next key; on the Mac, scrolling in a full-screen
  program without mouse support counts as typing (it sends arrow keys); a
  0.1.0 (1) phone app ignores the Mac's size.
- **Interruption checks (PH13, December 18):** a direct path lost
  mid-session falling back to the relay isn't checked automatically (both
  ends on one Mac; it needs a firewall rule); the checks need a network
  interface up; a phone killed without closing keeps a task's size until
  the 30 s rule lets it go.
- **Staying reachable (PH12, December 18):** a `bye` queued behind a busy
  terminal's output on a slow link can be lost as Noon quits (the phone
  then says the Mac isn't answering); "Keep this Mac awake" is checked on
  the phone sockets' timer, so a Mac unplugged is noticed within 10 s, and
  not at all if no phone's socket could be served.
- **Pairing over iroh (PH8–PH10, December 18):** a phone paired over SSH
  is forgotten when Noon starts (pair it again); the `authorized_keys`
  lines of another data folder's build (a Debug build's) stay until that
  build starts; the phone app needs
  `scripts/build-noon-link-xcframework.sh` (and Rust's iOS targets) before
  Xcode can build it; Intel simulators aren't built; the phone app's
  third-party notices (noon-link's crates for iOS) aren't written (before any
  distribution); the paired phones and the relay are two files, not written
  together; a
  phone presenting the code the instant it's cancelled or expires believes
  it paired (it's refused with words next time); a PH1–PH7 build on the
  same data folder drops the phones paired over iroh; a relay change waits
  up to 3 s for connected phones to confirm.
- **A task's added files (EM1, December 1):** they sit after their
  frame's own files, so a folder holding both is two bands; a new folder
  gets no frame of its own (its owner's frame, else the repository's) until
  the next map after a merge; each change in the list of added paths lays
  the whole map out again (a few hundred ms on a 250,000-file base, not
  measured); after a merge the task's added tiles can vanish for the
  moment between its overlay recomputing and the new base being read; a
  task the app doesn't list (archived) adds nothing; an empty project
  folder no longer offers Show Structure.
- **Open source (November 30):** 0.5.1 and older still say "All rights
  reserved" in About and in Help's Terms (0.6.0 says Apache-2.0). Commits
  before `42c0d20e` carry the old LICENSE file.
- **Merged on GitHub (OG8, November 23):** read from the remote-tracking
  ref, which Noon fetches while a pushed task waits (at most five minutes
  apart, longer after failures). Missed until your own Fetch: a remote branch
  deleted right after its merge, when Noon didn't see the push (Git before
  2.54, your own Trace2 target, a runtime restarted in between). With a
  custom merge driver a squash-merged task is fetched for until archived. Only a
  merge commit or fast-forward is recognised, not a squash or rebase on
  GitHub (its commits are new); only the upstream of the branch the
  project's folder has checked out; a task's own work is read from its
  branch's newest 64 reflog entries (with no reflog, ancestry alone).

- **Telling a task what it took (OG2; MG4, December 22):** a task told of a
  merge before it took it isn't told again after undoing it (told once). A
  branch with no loose ref (packed, a reftable) isn't held back while it is
  read, so the call that merged `main` there can still be told its copy is old.
- **Questions as sheets (OG5, November 21):** with no window to attach to,
  or a stack of sheets deeper than eight, a question is still a modal
  dialog (`runModal()`), which holds the window while it's open; the front
  window is chosen by stacking order, so one brought forward during a
  wait (Help, Settings) gets the question.
- **Landing (OG4, November 21):** `scripts/land.sh` needs origin
  reachable (it fetches origin's `main` first; offline it refuses and
  changes nothing).
- **Git older than 2.54 (OG2, OG3; RC19's Linux tier):** Noon reads Trace2
  from Git 2.54 on, so on a host with older Git (Debian 12: 2.39) what Git
  writes in a task's workspace still counts as the agent's edits.
- **What Git writes (OG3, November 21):** not seen as Git's (so still an
  edit): Git under your own Trace2 target, a command whose start event is
  over the trace socket's 2 KiB limit (a very long command line), a command
  started while 256 others run, Git in a task's copy of
  another project, and another program writing during the command and its
  500 ms settle. A lost end of Noon's own hold silences the watcher up to
  310 s (needs a stalled supervisor).
- **Merges made outside Noon (OG1, November 21):** seen only on the branch
  the project's folder has checked out; a squash or rebase landing isn't
  recognised (its commits are new); a task whose commits were made on a
  detached HEAD and then fast-forwarded into its branch, landed by a pull
  that doesn't name it, isn't either; the branch moving without a task
  landing (your own commit, others' work pulled) tells running tasks
  nothing; a look waits while any of Noon's own merges runs; the first
  look comes 10 s after the runtime starts (a landing made while Noon was
  closed is recorded then); a power cut while it writes
  `branches-seen-v1.json` can make every branch first seen once, missing a
  landing made meanwhile.

- **The terminal panel (T1, November 21):** the panel shows only beside the
  map and files (Focus Details hides it with them); the terminals list is
  polled every 1.5 s while some show, so a shell's exit shows within that;
  a new terminal starts at 80 × 24 until its first layout sends the
  panel's size; output past the newest 1 MiB (or 8,192 chunks) is dropped
  for a terminal not on screen; the emulator's text isn't drawn in
  off-screen renders; the SSH fixture wasn't run; a close that times out
  on a busy runtime says "Couldn't close the terminal" and its tab can
  come back for one list.
- **Find in Files (FF1, November 20):** a match never spans lines; files
  over 8 MB, binary files (a NUL byte) and ignored files aren't searched;
  opening a result near the end of a 2 MiB file lays the text out up to it
  first (about 0.2–0.5 s once, the review's measurement); clearing the field
  stops a search on the computer it runs on (a search on another computer
  ends by its own bounds).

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
- **The map at any zoom (MZ, November 13):** no lines between projects
  (the code graph is per project); a map past the layout's 1,990 boxes
  leaves out its smallest systems (`maxWholeNodes`), said in Map
  coverage; the thresholds are tuned on three maps and one pane size.
  Tokens never cross computers: an agent can't touch another computer's
  files.
- **Index updates (PL26):** after an update that reads files differently,
  projects aren't rebuilt in map order (the ones on the map first), and the
  swap is measured on fixtures only, not on cal.com.
- **Automatic freeing (PL13):** work contained only on the remote (a squash
  or rebase merge not yet in the local branch) isn't freed by itself, since
  the cleanup's proof is local ancestry; the SSH fixture wasn't run.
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
- **Login shell after a kill (December 22):** when the runtime is killed
  outright (SIGKILL), a profile that itself hangs keeps its shell until the
  profile ends; no runtime is left to stop it.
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
- **The app's own files beside its card (OG7, AM3):** on Noon's map of
  this repository, `AtlasApp.swift`, `Info.plist`, the assets and
  `Resources/elk` are in an `Atlas` folder group beside the `atlas` card (a
  folder holding synchronized folders belongs to no target).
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
  running), macOS and Windows hosts, automatic task
  decomposition, test-result ingestion.
- Accounts, billing.
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md; check the branch and `git status`, and
   preserve edits you didn't make.
2. Do the user's newer request, else the first open item in **Next**.
   Check the model (AGENTS.md's model check) against the item's tag. Define
   the result and its checks, implement on a task branch, run the affected
   checks and a private Debug build, and get one fresh review.
3. Then take `main` (`git merge main`) and make the task's last commit,
   documentation only: **State**, **Next**, **Waiting on the user** and
   **Known limits** here (replace what changed, keep finished detail in
   commit messages, don't append history). Land with `scripts/land.sh`: it
   fast-forwards and pushes `main` and moves the Xcode Play folder
   (CLAUDE.md); report what it says blocks.
