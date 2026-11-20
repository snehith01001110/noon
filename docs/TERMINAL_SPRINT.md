# The terminal sprint (TP0–TP8)

Written on November 19, 2026, at the user's request ("make a plan after
thorough review to improve the performance of the terminal"), after their
report: on the work laptop, over SSH, Noon stayed responsive but its
terminal was very slow, typing included, while VS Code's terminal on the
same link was fine; locally Noon is fine. Approved by the user the same day
(plan `~/.claude/plans/make-a-plan-after-jaunty-pike.md`).

**Executor and reviewer: [Opus 5.5 or Fable 5.2, high+]**, each ticket
reviewed by one fresh Opus-or-stronger subagent (AGENTS.md).

## Status (updated November 20: done; the full regression runs with the next release)

- **TP0** (measure and reproduce): `runtime.health`, the slow-commit test
  hook, `scripts/measure_remote_echo.py`; the "Today" column below is
  measured (`build/TP0/before.md`). With 20 ms commits and four noisy
  agents, an echo takes 10 s (p50 9.8 s), the user's report reproduced;
  with 100 ms commits one echo took 38 s. Whole-map reads add about 10 ms
  at 20,000 files: TP6 isn't needed on this evidence.
- **TP1** (output served from memory, stored a tick later in one relaxed
  transaction; `output_ring.rs`, `durability.rs`): alone, an echo no longer
  waits for the disk (100 ms commits: p95 208 → 105 ms); with four noisy
  agents and 20 ms commits, p95 11.8 s → 0.74 s. The rest is the agents'
  own records, still synced (40/s): TP3. Every reply goes through an
  outbox, so a client reading slowly no longer ends the runtime (twenty
  large pages did); a synced write follows relaxed ones within 5 s. `build/TP1/after.md`; `scripts/test_output_ring.py`.
- **TP3** (done before TP2: TP1's numbers showed the agents' own records,
  synced at 40/s, were what remained): work records (watcher edits, Git
  observations, hook reports) written in batches every 200 ms
  (`server/journal.rs`), relaxed; an agent's state and title relaxed and
  not written when unchanged. Four noisy agents over SSH: echo p95 92 ms
  with 20 ms commits (TP0: 11.8 s) and 97 ms with 100 ms (TP0: a
  collapse); synced commits 0.6/s, relaxed 8.8/s (`build/TP3/`). TP2 next:
  TP3's numbers leave little for it (the loop's commits are relaxed and
  few); measure before building it.
- **TP5** (the app's side of a key): up to eight `session.input` requests
  in flight (two before), so a fast typist's later keys don't wait a round
  trip; the reply reader and the client's state and write queues at
  user-initiated priority; a page decoded off the main actor and handed to
  it once. Not done: SwiftTerm's 150 ms "draw at once" window (a vendored
  constant, at most a frame's delay when the round trip is longer) and
  performance reports split by computer (FOLLOW_UPS).
- **TP4** (the supervisor without its sleep; the PTY reader moved to
  `supervisor/terminal.rs`): its loop waits for the PTY's next read or the
  runtime's next control instead of sleeping 10 ms a pass. Local echo
  median 17 ms → 0.4 ms (`test_runtime_health`; `test_output_wait` 18–27 →
  1 ms). Under a flood (`yes`) it delivers 2.5× the output (1.2 → 3.0 MB/s)
  for the same CPU per megabyte; idle and redraw CPU unchanged
  (`build/TP4/flood-cpu.txt`). Not done: the `/proc` scans on their own
  thread (Stop's PL22 look must stay before any signal; FOLLOW_UPS).
- **TP2** (output stored off the loop): not built. After TP3 the loop
  makes about nine relaxed commits a second and no synced ones under four
  noisy agents; a host's `runtime.health` (TP7 shows it) decides whether a
  slow network drive makes even those slow.
- **TP6** (a second channel for terminal traffic): not built. Whole-map
  reads add about 10 ms to an echo at 20,000 files (TP0).
- **TP7** (Noon says when a computer's disk is the problem): not built.
  After TP1, TP3 and TP4 the disk no longer reaches typing, so a warning
  would mislead; `runtime.health`'s file system and fsync times are in
  Save Diagnostics for support. Say if it should still be shown.
- **TP8** (heavy output and many tasks on the Mac): waits for a Release
  performance report (the SP0 routine).

## For the executor: how to work these tickets

AGENTS.md holds the rules; SSH_SPRINT.md's "For the executor" holds the
Linux and fixture rules (static musl helpers, `scripts/ssh_container_fixture.py`,
no real host of the user's). This sprint adds:

- **Measure before and after with the same options.** Every ticket that
  claims speed puts `measure_remote_latency.py` (and, from TP0,
  `runtime.health`) numbers in its commit and `build/TP<N>/`.
- **Persistence and lifecycle.** TP1–TP4 change when output and records
  reach the disk and how the supervisor runs: each includes kill-and-restart,
  two helper versions on one data folder, a client that stops reading, Stop
  during a flood, and 20 tasks streaming.
- **Compatibility both ways.** A new app meets an old helper for hours (a
  host's helper is replaced only when it runs no task) and an old app can
  meet a new helper. New behaviour sits behind a capability
  (`Runtime/src/capabilities.rs`, then `scripts/generate_capabilities.py`);
  the database keeps `user_version` 5.
- **Words.** The user sees "Noon's helper" and the computer's name, never
  "runtime", "fsync" or "WAL".

## What the review found

1. **Every echo is saved to disk before it is served, on the helper's one
   loop.** `session.output` reads only the database; each batch of output
   is its own transaction with a full fsync (`database.rs:222–228`, `:665`,
   `server/output.rs`). Measured on this Mac: 0.04 ms a save as macOS
   saves, 3 ms with a real flush (what Linux does); far more on a network
   home folder, where SQLite's documentation says WAL isn't meant to run.
   Every hook record, watcher edit, Git observation and agent state flip is
   another fsync on the same loop (`server.rs:2536–2592`), each forcing an
   output save first (`:2377`).
2. **The supervisor sleeps 10 ms each pass** (`supervisor.rs:985`): every
   key and every echo waits up to 10 ms; on Linux the same thread scans
   `/proc` every 0.5 s and 5 s (`stop_tree.rs`).
3. **The app sends a third key only after the helper answers one of the
   first two** (`TerminalPresentation.swift:135`), reads replies on a
   utility-priority thread (`RuntimeClient.swift:205`) and hops to the main
   thread twice a page.
4. **Everything for a host shares one stream**: an echo waits behind a
   6 MB map page (`listen.rs:312–338`).
5. **Nothing measures it**: SH7 measured a fast disk and a lone `cat`;
   there is no loop timing and no slow-disk hook.

**Principle.** Nothing between a key and its echo waits for a disk. The
helper's loop makes a small, bounded number of saves a second however many
agents run.

## Bars

| Measure (fixture unless said) | Today | Target |
| --- | --- | --- |
| Echo p95, 80 ms RTT, fast disk | RTT + 26 ms (106 ms) | RTT + 15 ms; TP3: RTT + 25 (105 ms) |
| Echo p95, 80 ms RTT, 20 ms commits, 4 noisy agents | 11.8 s (collapsed; 100 ms commits: none) | RTT + 20 ms; TP3: 92 ms (100 ms commits: 97 ms) |
| Synced commits on the helper's loop, 4 noisy agents | 120/s | ≤ 10/s; TP3: 0.6/s |
| Relaxed commits on the loop, 4 noisy agents | one per event | ≤ 10/s; TP3: 8.8/s |
| A request's wait in the loop's queue, p95 (100 ms commits, alone) | 21 ms | ≤ 5 ms; TP1: 0.22 ms |
| Local echo (`test_output_wait.py`) | 18–27 ms | p50 ≤ 8 ms, p95 ≤ 15 ms; TP4: 1 ms |
| Third key in a burst at 200 ms RTT | held ≤ 1 RTT | sent within 5 ms; TP5: up to the eighth sent at once |
| Echo behind whole-map reads, 80 ms RTT (20,000 files) | +10 ms (116 ms) | ≤ 50 ms extra |

## Decisions taken for the user (say if any should change)

- **What a crash can lose.** A clean stop loses nothing, as now. A helper
  killed outright loses up to about a quarter second of terminal output
  (today 40 ms). A power cut on that computer can lose about the last five
  seconds of terminal output and activity records. Task records,
  workspaces, merges and cleanups keep today's full durability.
- **No typing prediction.** VS Code and mosh show keys before the far side
  confirms them; both turn it off in full-screen programs, which Claude
  Code and Codex are, and it has a history of display glitches.
- **Noon's data stays where it is.** If TP0 shows a network drive is slow
  even without fsync, choosing another folder on that computer is a
  separate decision for the user.
- **No database or protocol break.**

## TP0: measure it and reproduce it

**Goal.** One read says where a slow helper turn went; the fixture
reproduces a slow disk and noisy agents.

**Steps.**
1. `Runtime/src/server/health.rs`: atomics for queue delay (request and
   event, stamped at enqueue: `server.rs` request delivery and the
   supervisor reader), loop-turn time (handler and tail apart), commits and
   their duration (SQLite `commit_hook` stamps, `wal_hook` measures; the
   `hooks` feature is on). A `wal_hook` replaces autocheckpoint, so it
   checkpoints PASSIVE at 1,000 frames itself. A rate-limited slow-turn
   line (≥ 100 ms) in the runtime log.
2. At start, off the loop: the data folder's file-system type and five
   timed fsyncs of a scratch file there.
3. `runtime.health` (capability `runtime_health_v1`, on `handle`'s
   no-flush list), and Save Diagnostics includes it.
4. Debug only: `ATLAS_TEST_COMMIT_DELAY_MS` sleeps in the WAL hook while
   the connection is FULL (where a real fsync would be).
5. `scripts/measure_remote_latency.py`: `--commit-delay MS` (needs a Linux
   debug helper), `--noisy N` (stand-in agents flooding and redrawing while
   typing), `--behind-map`; health numbers in its report.

**Checks.** Health unit tests; a local run of the echo test with and
without the delay; `verify.sh fast`; Debug build. **Size.** M.
**Docs.** PROTOCOL.md (`runtime.health`), ARCHITECTURE.md.
**Probe:** does the hook still checkpoint; are hook counters safe with
several connections; does `runtime.health` itself cause a flush.

## TP1: output served from memory

**Goal.** An echo is served from memory; the loop's output saves become
one unsynced transaction per tick.

**Steps.**
1. `Runtime/src/output_ring.rs`: per running task the newest 1 MiB as
   `(seq, bytes)` chunks; `page(after)` gives `db.output`'s exact shape. A
   task with a ring is served only from it; others keep the database path.
2. `Event::Output` appends and answers the waiting poll directly: at once
   after a quiet moment, then at most once per 16 ms per task.
3. `seq` is one counter for all tasks. At open, reserve ahead in
   `sqlite_sequence` (2^20, renewed at half) so a served number is never
   reused after a crash.
4. Replies through a loop-owned outbox instead of `try_send(...)?`, which
   today ends the runtime when the reply channel is full.
5. One save per tick (100–250 ms) for all tasks with explicit `seq`, under a
   `relaxed()` guard (NORMAL for that transaction, FULL restored on drop).
   Remove the flushes at `server.rs:271`, `:283`, `:2377`; keep a drain
   before delete, shutdown and idle exit.

**Checks.** Ring/database page parity; kill mid-tick and restart (no
served `seq` reused); `test_output_wait.py` (saves per second instead of
chunks per second), `test_runtime.py`, `test_terminal_shutdown.py`,
`test_listen.py`, `test_remote_host.py`. **Size.** M. **Docs.** PROTOCOL.md
`session.output`, ARCHITECTURE.md "Terminals and output", WORKTABLE Known
limits. **Probe:** can a served `seq` recur; can a slow client end the
runtime; can delete race the save.

## TP2: output stored off the loop

**Goal.** Output saves leave the loop.

**Steps.** A storage thread with its own NORMAL connection takes batches
over a 2-slot channel (a full channel skips a tick) and acknowledges with
`Message::Stored`; a ring of an ended task is dropped only after its last
chunk is acknowledged; a store error is logged and retried. The thread
runs PASSIVE checkpoints.

**Checks.** As TP1, plus loop commits under `--noisy 8`. **Size.** M.

## TP3: the loop's other saves

**Goal.** ≤ 10 unsynced commits a second on the loop under 8 noisy agents,
besides lifecycle.

**Steps.**
1. Skip `save_session` when nothing changed (it commits and inserts an
   event for a repeated state).
2. `relaxed()` for activity, agent-state flips and titles; FULL stays for
   start, prepared, resume, stop, exit, delete, archive, projects, drafts,
   settings (merge, cleanup, adoption and reconciliation keep their own
   FULL connections).
3. A write-behind buffer for hook, watcher and Git observations (one
   transaction per 100 ms or 64 records), flushed where output was flushed
   before, so journal order and foreign keys hold.
4. `activity::append`'s whole-journal window query becomes cached counts;
   `refuse_copy` skips its parse for a task with a runner; the loop's tail
   runs at most every 10 ms.

Not done (unsound): one transaction around unrelated requests; a cached
snapshot. **Checks.** Activity and presence suites with the buffer at its
longest delay; kill-and-restart journal test. **Size.** M.

## TP4: the supervisor without its sleep

**Goal.** Input reaches the PTY and echo leaves within about 1 ms; no
`/proc` scan on that thread.

**Steps.** A wake channel replaces `sleep(10 ms)`; output leaves at once
after 4 ms quiet, else merged; the `/proc` scans move to a scanner thread
(`Record::look` split into gather and merge), the main thread stays the
only emitter, and Stop still looks before any signal (PL22).

**Checks.** `test_terminal_shutdown.py`, `test_stop_tree.py`,
`test_terminal_busy.py`, the stop-tree unit tests. **Size.** S–M; its own
worktree, beside TP1–TP3.

## TP5: the app's side of a key

**Steps.** Up to 8 input chunks in flight; the reply reader and client
queues at user-initiated priority; one main-thread hop per page; SwiftTerm's
150 ms "draw the echo at once" window scales with the measured echo time;
performance reports split typing by computer and include the helper's
health. **Checks.** `Terminal` and `Core` tests, `measure_terminal_path.sh`.
**Size.** S–M.

## TP6: an echo never waits behind a big reply (only if TP0's numbers say)

A second channel over the same SSH connection for terminal traffic
(`attach --role terminal`, capability `terminal_channel_v1`); old helpers
keep one stream. **Size.** M–L.

## TP7: Noon says when a computer's disk is the problem

The host's row and Help say "Noon's folder on <host> is on a network
drive; saving is slow there", from `runtime.health`; numbers in Save
Diagnostics. **Size.** S.

## TP8: heavy output and many tasks on the Mac (only from a Release report)

Candidates: hidden terminals still schedule drawing and accessibility
posts; synchronized-output frames redraw the whole screen; one page per
round trip caps output at 256 KiB per RTT.

## Order

TP0 → TP1 → TP2 → TP3, TP4 beside them; then TP5, TP7; TP6 and TP8 only
if their numbers say so.

`scripts/test_runtime_health.py` joins `scripts/linux/suites.txt` once it
has passed in the Linux tier (run at the sprint's end).

## Done when

The bars are measured numbers or recorded misses; `verify.sh runtime`,
`app`, `remote` and the Linux tier exit 0; the docs say the new durability;
the user's typing check from Play and, after a release, on the work machine.
