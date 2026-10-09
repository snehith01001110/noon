---
name: pause
description: Pause work in this repository so it can be resumed later with "continue". Use when the user says pause, stop for now, hold on, need to leave, or types /pause.
---

# Pause

The user is stepping away. Stop cleanly so a later "continue" (in this chat or a new one) resumes from [docs/WORKTABLE.md](../../../docs/WORKTABLE.md) without re-deriving anything.

1. **Start nothing new.** Don't begin another step, build, review phase or commit after this request.
2. **Stop background work you started**, with TaskStop. Then check that none of its processes are left (`pgrep -fl` on the commands it ran). Never touch processes you didn't start: the production app, `build/Current`, or user sessions. A stopped gate or build counts as **not run**. It is rerun on resume, never recorded as passed.
3. **Leave the tree as it is.** Don't commit unfinished phases or discard edits. Do write anything already known into the guide's handoffs, such as finished review results.
4. **Update the worktable's Now** so it says exactly where work stopped:
   - Add a **Paused** line with the date, the branch, uncommitted files and what each holds, checks already passed (with evidence paths), and checks stopped or not yet run.
   - Set **Next action** to the first step to redo or continue.
   - Keep **Fresh session** accurate: say which phases this chat did and therefore cannot review.
   Add one **Log** line, and update **Queue** and **Waiting on the user** if they changed.
5. **Reply in a few lines:** what is done, what was stopped, and that "continue" resumes from the worktable. Then stop. If a background-task notification arrives later, only acknowledge it; don't resume until the user says to.
