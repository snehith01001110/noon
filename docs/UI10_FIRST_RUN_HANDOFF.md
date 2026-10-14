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
rows combine their name and status. It scrolls at the minimum window size.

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

REVIEW_PENDING
