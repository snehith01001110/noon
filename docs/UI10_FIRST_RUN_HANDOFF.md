# UI10 — first run: handoff

**Result:** before any project is added, the map area shows a short welcome
with three steps instead of a bare "Add Project…" prompt.

1. **Check your tools:**
   - Git with its version, or the problem;
   - Claude Code and Codex as "Ready", or each one's problem from UI2;
   - Install Command Line Tools when they are missing, and Rescan.

   While the task service is starting, it says so. After a failure, it
   offers Reconnect. The step is checked when Git and at least one agent are
   ready.
2. **Add a Git project:** what qualifies, and that the working files aren't
   touched until a task's changes are merged. "Add Project…" is enabled once
   the service is connected.
3. **Start a task:** New Task (⌘N); answering in the terminal; review and
   merge.

The view is accessible: each step reads as "Step n: title", and the tool
rows combine their name and status. It scrolls at the minimum window size, with the map's gesture surface unmounted while it shows.

**Also, from UI4's confirmation:**
- Add Project while disconnected now says to click Reconnect. "Still
  connecting" is used only before the first connection and during a
  reconnect.
- The project context menu's "Show Tasks" is title-cased.

## Checks

- The private Debug build succeeds.
- Core 222.

## User checks (pending)

Run with a fresh data folder (no projects): the three steps, Rescan, Add
Project… enabled after connecting, and the minimum window size.

## Review

One light fresh review of `65db381` found 3 majors, repaired at the stack's
tip.

1. **A failed connection showed "Starting…" forever** once its alert was
   dismissed, because the view decided by `runtimeError`.
   - **Now:** a published `connecting` flag is set while the first launch or
     a reconnect runs. The spinner shows only while connecting; otherwise the
     view shows "isn’t connected" with Reconnect.
   - Add Project says "still connecting" only while connecting, and "Click
     Reconnect" otherwise.
2. **Existing users would have seen the welcome on every launch** before
   their projects loaded, and after a failed start.
   - **Now:** a published `projectsLoaded` is set by the first snapshot. The
     welcome shows only when connected, loaded and with no projects.
   - Not connected shows the connecting or Reconnect state instead.
3. **The welcome couldn't scroll:** the map's gesture surface takes scroll
   and magnify events.
   - **Now:** the gesture surface isn't mounted while the welcome shows.

**Minor, also fixed:** a Git status from an older runtime reads "Not checked
by this version of Atlas".

**After:** the private Debug build succeeds; Core 222.

**Confirmation:** **PASS**.

Its notes were applied afterwards:
- `reconnect()` sets `connecting` at once;
- the toolbar's Reconnect is disabled while connecting;
- the "can't map projects" state waits for the projects to load;
- the welcome's unreachable not-connected branch is removed.

**Integrated:** merge `MERGE_UI_STACK`.
