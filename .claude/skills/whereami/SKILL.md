---
name: whereami
description: A short, manager-level overview of where Noon and the current work stand, with real numbers. Use when the user types /whereami or asks "where are we", "how's it going", "what's the status" in plain terms.
---

# Where am I

The user wants the picture a manager needs, not a log. Answer in the
conversation (no file, no commit), in under about 25 lines, plain words, no
ticket jargon without a one-line meaning.

## Gather (read only; don't start or stop anything)

1. `docs/WORKTABLE.md`: **State** (what landed lately), **Next** (the
   current sprint or plan and its order), **Waiting on the user**.
2. If a sprint file is named in Next (for example `docs/MAP_SPRINT.md`),
   its tickets and their measured bars.
3. Real numbers, newest first, never invented:
   - `build/Density/*/table.txt` or the newest `build/Density/<run>/*.json`
     (connections per repository, files connected by language);
   - `build/Soak/*/report.json` for load results, when relevant.
   Compare with the baseline the worktable or sprint file records.
4. `git log --oneline -15` and the background work this session started
   (what's merged, what's in review, what's running).

## Answer, in this shape

1. **One line** on how it's going overall (for example "Good progress: the
   data underneath is mostly fixed; the picture hasn't changed yet").
2. **A small table** of the key measure before and now, one row per
   repository or area (merged, in review and next marked as such).
3. **What the user would see** if they pressed Play right now, honestly,
   including what still looks the same.
4. **What changes that, in order:** the next 3–4 steps, each with what it
   means for the user, and which one is the moment it visibly changes.
5. **Roughly how far along** (a fraction of the sprint or plan), and one
   sentence on why the order is what it is.
6. Optionally **one question** whose answer changes what happens next
   (for example whether to pull a visible step forward). Never "should I
   proceed?".

## Rules

- Numbers only from files or commands just read; say "not measured" when
  there is none.
- Say what is merged, what is in review and what is only planned; never
  present planned work as done.
- If the user asks for "even bigger", step out to the product: what Noon
  is, its pillars and each one's state, and what stands between now and
  the next release (releases happen only on the user's word).
- Don't interrupt running work to answer; mention it in one line.
