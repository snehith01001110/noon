# The SSH typing sprint (ST0–ST9)

Written on November 23, 2026, at the user's request: "even with the 0.5.0
release, the ssh terminal input is super laggy … it is unusable when its
being used through ssh currently … review this issue and make a plan."
Nothing is started.

**Executor and reviewer: [Opus 5.5 or Fable 5.2, high+]**, one fresh
Opus-or-stronger review per ticket (AGENTS.md). Written by Fable 5.2 at
high effort (session metadata). Line numbers are as of `aa09c3bd`.

## What the user gets

Typing in a task's terminal, or in one of Noon's own terminals, on a
computer reached over SSH feels like typing in `ssh` itself: the echo
comes about one network round trip after the key, whatever the agents on
that computer are doing. When it can't (the computer's helper is older
than Noon, its disk is slow), Noon says so where the user types and says
what to do.

**The bars** (ST1 measures them; ST9 holds them), typing 8 keys a second
in one task's terminal for 30 s, with 4 agents redrawing and 20 idle tasks
on the host, through the app's own client:

| Link | Echo p95 | Echo max |
| --- | --- | --- |
| 80 ms round trip, no limit | 130 ms | 300 ms |
| 80 ms round trip, 5 Mbit/s | 150 ms | 400 ms |
| 200 ms round trip, 5 Mbit/s | 280 ms | 600 ms |
| 80 ms round trip, 1 Mbit/s | 200 ms | 600 ms |

Plain `ssh` to the same fixture is measured beside each row; a bar is also
missed when Noon's p95 is more than 60 ms over `ssh`'s.

## What is known (November 23)

Not reproduced: the Mac this was written on has no SSH hosts in Noon, so
the user's own connection wasn't measured. From the code and one probe:

1. **0.5.0's fix lives in the host's runtime, and the host may not have
   it.** The helper is replaced only when the host is idle
   (`HostConnection.updateHelperIfIdle`, Core `HostConnection.swift:203`;
   `Server::refused_shutdown`, `Runtime/src/server/hosting.rs:26`): no
   runner at all (`busy_work` counts `self.runners.len()`, so an agent
   sitting at its prompt counts) and none of Noon's own terminals open
   there. A user who keeps agents open on the host never gets the new
   helper. The old runtime is the one measured at 11.8 s p95 an echo with
   busy agents and a 20 ms disk. Noon says it only in the host's status
   line ("Noon's helper on … updates when its N tasks end",
   `HostServices.swift:260`).
2. **The 92 ms figure couldn't show a real connection's problems.**
   `measure_remote_echo.py` got its 80 ms from a local relay
   (`ssh_network_proxy.py`, which acknowledges bytes on the loopback and
   has no bandwidth limit), typed one character and waited for its echo,
   and used a Python client, not the app's.
3. **Everything shares one stream.** One `attach` channel per host
   carries every request and reply in order. On it, each second: the whole
   snapshot (`RuntimeConnection.swift:117`; about 0.85 KiB a task, 88 KiB
   for this Mac's 105 tasks), every running task's terminal output whether
   shown or not (PF3's hidden presentations keep their held polls), Changes
   every 3 s a visible row, activity, maps. A reply of several hundred KiB
   ahead of an echo delays it by its transfer time: 1 MiB at 5 Mbit/s is
   1.6 s.
4. **Output is asked for a page at a time.** The app sends the next
   `session.output` only after the last page arrived
   (`TerminalPresentation.swift:262`), so an echo produced while a page is
   on its way waits for the next request: up to two round trips, not one.
5. **Noon's own terminals have no lane.** `RuntimeClient.submit` holds
   `session.output` polls outside its 32-request bound and never refuses
   `session.input` (`RuntimeClient.swift:346`, `:362`, `:365`, `:495`);
   `terminal.output` and `terminal.input` (T1) get neither, so under load
   a key in a terminal-panel shell is refused and retried 100 ms later.
6. **The host's loop still touches its disk around a key.**
   `session.input` runs `refuse_copy`, a database read
   (`server/copying.rs:275`); every request that isn't a terminal one runs
   `flush_all_output` first, which writes the waiting journal batch
   (`server.rs:312`, `server/output.rs:77`); the snapshot each second does
   the same. On a network home folder each is a wait the next key sits
   behind. The terminal sprint left TP2, TP6 and TP7 for "when a host's
   `runtime.health` shows the need".

**Ruled out by the probe** (`ssh -vv` against the container fixture, with
Noon's own options): the master sets `TCP_NODELAY` ("fd 3 setting
TCP_NODELAY"), so Nagle's algorithm isn't holding keys on the Mac; OpenSSH
10.3's default `IPQoS` for a session without a terminal is the system's
(`ef cs0`), so Noon's traffic isn't marked low priority. The helper's
`attach` relay copies bytes straight through (`listen.rs`, `relay`).

**What the fixture can and can't do** (the user's question, November 23:
"sign up for a free host or make one and reproduce"): the repository's
private container host (`ssh_container_fixture.py`, a made-up account and
key) is the made one. Its kernel (Apple's, 6.18) has no `netem` or `tbf`
("Specified qdisc kind is unknown"), and macOS's own shaper needs `sudo`,
so real delayed TCP isn't available here unattended. The relay can model
delay, a bandwidth limit with real backpressure and stalls (ST1 adds the
last two); it can't model packet loss on Wi-Fi. A hosted server would add
a real path; signing up for one is the user's (an account, a card).

## Order

ST0 is the user's and blocks nothing. ST1 first: every later ticket is
kept, cut or reordered by its numbers, and none starts before ST1's table
exists. ST2 and ST8 don't depend on the numbers (they are true whatever
ST1 says) and may go beside it.

| Ticket | Result | Needs |
| --- | --- | --- |
| ST0 | What the user's own host says (theirs, five minutes) | — |
| ST1 | A measurement that can fail | — |
| ST2 | An out-of-date helper is said where you type, and updates on a click | — |
| ST8 | Noon's own terminals get the lanes task terminals have | — |
| ST3 | Typing has its own channel | ST1 |
| ST4 | Hidden terminals on a host stop streaming | ST1 |
| ST5 | Output keeps coming without being asked again | ST1 |
| ST6 | A snapshot that didn't change is a few bytes | ST1 |
| ST7 | Nothing around a key waits for the host's disk | ST1 |
| ST9 | The bars hold; docs; the user's acceptance | all kept |

## Decisions taken for the user

Say if any should change; each is the smallest thing that keeps Noon's
rules.

1. **Noon never stops a task to update a helper.** ST2 adds a button that
   does, after naming the tasks it will stop (they can be resumed).
2. **A hidden terminal on a host catches up when shown** (ST4): the first
   frame after switching to it takes one round trip there. Local tasks
   keep PF3 as it is.
3. **No typing prediction** (the November 20 decision stands). If ST1
   shows the bars are met and a 200 ms link still feels slow, that is the
   time to ask again.
4. **No second SSH connection.** A second login could prompt again; ST3
   opens a second channel on the same connection.
5. **A hosted test server stays optional.** If the user makes one and adds
   it to `~/.ssh/config`, ST1's harness takes its alias
   (`--host <alias>`); nothing is installed there but Noon's helper in a
   scratch folder, removed after.

## ST0. What the user's own host says

**Theirs.** On the computer where typing is slow, with Noon connected to
the host:

1. The host's status line. "Noon's helper on … updates when …" means the
   host still runs the old runtime: stop that host's tasks, close its Noon
   terminals, reconnect, and type again.
2. If it says "Connected" and typing is still slow: Help → Troubleshooting
   → Save Diagnostics while it is slow. The file holds the helper's build
   and its `runtime.health` (queue waits, turns, commits, the disk's
   speed: `AtlasStore+Diagnostics.swift:66`); the performance report beside
   it holds the app's own keystroke timings (`keystrokeSent`,
   `keystrokeOutput`, `keystrokeDrawn`, `PerformanceLog.swift:77`). Key to
   sent is the network and the host's queue; sent to output is the host;
   output to drawn is the Mac.

Record what it says in the worktable. If 1 was the cause, ST2 becomes the
first fix to ship and ST3–ST7 follow only as ST1's numbers ask.

## ST1. A measurement that can fail

**Result:** one command prints, for each row of a scenario table, echo
p50/p95/max through the app's own client beside plain `ssh`'s, the bytes a
second on the wire by request kind, and the host's `runtime.health`; it
exits non-zero when a bar is missed. Today's `main` must miss at least one
bar in a scenario with a bandwidth limit or the ticket hasn't modelled the
problem (say so and stop: then ST0's evidence leads).

**How:**
- `scripts/ssh_network_proxy.py`: a rate limit each way (a token bucket
  and a bounded queue, 64 KiB; a full queue stops reading, so the sender
  feels real backpressure), and `stall(ms)` (nothing forwarded, then a
  burst: a loss recovery's shape). `test_ssh_network_proxy.py` covers
  both.
- `scripts/measure_ssh_typing.swift` (+ `.sh`), built as
  `measure_terminal_path.swift` is: a `RuntimeClient` over the real `ssh`
  master and channel (`SSHConnectionSupport`'s arguments), the
  connection's one-second snapshot, a `TerminalPresentation` for every
  running task (hidden ones poll as in the app), and keys fed to one of
  them through `send(source:data:)` at 8 a second; timings from
  `PerformanceLog` (the app's own). Off-screen, no window shown.
- The host: the container fixture with the Linux helper built from the
  commit under test; agents are stand-ins replaying redraws at 20 KiB/s
  and 100 KiB/s each (`measure_remote_echo.py`'s `REDRAW`, paced); idle
  tasks are shells at a prompt. No real agent, account or key.
- Scenarios: the bars' four links × (4 agents + 20 idle tasks); one with
  100 archived tasks in the snapshot; one with `--commit-delay 20`; one
  with a 300 ms stall every 5 s; one with `Compression=yes`
  (`SSHConnectionConfiguration.compression`, off today); the Linux helper
  inside 0.4.3's ZIP (`build/RC18/`) once, as the reference for "the old
  helper".
- Plain `ssh -tt` to the same fixture through the same relay, typing the
  same keys, is each row's floor.
- `--host <alias>` runs the same client against a real host the user
  names (decision 5), in a scratch data folder.

**Checks:** the proxy's tests; the command run twice on `main` (the two
tables agree within 15 % at p95); the table and JSON in `build/ST1/`. One
fresh review of the harness: does it send what the app sends?

**Not in scope:** fixing anything.

## ST2. An out-of-date helper is said where you type, and updates on a click

**Result:** while a host's helper is older than Noon, every terminal on
that host shows one line above it: "This computer's helper is older than
Noon, so typing here is slower. It updates when its 3 tasks end. Update
Now…", and the host's row says the same. Update Now… names the running
tasks and Noon terminals it will end, and on confirm stops them, waits,
replaces the helper and reconnects; the tasks read stopped and can be
resumed. Nothing is stopped without the click.

**How:** `HostHelperUpdate.waiting(tasks:)` already reaches
`HostConnectionState` (`SSHConnectionSupport.swift:6`); carry the
refusal's `reason` and `count` (`tasks_running`, `terminals_running`) so
terminals are named too. The line is a view over the task inspector's
terminal and the terminal panel, driven by the task's connection. Update
Now: `session.stop` each active task and `terminal.close` each terminal on
that connection, wait for the snapshot to show none active (60 s), then
the existing `shutdown {if_idle}` path. A sheet, never `runModal()`
(OG5).

**Checks:** Core tests for the policy and the texts; the host harness
(`test_store_hosts.sh`) with an older helper build number: the line shows,
Update Now stops the fixture's shell tasks, the new helper answers, the
tasks resume; `render_screens.sh` gets a screen with the line. Data kept:
the tasks' workspaces and records are identical before and after.

**Left out:** handing running tasks to a new helper without stopping them
(the supervisors' watchdog ends them when the runtime dies; changing that
is its own design).

## ST8. Noon's own terminals get the lanes task terminals have

**Result:** a key typed in a terminal-panel shell on a host is never
refused for "Too many pending runtime requests", and its held poll doesn't
count against the client's 32.

**How:** in `RuntimeClient.submit`, `terminal.output` gets a poll key and
the held-poll treatment, `terminal.input` the input exemption
(`RuntimeClient.swift:346`, `:362`, `:365`, `:495`).

**Checks:** a Core RuntimeClient test: 32 pending requests, then
`terminal.input` and a waited `terminal.output` are both sent;
`test_terminal_panel_model.sh`.

## ST3. Typing has its own channel

**Kept if** ST1 shows an echo waiting behind another reply (the bandwidth
rows miss their bars while the unlimited row holds).

**Result:** keys, resizes and the shown terminal's output travel on a
second channel of the same SSH connection, so a map or a snapshot in
flight doesn't hold an echo.

**How:** `attach --lane terminal`: the runtime's `Clients`
(`listen.rs`) accepts one such connection beside the app's (today a
second client replaces the first), bound to it by a token the first
`hello` returns, and serves only `session.input`, `.resize`, `.interrupt`,
`.output` and `terminal.*` on it; capability `terminal_lane_v1`. The app
opens it with `SSHConnectionSupport.channel` when offered and gives it to
`RuntimeTerminalTransport`; without it, or when it drops, terminals use
the main channel as today. This is the terminal sprint's TP6.

**Checks:** Rust tests for the second client (bound, limited to those
methods, gone with the first); ST1's bandwidth rows before and after; the
reconnect, replaced-by-another-Mac and helper-update cases of
`test_remote_host.py`; a private Debug build.

## ST4. Hidden terminals on a host stop streaming

**Kept if** ST1's bytes a second show hidden terminals' output as a large
share on the limited rows.

**Result:** a task on a host whose terminal isn't shown costs no terminal
bytes; when shown it draws within one round trip of the switch.

**How:** `TerminalRegistry` pauses the output loop of a detached
presentation whose connection is a host's and resumes it on attach (the
cursor is kept; the runtime's ring holds the newest 1 MiB, and a
truncated page already draws "Earlier terminal output was trimmed").
Emulator replies to queries made while hidden aren't sent (they would be
late anyway): note it in Known limits. Local connections are unchanged.

**Checks:** Terminal package tests (a hidden remote presentation sends no
poll; shown, it catches up; a local one polls as before); ST1's tables.

## ST5. Output keeps coming without being asked again

**Kept if** ST1's unlimited rows sit nearer two round trips than one.

**Result:** an echo produced while a page is on its way doesn't wait for
the next request: p95 within 50 ms of one round trip while typing.

**How:** the app keeps two held polls for the shown terminal instead of
one. The second can't know its cursor, so `session.output` takes
`after: "next"`: the runtime answers it from where its last reply to this
connection for this task ended (kept per connection and task); capability
`output_next_v1`. Replies stay in order on the channel, bounded as today.
A push stream was considered and left out: it needs its own flow control.

**Checks:** Rust tests (no chunk served twice or skipped across the two
polls, after a truncation, after a reconnect); Terminal package tests;
ST1.

## ST6. A snapshot that didn't change is a few bytes

**Kept if** ST1's bytes a second show the snapshot above 10 % on a
limited row.

**Result:** on a host connection an unchanged snapshot costs one short
reply a second.

**How:** `snapshot {if_changed_since: <etag>}` answers `{unchanged: true}`
when the runtime's snapshot bytes hash the same; capability
`snapshot_etag_v1`; `RuntimeConnection.refresh` skips its apply then.

**Checks:** Rust and Core tests; the store's host harnesses; ST1.

## ST7. Nothing around a key waits for the host's disk

**Kept if** ST1's `--commit-delay` row misses its bar while the same row
without it holds, or ST0's `runtime.health` shows queue waits.

**Result:** a key's path through the runtime's loop reads and writes no
file, and Noon says when a computer's disk is the slow part.

**How:** `refuse_copy` answers from memory (the copies' ids are known when
they are made); `flush_all_output` runs only before the requests that read
what it writes (list them; today it is every request not named at
`server.rs:297`–`311`); the journal batch is written on its timer, not by each
snapshot, when nothing reads it through the loop. TP7: when
`runtime.health`'s commit p95 passes 50 ms, the host's row says "This
computer's disk is slow (… ms a write); terminals may lag."

**Checks:** Rust tests for each moved write's reader (nothing reads a
table before its batch is written: the data-preservation cases of TP1 and
TP3 rerun); `test_output_ring.py`, `test_runtime_health.py`; ST1's
commit-delay row; the Linux tier for those suites.

## ST9. The bars hold; docs; acceptance

- ST1's command joins `verify.sh` as its own tier (`ssh-typing`, run at
  release checkpoints with the Linux tier, not in `fast`).
- ARCHITECTURE.md ("Terminals and output"), PROTOCOL.md (each new
  capability), the checklist's Hosts over SSH rows, Known limits.
- A release only on the user's word; the helper reaches a host as ST2
  says.
- **Acceptance is the user's:** on their own host, typing in a task and in
  a terminal-panel shell with agents working; the performance report's
  keystroke timings recorded beside ST1's.

## Left out, with why

- **Typing prediction** (decision 3).
- **A UDP transport** (as mosh): a second protocol, a port to open, no
  `ssh` prompts to reuse.
- **Compression on by default:** measured in ST1; decided from its row.
- **Handing running tasks to a new helper** (ST2).
- **Wi-Fi loss:** not modelled here; ST1's stall row is its shape, and a
  real host (decision 5) its measure.
