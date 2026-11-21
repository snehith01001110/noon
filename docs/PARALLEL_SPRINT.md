# The parallel agents sprint (PA0–PA10)

Written on November 20, 2026, at the user's request: "do a review of the
tickets and make sure they contain everything necessary to improve noon
based on the research we did and any additional research you do now …
output the best tickets that can improve this parallel agent behavior. the
tickets will be executed by opus high effort." Nothing is started.

It replaces the seven untested candidates of FOLLOW_UPS.md ("From the
blog's research"). They were checked against the code and against a second
reading of the papers (`build/Agents2/research.md`, 187 quotations checked
against the full texts; the first reading is `build/Blog1/claims.md`).
Several changed; "What the research changed" says how.

**Executor and reviewer: [Opus 5.5, high+]**, one fresh Opus-or-stronger
review per ticket (AGENTS.md). Written by Fable 5.2 (session metadata).

## Status (November 20)

- PA8 done (`f35ba2f7`, review repair `c4d37045`): names and paths can't
  start a line or close their quotes in what an agent is told; one fresh
  review's blocker and major repaired and confirmed.
- PA0 done (`6b3b4215`, review repair `05b3955e`): the shop fixture, its
  score and four timings with stand-ins (`scripts/parallel_fixture.py`,
  `scripts/test_parallel_scenario.py`; records `build/Agents2/pa0/`); all
  three variants pass at its commit (14 tests); one fresh review's three
  majors repaired and confirmed.
- PA1 done (`52f7e70e`, review repair in `78ccfe0d`): a running task learns
  what a merge changed in its work, once, with the command to see it.
- PA2 done (`78ccfe0d`, review repair `86f0449c`): that news and a forecast
  turned to conflicts ride the next tool call. One fresh review: PA1's
  three majors and PA2's one repaired and confirmed.
- PA7 done (`ff5c8782`, review repair `152abc76`): after "Update from …"
  the agent is told once which files arrived; the button and Help say when
  updating suits a task. One fresh review's two majors repaired and
  confirmed; two minors in FOLLOW_UPS.md.
- PA3 done (`da9a6864`, review repair `cdeb4af4`): clean forecasts read "no
  text conflicts" everywhere; a dependency on another running task is told
  once at the prompt. Three majors repaired and confirmed.
- PA6 done (`e79e6b65`, review repair `6652f51c`): a finished task that
  running tasks build on says to merge it first, on its row and popover;
  one major repaired and confirmed.
- PA4 done (`e68931d4`, review repair `e37893a2`): New Task shows the
  project's running tasks, the chosen systems a running task is changing
  and busy hub files; two majors repaired and confirmed, minors in
  FOLLOW_UPS.md.
- PA5 done (runtime `06e591f2`, repair `9d062126`; app `6999c00f`, repair
  `14128d65`): New Task's Start: "After … is merged"; a waiting task starts
  by itself on the merged result; Waiting rows with Start Now and Cancel.
  Five majors over two reviews, repaired and confirmed; minors in
  FOLLOW_UPS.md.
- PA9, PA10: paid runs; they wait for the user's word (the worktable has
  the plan and the estimate).

## The problem, in Noon's own numbers

With Noon's facts on, 8 of 17 runs ended in a conflict; silent, 4 of 7
(`build/Agents/ac6-research/CONCLUSION.md`). The agents read every note.
The notes were about the wrong moment: two tasks started together decide
in 5–15 s, before either has changed anything, and a fact about a change
already made moved the agent in 4 of 8 cases. So the sprint moves effort
from "say more" to three things the evidence supports: **order** (start or
restart on finished work), **finished changes** (what a merge changed, to
the tasks it affects), and **the person before the start** (who is working
where, shown where tasks are started).

## What the research changed

Each line: the finding, its source and kind, what it does to the tickets.
Quotations and section names are in `build/Agents2/research.md`.

1. **Order beats awareness.** A second agent that starts from the first
   one's finished files went from 16 % to 54 % joint success on
   contradictory tasks and 57 % to 77 % on complementary ones, at the same
   token cost; "peer awareness" alone changed nothing significant
   (ParallACT, arXiv 2611.00314, preprint). → PA5 (start after a task
   merges), PA6 (merge finished work first). This is the best-supported
   idea in the sprint.
2. **A finished change, described exactly, is what recovers runs.** The
   82 % (89 of 108) was for a message naming the new name, argument or
   return type of a *finished* change; an agent shown the finished edit
   itself had no failures on renames and new arguments. A file list alone,
   or a note about unfinished work, was never tested (Xia, Wu & Park, arXiv
   2609.25396, peer-reviewed workshop). → PA1 points the agent at the
   merged change itself (`git diff`), not at a file name only.
3. **Say who owns the changed code.** The 18 % that didn't recover were
   mostly agents that "fixed" the changed helper's definition themselves,
   turning a semantic problem into a textual conflict (same paper). And
   agents shown another agent's edits *as someone else's* overwrote them
   twice as often (overwrites 15 % → 30 %; ParallACT). → PA1's texts say
   the merged lines are final and are not this task's to change, and never
   present them as another agent's attempt.
4. **Don't change a running agent's files under it.** A change landing in
   the workspace mid-task took the best system from 67 % to 25 %; a notice
   plus a refresh plus dropping the old conversation recovered only 6–9
   points, and the largest single help was the fresh conversation; later
   in the task is worse (SWE-Shift, arXiv 2610.32196, preprint). → No
   automatic rebase or merge into a live task, ever. PA7 makes the
   existing, user-pressed "Update from 'main'" say what it did and offers
   a fresh session; PA1 leaves the workspace alone.
5. **Pushed, not fetched.** Only 21–23 % of messages were read before the
   recipient's first edit, because agents look at the start and end of a
   turn (ParallACT). Noon's prompt update reaches a working agent only at
   the user's next prompt. → PA2 carries the two urgent kinds of news on
   the next tool call, through hooks Noon already has.
6. **A clean merge isn't a working one, mostly on interfaces.** 53 % of
   complementary failures merged cleanly and diverged "on a name,
   signature, or data shape" (ParallACT); on real reviewed pull requests
   the rate was 1 of 834 runs (Xia et al.). → PA3 words a clean forecast
   as text only and names an import dependency; no build-and-test of
   forecasts (see "Not ticketed").
7. **Before the start, use the import graph, not the task's words.**
   Guessing overlap from task text scored AUC 0.70–0.74 (Subramanian et
   al., arXiv 2610.04779, preprint); splitting along the import graph and
   setting hub files apart raised pass rates (Co-Coder, arXiv 2606.00953;
   CAID, arXiv 2603.21489; preprints). A first-turn plan nearly halved
   conflicts (29.4 % against 51.5 %) without raising success (CooperBench).
   → PA4 shows running tasks' files and systems in New Task; nothing is
   inferred from the instruction's text.
8. **Hooks today** (documentation read November 20, not tested): Claude
   Code's `PreToolUse` context arrives "alongside the tool result", so
   after the edit; context is capped at 10,000 characters; a new
   `PostToolBatch` event fires once per model step; an idle session is
   reached only by `asyncRewake`. Codex gives context from `SessionStart`,
   `UserPromptSubmit`, `PreToolUse`, `PostToolUse` (about 2,500 tokens) and
   cannot be reached when idle. → PA2 uses only events Noon already
   registers, so no new trust prompt; no waking of idle agents.

## What the code does today (checked November 20, `main` at `a25b3912`)

- **Every fact an agent is told comes from live tasks only**
  (`Runtime/src/agents/facts.rs`: `live_others`, `file`, `known`). When a
  task merges and ends, its changes leave the facts. A running task whose
  copy predates the merge is told `Noon: <name> ended.` at its next prompt
  (`text.rs` `delta`), whether the task was merged or stopped, and nothing
  when it reads or edits a file the merge changed.
- **Noon knows every merge exactly:** the `integrations` table
  (`Runtime/src/merge.rs`, `SCHEMA`: `session_id`, `target_ref`,
  `expected_source`, `expected_target`, `result_commit`, `state`).
- **Texts and bounds:** `text.rs` (`BRIEF_CHARS` 600, `NOTE_CHARS` 240,
  `DELTA_CHARS` 400), golden-tested in `agents/tests.rs`. What was told is
  `told.json` (`hooks.rs`: `Told`, `Known`, `REPEAT_MS` ten minutes,
  `MAX_NOTES` 2), and each told text is an `advice` record in the journal.
- **Moments:** `hooks.rs` `Moment` (`Start`, `Prompt`, `Read`, `Edit`,
  `InCopy`, `OriginalEdit`). A prompt's update (`Delta`: started, ended,
  newly shared, forecast turned to conflicts) is given at
  `UserPromptSubmit` only. The hook has 500 ms, opens stores read-only and
  starts no Git process.
- **Imports are known but not pushed:** `codegraph/facts.rs` `near` (one
  import deep, both directions) feeds `noon_file` only; notes ignore it.
  The forecaster already pairs tasks "that share a path or a dependency"
  (`coordination/forecast.rs`).
- **Update from the branch exists** (PL11, `git_update.rs`; the button
  "Update from 'main'" in `Atlas/Views/LiveChangesView.swift`): a clean
  merge of the project's branch into the task's, on the user's click.
- **New Task shows nothing about running tasks**
  (`Atlas/Views/NewTaskView.swift`).
- **The measuring harness:** `scripts/test_real_agents.py` (opt-in, real
  agents, paid), `scripts/measure_agent_channels.py` (stand-in models, no
  account); AC6's research switches are the branch `ac6-research` and
  `build/Agents/ac6-research/research-branch.diff` (never for `main`).

## For the executor: how to work these tickets

- **Records are in the main checkout's `build/`** (untracked, so a new
  task's workspace doesn't have them): `~/Documents/atlas/build/Agents2/research.md`,
  `build/Blog1/claims.md`, `build/Agents/ac6-research/`. Put this
  sprint's own records under `build/Agents2/` there.
- Read AGENTS.md and the worktable first; then
  `docs/PROVIDER_RELEASE_CONTRACT.md` ("What Noon tells agents, and
  when"), `build/Agents/ac6-research/CONCLUSION.md`, and
  `git show b53c49ae:docs/AC_SPRINT.md` ("The decision", "Token budget").
- **The rules that hold** (worktable, "How agents learn about each
  other"): agents never message each other; facts only, observed, never
  declared; Noon tells and never blocks; no claims, no held edits; the
  hook prints nothing on any error and never takes more than 500 ms;
  every text is templated, bounded and golden-tested; nothing of a prompt
  or transcript is read beyond a task's name.
- **Tokens are the budget.** Each ticket states its bound. A text that
  isn't needed isn't sent: nothing new is said to a task a change doesn't
  touch.
- **A capability per behaviour** (`capabilities.rs`), so an older host
  helper or app degrades to today's behaviour; say so in PROTOCOL.md.
- **Files at their limits** (`scripts/file_sizes.txt`): `facts.rs`,
  `hooks.rs`, `text.rs` and `server.rs` are large; split before adding
  (worktable, "App files sit at their size limits").
- **No paid agent runs without the user's word.** PA0 builds what can be
  checked with stand-ins; PA9 and PA10 name the paid runs and their cost
  and wait. Never open an agent's login (memory: stand-in providers).
- **Docs when behaviour changes:** the provider contract's section,
  ARCHITECTURE.md, PROTOCOL.md, Help, the UI acceptance checklist (a row
  per visible change, acceptance pending, never inferred). The published
  blog post isn't edited: it describes Noon as of November 20.
- One ticket at a time, each with its checks, a private Debug build, one
  fresh review, then merge, push and the Play folder (CLAUDE.md).

## Decisions taken for the user (say if any should change)

1. **Noon never updates a running task's files by itself** (finding 4).
   It tells the task what the merge changed and leaves its copy alone.
2. **A merged change is described by pointing at it,** one Git command the
   agent can run in its own copy, plus the affected files' names. Noon
   does not summarise code and does not pass on the merged task's commit
   messages (text an agent wrote, reaching another agent).
3. **"Start after … merges" is built** (PA5): a task can wait for another
   to be merged and then start on the result. It is the best-supported
   idea here and the largest ticket; say if it should wait.
4. **New Task shows what running tasks are changing** (PA4), as facts. It
   does not guess from the words of the instruction and never refuses a
   start.
5. **Idle agents are never woken** to be told something; they learn at
   the next prompt.
6. **Paid runs** (PA9, PA10) wait for your word, with a cost estimate
   first.

## PA0: a scenario that can show a difference

**Result:** one command runs two tasks on a fixture where the outcome is
judged by tests on the merged result, not only by a textual conflict, with
the timing under control; it works unpaid with stand-in agents (the paid
driver, real agents on the same fixture and score, is PA9's).

- A fixture repository (`scripts/fixtures/` or generated by the script): a
  small Python package with a helper module, three callers and a test
  suite that runs in under 5 s. Task A changes a helper's interface
  (three variants, as Xia et al.: a rename, a new required argument, a
  changed return shape). Task B adds a feature that calls that helper.
  Each has its own tests and there is a joint suite.
- Timings, chosen by a flag: `together` (AC6's), `staggered` (B starts
  after A's first edit is in the change list), `merge-during` (A finishes
  and is merged after B's first read and before B's first edit of a
  caller; the harness watches the activity journal), `after` (B starts
  after A is merged; PA5's shape, done by hand until PA5 lands).
- Score per run, written as JSON: textual conflict at B's merge; **the
  same joint suite** on A alone, B alone and the merge (a failure counts
  as interference only when both pass alone: the paper's own lesson);
  whether B changed the helper's definition; what each task was told and
  when (`advice` records); tool calls to Noon; input and output tokens;
  each final message's mention of the other task.
- Unpaid mode: scripted stand-in agents (as `measure_agent_channels.py`
  and the hooks checks do) that make fixed edits at fixed moments, so the
  plumbing (what is told, when) is tested in the regression without an
  account. The paid driver (real agents on the same fixture and score,
  opt-in as `test_real_agents.py` is) lands with PA9, the first ticket
  allowed to spend: it can only be proven by a paid run.
- Research switches stay behind an environment variable and out of
  release behaviour (AC6's rule).

**Checks:** the unpaid scenario passes in the runtime tier in each timing
and its JSON records the told texts; a deliberately broken fixture (B
alone failing) is not counted as interference; no network, no login.
**Not here:** paid runs (PA10).

## PA1: a running task learns what a merge changed

**Result:** when a task is merged into the project's branch, each other
running task whose work the merge touches is told once, in one or two
sentences: which of its files are affected and the command that shows the
merged change. A task the merge doesn't touch is told only that the other
task was merged.

- **Who is affected** (a task T, the merge's changed files M): files T
  changed that are in M; files T changed that import a file in M, or are
  imported by one (`near`'s edges); the file T last touched and its edits
  of the last ten minutes in the journal, when in M. Bound: three paths
  named, the rest counted.
- **Where the facts come from:** computed by the runtime when the merge
  is recorded (`merge.rs`: `expected_target`, `result_commit`; the first
  parent's diff, names and statuses only) and stored where the hook can
  read them without Git (a table beside the coordination store or the
  database; the executor chooses and says why). Kept while any live task
  predates the merge; a task whose head already contains `result_commit`
  (started later, or updated since) is told nothing. The forecaster's
  rounds, which already compare each task with the branch, keep that
  answer current.
- **The prompt update** (`text.rs` `delta`, within `DELTA_CHARS`):
  replaces "ended" for a merged task. Wording to start from (tune within
  the bounds, keep every fact):
  `Noon: “<name>” was merged into <branch>. It changed 2 files you changed (a.py, b.py) and 1 your changes import (c.py); your copy still has the old versions. git diff HEAD...<branch> -- <path> shows the change. It is final: fit your work to it and leave those lines as they are.`
  Unaffected: `Noon: “<name>” was merged into <branch>; nothing you changed or import.`
  A task that ended without merging keeps `ended`.
- **The note** on a read or an edit of a file in M (once per file per
  merge, within `NOTE_CHARS`):
  `Noon: <branch> changed this file after your copy was made (“<name>”, merged 4 min ago); your copy has the old version. git diff HEAD...<branch> -- <path> shows it. It is final: don't redo or undo it.`
- **Never said:** that an agent wrote those lines "for review", a summary
  of the code, the merged task's commit messages, an instruction to merge
  or rebase (finding 4; Update is the user's, PA7).
- **`noon_file` and `noon_status`** answer the same facts on demand
  ("merged into main since your copy: …"), within their limits.
- **Told once:** `Known` gains the merges already told; `told.json` stays
  readable by an older hook and an older `told.json` by this one.
- **The person sees it:** the task's "Noon told it" line and the
  Coordination popover show the merge notice as they show any advice.
- A task's copies (XP6–XP8) are told from the copy's project, as notes
  are. Hosts: the same runtime; a capability (`merge_news_v1`).

**Checks:** golden tests for each text at its bound (long names, ten
files, a non-ASCII path, two merges before one prompt); unit tests for
"affected" (changed, imports, imported by, last touched, none) and for
"already contains it"; `test_agent_facts.py` and PA0's `merge-during`
with stand-ins show the delta at the next prompt and the note at the next
read, once; the hook's p95 with 10 tasks × 5,000 files stays within its
measured bars (a note 3 ms, a prompt 8 ms; rerun the contract's
measurement); an older runtime's data opens; a merge recorded while the
hook reads is consistent (concurrency) and survives a runtime restart.
**Tokens:** nothing for an untouched task beyond today's sentence; at
most `DELTA_CHARS` once per merge and `NOTE_CHARS` once per file per merge
for a touched one.

## PA2: urgent news rides the next tool call

**Result:** a working agent learns of the two things that can't wait for
the user's next prompt at its next tool call: a merge that touches its
work (PA1) and a forecast that turned to conflicts.

- Today those are in the prompt update only, so a task working through a
  long turn learns nothing until the user types (finding 5).
- On a `Read` or `Edit` moment (`hooks.rs` `answer`), when such news is
  pending and nothing was told in the last 60 s, add it to the reply
  ahead of any note, then mark it told so the next prompt doesn't repeat
  it. Only these two kinds; a task starting or ending and a newly shared
  path stay with the prompt.
- No hook definition changes: the events Noon already registers
  (`provider.rs`, `codex.rs`) carry it, so no agent asks for trust again.
  `PostToolBatch` (Claude Code) is not adopted here; note it in the
  contract as the place to move to if definitions change for another
  reason.
- Bounds: one such addition per 60 s per task, within `DELTA_CHARS`; the
  reply still fits `ADVICE_PACKET_BYTES`; the 500 ms deadline holds (the
  check is one read of `told.json` and the stored facts).

**Checks:** unit tests (pending news told once across a tool call and the
next prompt; the 60 s spacing; nothing added when nothing is pending);
PA0's `merge-during` with stand-ins: the notice arrives at the first tool
call after the merge, not at the next prompt; the installed-agent hook
checks (`check_claude_hooks_installed.py`,
`check_codex_hooks_installed.py`) still pass and show where each agent
puts the text; hook time re-measured.

## PA3: a clean forecast says "as text", and a dependency is named

**Result:** nowhere does Noon let "merges cleanly" read as "will work";
where one task changed a file another task's changes import, both the
person and the agents are told that, once.

- **Words:** every place a clean forecast is shown or told (the app's
  rows and popover, `LiveChangesView`'s "Merges cleanly into …",
  `noon_status`, `noon_file`, the brief) says it is a merge of text, for
  example "No text conflicts with …". List the places in the commit.
- **The dependency:** for a pair the forecaster already pairs by a
  dependency, the app's pair line adds "<A> changed <file>, which <B>'s
  changes import" (one file, the rest counted), and the agent's prompt
  update gains one sentence the first time it becomes true (as "newly
  shared" does today): `Noon: “<name>” changed <file>, which your <file> imports; check it before you rely on it (noon_file <file>).`
  Once per pair and file; within `DELTA_CHARS`.
- No note on every read of an importing file: file-level dependency
  tracking gives false alarms (STORM's own measurement). The prompt
  update and `noon_file` carry it.
- Connections the code graph marks likely (most outside TypeScript) are
  said as "may import".

**Checks:** golden tests; a fixture pair with an import in each direction
and a likely edge; the render of the screens (`scripts/render_screens.sh`)
shows the new words without truncation at the smallest window; the
checklist gains a row. **Not here:** building or testing a forecast merge.

## PA4: New Task shows who is working where

**Result:** before starting a task, the person sees the running tasks of
the project, what each is changing, and whether the systems they picked
for the new task are already being changed or are imported by files being
changed. Nothing is refused.

- In `NewTaskView`, under the instruction: up to three lines, one per
  running task, from the facts the app already has for the Coordination
  popover (name, agent, "5 files in Runtime/agents", last edit). More are
  counted.
- When systems are selected for the task (SM12's context), each selected
  system that a running task is changing, or whose files import files a
  running task changed, is marked with that task's name. Hub files
  (the project's "Most imported files") being changed by a running task
  are named: they are where parallel work breaks (finding 7).
- No inference from the instruction's text (finding 7), no blocking, no
  extra step when no task runs. A project on a host shows the same.
- With PA5, a marked line offers "Start after it merges".

**Checks:** store tests with made-up data (no task, one, five; a selected
system changed; an imported hub file); the off-screen render at the
smallest window; VoiceOver labels; a checklist row. The looks are the
user's.

## PA5: start a task after another is merged

**Result:** in New Task, "Start: now / after ‘<task>’ is merged". A
waiting task appears in the list as waiting, starts by itself on the
branch as it is once that task is merged, and can be started now or
cancelled at any time.

- **Why:** the one cheap intervention that recovered most of the loss in
  the research is order (finding 1). A person running a handful of tasks
  can afford it where a large team can't.
- **Runtime (PA5a):** a waiting record holds everything a start needs
  (the draft, RG2's, with the agent's options and the selected systems)
  and the session it waits for. When that session's merge is recorded as
  done, the task starts through the ordinary start path, on the branch's
  tip. If the awaited task is stopped, archived, cleaned up or its merge
  fails, the waiting task keeps waiting and says why; nothing starts by
  surprise. It survives a runtime restart and an app relaunch; starting
  is idempotent (a crash between "merged" and "started" starts it once).
  Requests: create, list (in the snapshot), start now, cancel. A
  capability (`start_after_v1`). The 20-worktree limit and the project's
  lock are met at start time, with the ordinary errors on the row.
- **App (PA5b):** the control in New Task (only when a task runs); the
  waiting row ("Waiting for ‘X’ to be merged", Start Now, Cancel); a
  notification when it starts (NT1's category for started tasks, if one
  exists; otherwise none).
- Only "after merged". Starting from another task's unmerged branch
  (stacking) is not built: it ties two merges together.
- The waiting task's instruction is the user's text, kept as drafts are
  kept; it isn't shown to other agents until it is a task with a name.

**Checks:** runtime suite: create, the awaited merge, the start on the
new tip (its base commit is the merge's result); awaited task stopped,
archived, cleaned up; cancel; start now; a restart at each step; two
waiters on one task start in creation order under the project's lock; an
older app with this runtime and the reverse. Store tests and the render
for the app; checklist rows. Data-preservation and interruption cases as
AGENTS.md asks for process-lifecycle changes.

## PA6: finished work that others build on is merged first

**Result:** when a task is finished (in review, or ended and unmerged)
and running tasks changed, or import, files it changed, its row and the
Coordination popover say so: "2 running tasks build on files this
changed. Merge it first."

- The reason is order again (finding 1) and that later is worse (finding
  4): the sooner finished work is in the branch, the sooner PA1 and PA5
  can act on it. Bigger changes also conflict more as they wait (9.9 % at
  2 lines of churn, nearly 30 % at 25: AgenticFlict).
- First read ND1's suggested merge order (`TaskRowViews.swift`, CO7; the
  facts' `MergePlace`): extend it with this reason where it already ranks
  the task; don't add a second ordering.
- Words only, no automatic merge, no notification by default.

**Checks:** store tests (a finished task with zero, one, three dependent
running tasks; a likely-only dependency says "may"); the render; a
checklist row.

## PA7: "Update from 'main'" tells the agent what arrived

**Result:** when the user updates a running task from the project's
branch, the agent is told, at its next tool call or prompt, which files
arrived and that what it read before may be out of date; the button's
help says when updating is wise.

- Today `git_update.rs` merges the branch into the task's and the agent
  is told nothing: its picture of those files is from before (SWE-Shift's
  stale-observation family: 0 % for 17 of 17 systems when the agent acts
  on what it read before the change).
- After a successful update of a task whose agent is running, record what
  arrived (names and statuses, as PA1 stores a merge) and tell it once
  through PA2's path:
  `Noon: the user merged <branch> into your branch. 3 files changed under you (a.py, b.py, c.py); read them again before you edit or rely on them. Those changes are final.`
- The button's help and the Help page: updating suits a task that is
  waiting or just started; for a task deep in its work, finishing and
  merging, or a new task on the updated branch, loses less (finding 4).
  State it plainly; don't forbid.
- No automatic update, and Noon still never resolves a conflicting
  update (PL11's rule).

**Checks:** runtime suite for the record and the one telling; golden
text; the update's existing safeguards unchanged (`test_workspace_update.py`);
Help's link check.

## PA8: a task's name can't break out of its quotes

**Result:** a task's name, which can be the title an agent gave its
conversation, is safe wherever Noon tells it to another agent.

- `facts.rs` `short_title` and `text.rs` `who`: strip control and format
  characters (C0, C1, U+200B–U+200F, U+202A–U+202E, U+2066–U+2069), fold
  whitespace to single spaces, and replace quotation marks that match the
  ones Noon wraps the name in. The one line and its length stay.
- The same for a path placed in a text (a newline in a file name).
- A planted instruction passed between agents is the known risk (Lee &
  Tiwari, arXiv 2410.07283, preprint). No defect is known; this is the
  test that keeps it so.

**Checks:** unit tests with a name holding a newline, a closing quote
followed by "Noon:", right-to-left overrides and 500 characters; every
golden text unchanged for ordinary names. Small; independent of the rest.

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

## Order

PA8 any time (independent, small). PA0 first of the rest. Then PA1, PA2
(needs PA1), PA7 (uses both), PA3, PA6, PA4, PA5a, PA5b. PA9 and PA10 at
the end, on the user's word. PA4 and PA6 are app-side and can go while a
runtime ticket is in review (the worktable's rule).

## Done when

A running task learns, at its next tool call, what a merge changed in the
files it works with and how to see it; a person starting a task sees who
is working where and can have it wait for a merge; no text of Noon's lets
a clean merge pass for a working one; and the worktable holds measured
numbers for all of it, or says the paid runs are waiting.

## Not ticketed, and why

- **Building or testing a forecast merge with the project's command.** On
  real reviewed pairs a combined-tree test found 1 interference in 834
  runs; it needs the same tests run on each branch alone, a reliable
  suite, and compute per pair; no source tested it on unfinished work.
  The user's own hooks already run at the real merge (`merge.rs`).
  Revisit if PA10 shows clean merges breaking often on the user's
  projects.
- **Rebasing or updating a live task automatically; waking an idle
  agent** (findings 4, 8; decisions 1, 5).
- **Claims, locks, held edits, agents messaging each other, a shared
  plan the agents write.** Decided on November 6; nothing read since
  reverses it (claims serialised 96.7 % of runs; a plan message halved
  conflicts without raising success).
- **Telling a task the other task's full instruction.** Knowing the
  partner's requirement was worth much in ParallACT (56 % / 83 %), but it
  is the user's prompt: the release scope says Noon tells a task's name
  and nothing else of it. A product decision for the user, not a ticket.
- **Guessing overlap from an instruction's words** (finding 7).
- **Pairs of different agents** (the old candidate 4): its outside
  evidence was withdrawn by its authors; PA10 records the pairing.
- **Checking that a later task didn't remove what an update brought**
  (SWE-Shift's preservation failure): worth a ticket if PA7's updates are
  used often; today the task's diff against the branch shows such
  removals as ordinary deletions.
