---
name: whereami
description: A manager-level overview of where Noon stands as a product and how the current work fits into it. Use when the user types /whereami or asks "where are we", "how's it going", "what's the big picture" in plain terms.
---

# Where am I

The user wants the product's picture first and the current work only as a
part of it, the way a manager would read it. Answer in the conversation (no
file, no commit), in under about 25 lines, plain words, no ticket jargon
without a one-line meaning.

## Gather (read only; don't start or stop anything)

1. `docs/WORKTABLE.md`: **Release scope** (what v1 promises), **State** (what
   is published and what landed since), **Next** (the current sprint or
   plan), **Waiting on the user**.
2. The sprint or plan file Next names (for example `docs/SSH_TYPING_SPRINT.md`),
   only for where it is and why it matters.
3. One or two real numbers that show the current work's effect, newest first
   (`build/Density/*/table.txt`, `build/Soak/*/report.json`); never invented.
4. `git log --oneline -10` for what landed lately.

## Answer, in this shape

1. **What Noon is**, in one or two lines: the promise to its user.
2. **Its pillars and each one's state** (a short list or table, 3–4 rows),
   for example: running agents in parallel; seeing where agents are and
   whether they'll collide; the map of the codebase; distribution and
   updates. For each: done, built but unproven, or weak, in a few words.
3. **Where the current work fits:** which pillar it strengthens, why that
   pillar matters to the whole, and one before/now number that shows the
   effect.
4. **What stands between now and the next release**, in order: the work
   left, what only the user can do (hands-on runs, decisions, credentials),
   and the release itself, which happens only on the user's word.
5. **The biggest risk or unknown** for the product, in one line.
6. Optionally **one question** whose answer changes the direction. Never
   "should I proceed?".

Keep the current task's own steps to one line at most (for example
"in progress: Python connections; then TypeScript and Go"). Background runs
get no line unless one failed in a way that changes the picture.

## Rules

- Product state from the worktable, numbers from files just read; say "not
  measured" when there is none.
- Never present planned or in-review work as done; "published", "merged"
  and "planned" are different words.
- If the user asks to zoom in, give the current work's detail (its steps,
  numbers per repository, what they'd see in Play now) in the same plain
  style.
