# Queued tickets

The tickets written November 6, 2026 (N1–N11, UI1–UI11, the map's polish
sprint) have all landed; each one's result, checks and review are in
[HISTORY.md](HISTORY.md), and the worktable's State lists them. Their full
text is in Git (`git show 01d1db8:docs/TICKETS.md`). The sprints are
[SSH_SPRINT.md](SSH_SPRINT.md) and
[FOLDERS_SPEED_SPRINT.md](FOLDERS_SPEED_SPRINT.md) (both implemented,
waiting on the user's hands-on acceptance) and
[ACROSS_PROJECTS_SPRINT.md](ACROSS_PROJECTS_SPRINT.md) (XP0–XP11,
November 13: the map shows any set of projects, a token follows its agent
into any imported project, and a task can have its own copies of other
projects; implemented) and [MAP_ZOOM_SPRINT.md](MAP_ZOOM_SPRINT.md)
(MZ0–MZ12, landed November 14: boxes, text and connections shown properly
at any zoom) and [LAUNCH_SPRINT.md](LAUNCH_SPRINT.md) (PL0–PL28, planned
November 14: what a stranger needs before Noon is marketed; nothing
implemented); the worktable's Next says what is first.

## Open: one decision from UI11 (waiting on the user)

UI11 ("connections run between the frames, not across them", the user's
request of November 6) landed as UI11a–c. Its item 4 left one visible
change for the user to decide:

> Lines inside one frame are drawn only for the highlighted or selected
> tile. Otherwise a count shows on the frame. Showing only that count is a
> visible behaviour change, so put it under Waiting on the user as
> accepted pending, and keep it behind a constant that's easy to revert.

MAP_ZOOM_SPRINT.md's MZ8 answers this more broadly and has landed: a file's
lines are drawn only when it is pointed at or selected, inside a frame or
between frames (no ambient file lines remain). It was a decision taken for
the user (MAP_ZOOM_SPRINT.md, "The decision", 1); delete this section when
the user accepts it.

If the user says yes before then: draw a frame's inner lines only for the hovered or
selected tile and show their count on the frame, behind one constant;
checks as UI11c's (Debug build, `verify.sh fast`, the map harness, the
render probe), one fresh review, and its checklist row under the UI11b
row. If no: delete this section.

## Rules for tickets here

Each ticket is one branch, one observable result, its checks, one fresh
review, a merge into `main`, a push and the Play folder updated
(CLAUDE.md). Remove a ticket here when it lands and put its line in the
worktable's State. Review minors go to [FOLLOW_UPS.md](FOLLOW_UPS.md) or
Known limits the same day.
