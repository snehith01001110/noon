# UI7 — Reconnect: handoff

**Result:** when Atlas loses its task service, the toolbar and the map offer
**Reconnect** instead of requiring a restart of the app.

## How it works

- **`AtlasStore.reconnect()`:**
  - **If the old connection is still open** (the poll loop ended over an
    app-side error, with the runtime alive), it reuses that client.
    Reconnecting never stops the runtime: a runtime `shutdown` would stop
    every running agent.
  - **If it is closed** (the process exited or was terminated, for example by
    the 120 s watchdog), it drops that connection's terminal views and starts
    a new runtime on the same data folder. Up to 3 retries, 1 s apart, give
    the previous process time to release the folder lock.
- **What stays:** the window layout, map storage, selection and the legacy
  import are first-launch only, so they are not reset. The runtime restores
  its own projects, sessions and history.
- **`InspectionCoordinator.start(client:)`** cancels the previous
  connection's loop before starting a new one.
- **`RuntimeClient.isConnected()`** is new.
- **The UI:**
  - the toolbar's "Disconnected" label is now a Reconnect button, showing
    Reconnecting… while it works;
  - the canvas's not-connected state has a Reconnect button;
  - the lost-connection explanations say to click Reconnect.

## Checks

- The private Debug build succeeds.
- Core 222.

## User checks (pending)

Quit `atlas-runtime` from Activity Monitor while Atlas is open, then click
Reconnect. The task list, map and history come back, and no workspace
changes.

## Review

One light fresh review of `6f85dd3` confirmed the safety property:
Reconnect never stops a live runtime or its agents, and two runtimes can't
share a data folder (the runtime's `flock`).

It found 1 major: Reconnect was offered and accepted while the first
connection was still starting. The cancelled attempt kept writing state, so
Atlas could end up "connected" with no poll loop.

**Repaired at the stack's tip:**
- **No overlap:** a published `connecting` flag covers each attempt (from
  UI10's repair). `reconnect()` refuses while connecting, and the toolbar's
  Reconnect is disabled meanwhile.
- **Generation-safe `connect`:**
  - each attempt takes a generation number, and after every await
    (handshake, tools, capabilities) and in its error handlers, an attempt
    that is no longer current returns without writing shared state;
  - a runtime it started itself is released, and so terminated;
  - a reused live client is kept.
- **Minor findings, also fixed:**
  - retries span about 6 s, since a stopped runtime can take up to 5 s to
    release the folder;
  - quitting during a reconnect is re-checked after the connection probe.

**After:** the private Debug build succeeds; Core 222.

**Confirmation:** **PASS**. No overlap is left: a running attempt can only be cancelled by shutdown, and every other exit clears `connecting`. A reused client is never released.

**Integrated:** merge `MERGE_UI_STACK`.
