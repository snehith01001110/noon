# UI19 — decoding off the main actor, pausing while hidden, terminal memory

The third audit (October 14) found one more major and four minors in where
the app does its work.

## Result

- **Polled replies are prepared off the main actor** (major).
  - **Before:** each inspection reply was encoded on the main actor to
    measure its cache cost, then encoded and decoded again to its type. For a
    2,000-file change list that took about 11 ms, every 3 s while a task ran.
  - **Now:** `InspectionReply.prepare` (a detached task in the queue's job)
    computes the cost and decodes changes and diffs before the result
    reaches the main actor. `receive` uses them and falls back to decoding
    for other kinds.
- **Terminal output pages are decoded off the main actor.** This applies to
  every open terminal, up to 10 times a second (about 1 ms per full page).
- **Removing a running task** waits for it to stop with `client.snapshot()`,
  which decodes off the main actor, instead of decoding up to 100 snapshots
  on it.
- **Background reads pause while no Atlas window is on screen** (closed,
  minimized or fully covered), checked through `InspectionCoordinator.isPresented`:
  - the per-project changes, graph and map polls stop;
  - the selected file's diff also stops while the details pane is hidden;
  - the store's snapshot, activity, recovery and map-status reads continue,
    so the menu bar's running-task count and merge polling continue too.
- **Terminal scrollback** is 5,000 lines, down from 10,000: about 20 MiB per
  wide terminal instead of 41 MiB, kept for each running task. The runtime
  keeps 1 MiB of output per task for reattaching.

## Checks

- Core 226; Terminal 26.
- The inspection-coordinator harness, including against the real runtime:
  55 PASS, among them the nine-project eviction and the three-project,
  eight-PTY queue. The session-inspector, graph-shell and layout-workspace
  harnesses pass.
- The private Debug build succeeds.

## User-owned checks (pending)

- After the window was closed or minimized, reopening it shows current
  changes within a few seconds.
- A long-running agent's terminal scrolls back 5,000 lines.

## Review

One light fresh review of `95186c8`: **PASS**, with no blockers or majors.
- Ordering, generations, slots and error paths are unchanged.
- Terminal pages stay serial.
- `isPresented` excludes the menu bar and About panel.
- Nothing is stranded while hidden.

**Its notes, applied:**
- the queue's doc comment is back on `InspectionQueue`;
- `ARCHITECTURE.md` says 5,000 lines;
- the handoff's continuing reads are worded exactly;
- a harness case now checks that background reads pause with no window and
  resume when one shows.

**Confirmation** (`a5825a4`): **PASS**.
- 55 harness cases pass against the real runtime.
- Removing the pause guard makes the new case fail, as it should.

**Integrated:** merge `MERGE_UI17_19`.
