# The managed agents sprint (MG1–MG13)

Written on December 22, 2026, at the user's request, from a review of five
Claude Code tasks running at once in Noon on this repository (December 21,
23:20 to 00:05). The user's direction: people will simply start agents, so
Noon has to manage them well by itself. Every ticket is a change to Noon;
none is advice to its user.

**Executor and reviewer: [Opus 5.5 or 5.6, high+]**, one fresh review per
ticket (AGENTS.md). Written by Opus 5.6, high.

Line numbers are as of `faeaf990`. Times are local. Tasks are named by the
first eight characters of their ids.

## Status

Started December 22, 2026, in the order below; each ticket lands by itself.
Nothing waits for the user: they answered MG9, MG10 and MG12 (below).

| Ticket | State |
| --- | --- |
| MG1 | On `main` (December 22) |
| MG2, MG3, MG4 | On `main` (December 22), landed together |
| MG5 | On `main` (December 22) |
| MG6 | On `main` (December 22); its gate passed: 1.0 to 1.6 times the notes |
| MG7, MG8, MG9 | On `main` (December 22), landed together |
| MG10 | On `main` (December 22); its gate passed: the payload names the recipient, and a name or socket that matches one task for certain is recorded |
| MG11 | On `main` (December 22) |
| MG12a | Closed, not built: its gate failed (December 22, 18 cores, load 6 to 18). The first `cargo test --no-run` took 23.9 s with a cloned `Runtime/target` against 28.1 s cold, and the first Debug build 178 s against 190 s: Noon's own crates and everything Xcode builds are compiled again at a new path. A clone takes 4 to 5 s; afterwards it had used 1.6 GB against 2.1 (cargo) and 4.3 against 4.7 (the app) |
| MG12b | Built and reviewed, then superseded the same day before it landed: the user asked another task for more (WL, "NO trace"), so there is no worktree limit any more and merged work goes as soon as its agent has ended. Kept from it: a freeing under way is called off when the user changes the setting or has a file of it unsaved |
| MG13 | The script is on `main` (`scripts/measure_managed_agents.py`); on December 21's evidence it found what this file reports: 4 landings taken by subagents, 1 false "old versions", 32 of Git's writes as edits, 7 of 43 contested writes with no note (two of those tasks' branches have been deleted since, so it now says "not measured" where it needs them). A task's branch must still exist when it runs. The "after" waits for a session of five or more tasks on this build |

## What was seen

The evidence is in the main checkout's Git-ignored `build/ManagedAgents/`:
the journal and merge rows (the journal keeps only its newest 4,096 records,
so they were copied out), the scripts that read them, and their output. It was
read-only: transcripts, the database opened read-only, `told.json` and the
code. There was no run without Noon to compare with, so nothing here says how
much Noon helped overall.

**What worked, and must keep working:** no agent damaged another's work; each
called `noon_status` when it started; the brief led `7e789900` to read a
running task's diff and drop a finding that task had already fixed; all of
Noon's text to the five agents came to about 7,000 characters.

**What didn't:**

1. **Subagents take the main agent's news.** Hooks also fire for an agent's
   subagents, and what was told is kept per task. `623d6ed0`'s reviewer
   received a landing that changed three of the task's files (23:48:44), a
   forecast turned to conflicts (23:49:49) and a second landing (23:54:15).
   The main agent received none of them. It found the first landing by
   running `git log HEAD..main` itself. The reviewers of `e0b98629` (23:37:13)
   and `734ba8e8` (23:38:11) took another landing's news the same way.
2. **News waits for a command Noon can follow.** `3efbd92b` was told of a
   landing 5 min 49 s after it was recorded (23:47:59 → 23:53:48). A tool call
   at 23:48:11 could have carried it, but named no file Noon follows; the
   agent then ran one long command.
3. **Noon stops seeing a task's Git once a limit is reached.** The reader
   recorded `tracking_limit` for `734ba8e8` at 23:34:44, 12 minutes after its
   first record, and the code never turns it back on. The task had just run
   Noon's own tests, whose fixtures run Git with the task's trace target.
   (Inferred: the record doesn't say which of the two limits it was, 4,096
   commands in all or 256 at once. From 23:37 the agent also unset the
   target in some of its shells.) Two things followed:
   - Its two `git merge main` (23:46:19, 23:49:09) were journaled as the
     agent's own edits, 16 records each.
   - The runtime never learned that it took a landing, and told it at
     23:53:46 that "your copy still has the old versions", four and a half
     minutes after it had merged them.
4. **Script edits get no warning.** No repository file was edited with Edit
   or Write in the five sessions. They used Python scripts (about 56),
   `cat > file` (26) and `sed -i` (7). Noon follows the last two but not a
   script. Of 52 writes by script or `sed -i` to a file another task had already changed,
   17 came with no earlier note on that file at all, and in 15 of those 17 the
   path stood literally in the command. One was `7e789900` editing
   `PhoneBridge.swift` at 23:42, three minutes after it agreed to leave that
   file until another task landed. The count comes from the journal, so it
   can include files the other task only received by a merge (finding 3).
5. **What Noon says is vague or repeated.**
   - A note says "modified this file" without naming it, after a shell
     command that read several.
   - `e0b98629` was told five times in eight minutes that
     `Core/Sources/AtlasCore/Protocol.swift` had changed, once for each of its
     own files that depends on it.
   - A task known as "iPhone app scrolling and keyboard" became
     "ios-terminal-scroll-keyboard" with nothing to connect the two.
   - `noon_file` said `TerminalScreen.swift` imports itself, and "4 other
     tasks are still running" was followed by three names.
6. **`main` moved and nobody was told.** `7e789900` landed eight commits of
   the branch `phone/testflight` (`386cae2a`) at 23:40, from a worktree
   outside its workspace. Noon records only a task's branch landing, so there
   is no row for it.
7. **Agents go around Noon for two things: the change itself, and the goal.**
   They ran about a dozen Git commands in each other's workspaces to read
   diffs. They split files between them with Claude Code's own `SendMessage`,
   which Noon doesn't show. Two tasks both numbered a ticket PH16 until a
   message sorted it out.
8. **The machine was overloaded and nobody knew.** The load average was 71 at
   23:44 and 47 at 23:54 on 18 cores, with three builds of the same crates.
   One timing test failed in four full runs, and its agent spent the time
   proving that load was the cause.
9. **Every task builds from nothing.** `Runtime/target` reaches 5.6 GB and
   `noon-phone/link/target` 5.4 GB a workspace. One agent copied a built
   framework out of another worktree by hand.
10. **Finished workspaces fill the limit.** The project had 18 of its 20
    worktrees. Eight idle ones had no unmerged commit and no changed file, and
    held about 81 GB.

## Order

1. **What Noon says is heard, true and clear:** MG1, MG2, MG3, MG4, MG5, MG6,
   in this order. MG1 first: until it lands, better news only goes to the
   wrong reader. MG4 relies on MG3.
2. **What agents now fetch around Noon:** MG7, MG8, MG9, MG10.
3. **The machine they share:** MG11, MG12.
4. **MG13** measures again, after stage 1 and again at the end.

`agents/facts.rs`, `agents/tests.rs` and `server.rs` sit at their limits in
`scripts/file_sizes.txt`: split before adding. A ticket that changes what
agents are told also updates "What Noon tells agents" in
[PROVIDER_RELEASE_CONTRACT.md](PROVIDER_RELEASE_CONTRACT.md) and keeps its
size limits (brief 600 characters, prompt 400, note 240) and the hook's time
limit (`hook_limit.rs`). No ticket changes a hook definition, which would
cost a new trust prompt in Codex.

## The user's answers (December 22, 2026)

- **MG9:** yes, a task may be told the first line of another task's
  instruction, in the brief and `noon_status`.
- **MG10:** yes, Noon may record and show that agents messaged each other
  (sender, recipient and time, never the text). The rule becomes "Noon doesn't
  carry messages between agents".
- **MG12's default:** yes, merged, clean workspaces are freed after 3 days
  when the user chose nothing, and at once when a new task would hit the
  limit. A stored "never" stays never; days chosen by hand hold at the limit
  too. Later the same day they asked another task for more (WL): no limit, and
  merged work goes as soon as its agent has ended. That holds.

---

## MG1: news reaches the main agent

**Result:** a subagent's tool call never uses up news meant for its task.

- **What exists:** `provider/hook.rs:36` reads `agent_id` (empty for the main
  agent), but `tell(…)` at line 251 runs whoever called.
  `agents/hooks.rs`'s `answer()` then marks `merge_told`, `urgent_at`,
  `forecasts_at` and `known` in the task's one `told.json`. Codex's hook
  already says nothing to a subagent (`codex/hook.rs`,
  `!p.actor.is_empty()`).
- **How:** pass the caller into `tell` and `answer`. For a subagent:
  - no brief, delta, merge, update, dependency or forecast news, and none of
    those marks written;
  - notes on the files it reads or edits stay, since a subagent's edit
    collides like any other. They are remembered under the subagent's own key,
    so they don't silence the main agent's note for ten minutes. Bound those
    keys, and drop them with the task's folder.
  - Codex keeps saying nothing. Giving its subagents notes is a separate
    question.
- **Checks:** Rust cases in `agents/merges_tests.rs`; in
  `test_agent_facts.py`, a landing followed by a subagent's read and then the
  main agent's read: only the second carries the news. The same for a forecast
  and an update. A subagent's note doesn't suppress the main agent's. The
  first case fails on today's code.

## MG2: news rides any tool call

**Result:** a working agent hears a landing or a new conflict at its next tool
call, whatever the tool.

- **What exists:** `answer()` calls `urgent()` only under
  `Moment::Read(paths) | Moment::Edit(paths)`. `claude_moment()` (576) and
  `codex_moment()` (673) return nothing for a tool with no file Noon follows.
  Claude Code's hook already fires for every tool.
- **How:** a new `Moment` for a tool call with no paths, which only runs
  `urgent()` under its existing limit (`URGENT_EVERY_MS`). Confirm for which
  tools Codex's hook fires before promising the same there; write what is true
  in the contract.
- **Cost:** a call today costs a process start and one indexed read when it
  names a file. Measure the added p95 with the contract's method (10 tasks,
  5,000 files) and state it.
- **Checks:** a landing, then a `Bash` call naming no file, carries the news;
  the next prompt doesn't repeat it; two calls within a minute look once; the
  stalled-disk test of `test_agent_facts.py` still ends in time.

## MG3: Git tracing outlives a task's test runs

**Result:** a task that runs Git thousands of times is still followed: its
merges aren't journaled as edits, and what it took is known.

- **What exists:** `git_activity.rs` adds every finished command to
  `completed`, whichever repository it ran in, and at `COMPLETED_LIMIT`
  (4096, line 31) sets `disabled` for good (lines 434 and 537). A test suite
  inherits the trace target, so its fixtures' Git counts too. `TRACKING_LIMIT`
  (256 commands at once) and an oversized packet (line 406) disable it the
  same way.
- **How:** `completed` only stops a late event of a finished command from
  being read as a new one, so a bounded set that forgets its oldest entries is
  enough. Commands shown to run in another repository should leave `active`
  at once. At the concurrent limit, record the gap and carry on when there is
  room again instead of stopping for the task's life. The binding checks
  stay: only the task's own workspace is ever journaled.
- **OG3's hold must fail safe.** `self.writing.clear()` runs when tracing
  stops. Decide what the watcher does while tracing is blind, and say so in
  `git_writing.rs`.
- **Settled:** the `tracking_limit` gap `workspace_watch` recorded beside each
  of the two merges was its cap of 16 edits a second, set off by the merge's
  files being journaled as edits (reproduced on the build before MG3), not
  `MAX_PENDING`. With the merge followed there is no gap.
- **Checks:** `git_activity/tests.rs`: 10,000 commands in other repositories,
  then a merge in the workspace, is seen from start to finish; a late event
  for a forgotten command journals nothing; 300 at once recover. End to end:
  a task that runs 5,000 fixture commands and then merges `main` journals no
  edit for the files Git wrote.

## MG4: what a task took is read from its branch

**Result:** Noon never tells a task that its copy is old when its branch
already holds the landing, however it was merged.

- **What exists:** `took_branch()` (`server/landed.rs:364`) runs only for a
  Trace2 command listed in `TAKES`. An agent that unsets `GIT_TRACE2_*` (this
  repository's own suites need that), a user's own trace target, or Git before
  2.54 all leave the news wrong. The last two are Known limits today.
- **How:** the outside-merge look (OG1) already reads each project's branch
  refs every second. For tasks still named in a landing's `live_sessions` or
  `took_sessions`, read their branch refs too, and call
  `merge_news::updated()` when one moved. Its proof (ancestry of the task's
  branch) doesn't change. Keep the Trace2 path, which is faster. No Git runs
  while nothing moved, or in the hook.
- **Checks:** `test_outside_merge.py`: a task merges `main` with
  `GIT_TRACE2_*` unset and isn't told of the landing; a reset brings the news
  back; an idle project with ten tasks starts no Git process. Update the
  Known limits this closes.

## MG5: say it once, by name

**Result:** each thing Noon says names its file and its task, and is said
once.

- **Notes name the file.** `text.rs`'s `note()` (about line 474) has no path;
  pass it. Shorten a long path from the left to stay within 240 characters.
- **One dependency, once.** `facts/depends.rs` keys the news by both files.
  Key it by the task and its changed file, and name one of the agent's own
  files with "and N more of yours".
- **A renamed task stays the same task.** `facts.rs:492` names a task by the
  user's title, else the agent's, else its instruction. When a task an agent
  has heard of changes its name, say “new name” (earlier “old name”) the next
  time it is mentioned to that agent. `told.json` keeps the name last used.
- **No file imports itself.** `codegraph/facts.rs:137`, `near()`: the importers
  loop skips the file itself; the imports loop doesn't.
- **Lists that are cut say so.** `noon_file`'s all-clear (about line 755)
  names three tasks of four: add "and 1 more". Check the brief for the same.
- **The contract matches.** It says the brief gives "the first line of their
  instruction", but an agent's title replaces that line. Correct it here, or
  in MG9.
- **Checks:** `agents/{tests,names_tests}.rs`, one case each. PA8's rules hold:
  a path or a name can't break its line or its quotes.

## MG6: a warning before a script edits a contested file

**Result:** a command that names a file another running task has changed gets
the note before it runs, whatever language writes the file.

- **What exists:** `shell_writes.rs` follows redirections, `tee`, `sed -i` and
  `perl -i`. That is right for saying what an agent did, and stays.
- **How:** the other way round. The files other live tasks have changed are a
  short list that Noon already has. Before a shell command runs, look for each
  of those paths in the command's text, matched whole (not as part of a longer
  path), and give the ordinary note: at most two, repeated after ten minutes.
  - It says that the command names the file, not that it edits it.
  - It records nothing as a read or an edit, so the map and the journal don't
    change. The command isn't stored; the hook already reads it.
  - Commands past `COMMAND_LIMIT` (16 KiB) are skipped today, and five of
    these agents' commands were longer. Set a limit for this search from its
    measured cost.
- **Risk:** noise. A test run or a `git diff` that names a file would get a
  note too. Replay `build/ManagedAgents/` before and after, report how many
  notes each agent gets, and don't merge if it is more than twice as many.
- **Not included:** a path built from pieces, or a script file that names it.
  In this session that was 10 of the 52 writes.
- **Checks:** Python, Ruby and Node one-liners and a here-document; a path that
  is only part of another; a contested path in a commit message; both
  providers; the hook's p95 with 500 contested paths.

## MG7: `main` moved, whoever moved it

**Result:** when the project's branch gains commits that aren't a running
task's landing (the user's commit, a pull, another branch), running tasks
learn once which of their files changed.

- **What exists:** OG1 sees the branch move and looks only for a task that
  landed. A journal row needs a task (`integrations.session_id`), which is why
  OUTSIDE_GIT_SPRINT.md left this out.
- **How:** a record of its own (project, old and new commit, time, the tasks
  running then, those that took it), rather than a made-up task. An older
  runtime must still read the database. The news is a merge's with another
  subject: "`main` gained 8 commits". Several moves before an agent hears any
  are told as one. MG2, MG4 and "told once" apply unchanged.
- **Not news:** a branch rewound or rewritten (say only that it moved, or
  nothing: decide and test), and commits that the task already has.
- **Checks:** `test_outside_merge.py`: a commit, a pull and another branch's
  fast-forward are each told once; one task's landing isn't told twice; a
  restart between the move and the news; the released runtime opens the
  database.

## MG8: read another task's change through Noon

**Result:** an agent can see what another running task changed in one file,
uncommitted edits included, without entering its workspace.

- **What exists:** `noon_file` says who changed a file and when. To see the
  change, agents ran `git -C <workspace> diff`, which misses either the
  committed or the uncommitted half.
- **How:** an optional `diff: true` on `noon_file` rather than a fourth tool,
  so an ordinary call costs no more. It returns the file's patch from the
  task's base to its workspace, one per task that changed it, cut at a stated
  size with the count of what was left out. Read it as Changes does, with the
  repository's filters, hooks and fsmonitor off, under a deadline.
- **Safety:** the patch is another agent's text. Mark it as file content, not
  instructions; PA8's cleaning applies to names and paths around it. Refuse
  paths outside the project and files Git ignores. The tool stays read-only.
- **Checks:** committed, staged, unstaged and new files; a binary; a rename; a
  4 MB patch; a file deleted meanwhile; a link out of the workspace; an
  ignored `.env` is refused.

## MG9: each task's goal

**Result:** the brief and `noon_status` say what each running task was asked to
do, not only what it is called.

- **What exists:** a name of at most 60 characters, which can be an agent's own
  slug. Tonight's names didn't show that two tasks were planning the same
  feature, or that both used one ticket number.
- **How:** the first line of the user's instruction, at most 120 characters,
  quoted, beside the name when the two differ. If that doesn't fit the brief,
  it goes in `noon_status` only. Nothing is summarised or inferred, and later
  prompts aren't read. A pasted secret on that line would reach the project's
  other agents: say so in Help.
- **Checks:** both providers, a renamed task, an instruction of one word or
  beginning with a line break, PA8's cases, the brief's limit with three tasks.

## MG10: messages between agents are visible

**Result:** when an agent messages another task's agent with its own tool, both
tasks show that it happened.

- **What exists:** nine `SendMessage` calls in the five sessions, six to
  another task and three to the sender's own reviewer. The journal has each as
  a `tool_started` with no recipient. In the transcripts the recipient is
  another session's name (its task's title), a socket path
  (`uds:/tmp/cc-socks/….sock`) or a subagent's id.
- **How:** first check that the hook's payload carries the same field and that
  a name and a socket can each be matched to one task for certain (names can
  repeat and change, MG5). If not, stop and record that.
  If it can: a record of sender, recipient and time, shown on both rows, never
  the message's text. An older runtime stops reading the journal at a kind it
  doesn't know (Known limits), so settle that first. Messages to an agent's own
  subagents don't count.
- **Checks:** two tasks, a subagent, an unknown recipient, an older runtime on
  the same data.

## MG11: the machine's load is a known fact

**Result:** Noon's user and its agents can see that the machine is overloaded.

- **What exists:** nothing in the runtime, Core or the app reads the load.
- **How:** the runtime samples load average and core count, every 30 s while a
  task runs. Past a threshold held for a minute, the status bar says so and
  `noon_status` adds one line with the numbers ("load 47 on 18 cores; tests
  with time limits may fail"). A host reports its own. Take the threshold from
  a few recorded sessions.
- **Not included:** pausing, queueing or limiting anyone's builds. Noon doesn't
  stop agents; a queue would be a product decision with these numbers in hand.
- **Checks:** an injected load above, below and around the threshold; Linux and
  macOS; no sampling with no task running; the off-screen render.

## MG12: warm starts, and room for the next task

**Result:** a new task doesn't rebuild everything, and finished workspaces
don't fill the limit.

**MG12a, warm build folders. Measure first, then decide.**
- **What exists:** `task_setup.rs` copies ignored folders into a new workspace,
  as clones on APFS, but only for patterns the user typed.
  `project_setup.rs:80` already recognises build folders.
- **First:** clone `Runtime/target` into a new workspace here and compare the
  first `cargo test --no-run` and private Debug build with a cold one, in time
  and in disk space afterwards. Unknown: whether Cargo and Xcode reuse a
  folder made at another path, and what a clone taken during a build does.
- **Then:** if the first build takes less than half the time, New Task offers
  the folders it recognised, already ticked, with their size. If not, record
  the numbers and close this half.
- Never a folder Git tracks, never `.env` or another file that could hold a
  secret, and never the project's own folder shared for writing.

**MG12b, freeing**
- **What exists:** `auto_free.rs` frees merged workspaces under PL13's rules
  once the user picks 1, 3 or 7 days (`auto_free_days`). Starting a task at the
  20-worktree limit fails.
- **How:** at the limit, the error offers the
  workspaces that can be freed. Unset means 3 days (a stored
  "never" stays never), and a start at the limit first frees the oldest
  workspace that already passes every rule, and says which.
  - The proof doesn't change: merged, clean, nothing ignored that Noon doesn't
    recognise, no program working in it, no agent running.
  - People upgrading are told before the first freeing.
- **Checks:** `test_auto_free.py`: at the limit with one, none, and one
  workspace that changes during the check; a stored never; two starts at once
  free one workspace each.

## MG13: measure again

**Result:** numbers that say whether this worked.

- Turn `build/ManagedAgents/`'s scripts into one read-only script under
  `scripts/`, which takes a time range and reports:
  - each landing's delay for each running task, and whether the main agent or a
    subagent received it;
  - contested writes with and without an earlier note;
  - notes per agent, and news told twice or told when false;
  - Git's writes journaled as edits.
- It prints counts and ids, never a prompt, a command or a message.
- **Bars, on a session of five or more tasks:** no landing taken by a subagent;
  no false "old versions"; no merge journaled as edits; every landing told
  within the agent's next two tool calls; at most 5 of 50 contested writes with
  no note.
- Use the user's ordinary sessions. Starting agents only to measure costs
  money and waits for their word, like PA9 and PA10.

---

## Left out, with why

- **Holding or refusing an edit, claims and intents.** Decided against on
  November 6 (AC6). Nothing seen here reopens it: the agents acted sensibly on
  what they were told, when they were told it.
- **A message channel of Noon's own.** The providers have one.
- **Showing a task's work in other worktrees.** `7e789900` read as "no changes"
  while it worked in one. Noon sees Claude Code's file tools there, but these
  agents used the shell. MG7 tells the others when that work lands; the rest
  needs shell paths followed outside the workspace.
- **Shell reads that begin with `cd "$(…)"`.** 12 of 320 commands. Noon follows
  nothing after a substitution, by the contract's rule.
- **Raising the 20-worktree limit.** Done since: WL removed it (December 22).
- **Merging duplicate builds across tasks.** A shared build folder makes tasks
  wait for each other's locks. See MG12a's numbers first.
