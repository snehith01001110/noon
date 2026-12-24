---
name: pause
description: Pause work in this repository so it can be resumed later with "continue". Use when the user says pause, stop for now, hold on, need to leave, or types /pause.
---

# Pause

The user is stepping away. Stop cleanly so a later "continue" (in this chat or a new one) resumes from the GitHub issue (AGENTS.md, "Issues") without re-deriving anything.

1. **Start nothing new.** Don't begin another step, build, review or commit after this request.
2. **Stop background work you started**, with TaskStop. Then check that none of its processes are left (`pgrep -fl` on the commands it ran). Never touch processes you didn't start: the production app, `build/Current`, or user sessions. A stopped check or build counts as **not run**: it is rerun on resume, never recorded as passed.
3. **Leave the tree as it is.** Don't commit unfinished work or discard edits.
4. **Comment on the issue you were working on** (open one if there is none) so it says exactly where work stopped: **Paused**, with the date, the branch, the uncommitted files and what each holds, the checks already passed (with log paths), the checks stopped or not yet run, and the first step to redo or continue. Say which work this chat wrote, so it gets a fresh review. Leave it labelled `in progress`. It is public: no secrets or personal details. Anything new that waits on the user gets an issue labelled `needs maintainer`.
5. **Reply in a few lines:** what is done, what was stopped, and that "continue" resumes from that issue (give its number). Then stop. If a background-task notification arrives later, only acknowledge it; don't resume until the user says to.
