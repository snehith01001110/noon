---
name: pause
description: Pause work in this repository so it can be resumed later with "continue". Use when the user says pause, stop for now, hold on, need to leave, or types /pause.
---

# Pause

The user is stepping away. Stop cleanly so a later "continue" (in this chat or a new one) resumes from [docs/WORKTABLE.md](../../../docs/WORKTABLE.md) without re-deriving anything.

1. **Start nothing new.** Don't begin another step, build, review or commit after this request.
2. **Stop background work you started**, with TaskStop. Then check that none of its processes are left (`pgrep -fl` on the commands it ran). Never touch processes you didn't start: the production app, `build/Current`, or user sessions. A stopped check or build counts as **not run**: it is rerun on resume, never recorded as passed.
3. **Leave the tree as it is.** Don't commit unfinished work or discard edits.
4. **Update the worktable's Next** so it says exactly where work stopped: a **Paused** item with the date, the branch, the uncommitted files and what each holds, the checks already passed (with log paths), the checks stopped or not yet run, and the first step to redo or continue. Say which work this chat wrote, so it gets a fresh review. Update **Waiting on the user** if it changed.
5. **Reply in a few lines:** what is done, what was stopped, and that "continue" resumes from the worktable. Then stop. If a background-task notification arrives later, only acknowledge it; don't resume until the user says to.
