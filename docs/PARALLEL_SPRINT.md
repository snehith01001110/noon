# PA9 and PA10: the paid measurements

What is left of the parallel agents sprint (PA0–PA8 are built; the whole sprint,
with its research, is `git show 64f278da:docs/PARALLEL_SPRINT.md`). Both wait for
the user's word. **No paid agent run without it**, and never open an agent's login.

- PA0's scenario, fixture and score: `scripts/test_parallel_scenario.py` and
  `scripts/parallel_fixture.py`.
- The research is in the main checkout's `build/Agents2/research.md`,
  `build/Blog1/claims.md` and `build/Agents/ac6-research/CONCLUSION.md`; put the
  records of these runs under `build/Agents2/`.

## PA9: does the brief's "Ask …" sentence earn its cost? (paid, waits)

**Result:** a measured answer to whether
`Ask noon_status, noon_file or noon_find before editing files others changed.`
(`text.rs`, the brief's last sentence) stays.

- It is why 46 of 46 told tasks called the tools: one or two extra
  requests a task, about +30 % input on small tasks (AC6, point 9), while
  notes already arrive when a contested file is touched.
- **First, the paid driver** (moved from PA0, since only a paid run proves
  it): real Claude Code and Codex on PA0's fixture, timings and score,
  opt-in as `test_real_agents.py` is (its prompt answering, update guards
  and transcripts reused), the tasks' instructions from
  `parallel_fixture.VARIANTS` and `B_PROMPT`. It adds the score fields only
  a real run has: tool calls to Noon (`asked` records), input and output
  tokens (`agent_token_usage.py`), and whether each final message names the
  other task. One paid run of one timing measures the cost a run, for the
  estimate below.
- With PA0's scenarios (`staggered`, `merge-during`), the sentence on and
  off behind a research switch: tool calls, tokens, the joint suite's
  result, conflicts.
- Rule: remove the sentence if outcomes are no worse without it (no run
  class worse by more than one run in five) and median input falls by
  10 % or more; otherwise keep it and record the numbers.

**Before any paid run:** tell the user the plan and an estimate (runs ×
measured cost of one PA0 run) and wait. **Checks:** the records under
`build/Agents2/pa9/`, scored by a script; the decision in the contract.

## PA10: the closing measurement (paid, waits)

**Result:** numbers for what the sprint changed, on PA0's scenarios, and
the docs updated to them.

- Arms: silent; `main` before the sprint (a build of `a25b3912`'s
  behaviour behind the research switch); PA1+PA2+PA3 on; `after` (PA5).
  Pairings: Claude Code with Codex in both orders, each with itself.
  Timings: `staggered`, `merge-during`, `after`. Three interface variants.
- At least five runs a cell where a difference is claimed; report every
  cell with its count, never a percentage alone. Say plainly if nothing
  moved: that result is as useful.
- Readouts: the joint suite on the merge; textual conflict; the helper's
  definition edited by B (finding 3); what was told and when; tokens;
  what each final message said of the other task.
- Estimate the cost from PA0's first paid runs, give it to the user with
  the plan, and wait for their word.
- Afterwards: the contract's section, ARCHITECTURE.md, Help and the
  worktable's Known limits carry the numbers and their limits (one
  fixture, short tasks, the models and versions used).

**Checks:** `build/Agents2/pa10/` holds every run and the scoring script;
one fresh review re-derives each headline number from the records.
