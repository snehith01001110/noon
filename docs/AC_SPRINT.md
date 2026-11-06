# The agents' coordination sprint (AC0–AC6)

Written by Fable 5.1 on November 6, 2026, at the user's request: a proper
review of how Noon's agents should learn what the others are working on,
with token use, scalability, reliability and maintainability in mind, and a
sprint of tickets for Opus. Nothing here is implemented. This replaces N5
(TICKETS.md) and the map platform plan's AG1–AG5; AG0 was done as N4.

## Who executes, and the rules

- **Executor and reviewer: Opus 5.5 at medium effort or higher**, as for
  N1–N9 (the user's standing override). Each ticket: one branch, one
  observable result, its checks, one fresh Opus review (`Agent` with
  `model: opus`, blockers and majors only), repairs confirmed by the same
  reviewer, a merge into `main`, a push, Play updated (CLAUDE.md). Review
  minors go to FOLLOW_UPS.md the same day.
- AGENTS.md holds: never release, never touch the user's data folder,
  push `main` after each merge with `noon-sparkle-key.txt` untracked, one
  implementation at a time (the next may start in its own worktree while
  one is in review), merges in order.
- The real agents (Claude Code 2.1.319, Codex 0.166.0) run only through
  the real-agents tier's guards (`scripts/test_real_agents.py`:
  `ATLAS_REAL_AGENTS=1`, disposable repositories, private app data,
  stand-in package managers, prompts typed only on a quiet screen), on the
  user's November 5 permission. A paid run is never a reviewer's check:
  reviewers read the records.
- Stop and report only when blocked by something the user owns. The three
  decisions below have recommendations; take them as decided unless the
  user says otherwise before the ticket that needs them.

## The question

Noon runs several agents on one repository, each in its own workspace.
Today each agent knows nothing about the others. Noon knows a great deal:
every file each task changed (the code graph's overlays), each agent's
last touched file, which pairs of tasks share files or import each other's
changes, and whether a merge is predicted to conflict (CO1–CO7). The
question is how that knowledge should reach the agents, so that two agents
don't make conflicting changes they discover only at merge time, without
spending the user's tokens, slowing the agents, or adding a channel that
fails quietly.

## What the research says

Sources are listed at the end. What follows is what they say, then what it
means here.

**1. Agents talking to each other directly is the costly, fragile way.**
Anthropic's multi-agent research system runs subagents in separate
contexts and has them report condensed findings to a lead; "multi-agent
systems use about 15× more tokens than chats", and vague task boundaries
produced duplicate work. Cognition's two principles: "Share context, and
share full agent traces, not just individual messages" and "Actions carry
implicit decisions, and conflicting decisions carry bad results". Claude
Code's own agent teams (teammates with a shared task list and a mailbox)
still warn that two teammates editing one file overwrite each other.
Direct messages also need both agents awake: a message lands only at a turn
boundary, and an idle or ended agent never reads it. Across providers
(Claude Code and Codex) there is no shared mailbox at all.

**2. A shared board read selectively beats broadcasting.** The blackboard
architecture (LbMAS, arXiv 2507.01701) gets its token savings from a
control unit that activates only the agents that need to act, not from the
board itself. Noon is that board, and it already holds ground truth: what
each agent changed is observed from the file system and Git, not
self-reported.

**3. Facts beat declarations.** The open-source tools that coordinate
agents on one repository converge on claims rather than locks (a lock held
by an agent that died deadlocks the rest; claims expire; AgentClaim treats
two agents as conflicting only when they edit the same region), single
ownership for a few hot files, and the warning that the worst collisions
are semantic and invisible to Git. Declarations cost tokens and are
forgotten; what an agent actually changed is free to observe.

**4. Tool definitions are the standing cost; results through the model are
the variable cost.** Anthropic's "Code execution with MCP": loading every
tool definition up front and passing intermediate results through the
model dominate token use (150,000 → 2,000 tokens in its example). Its
"Writing effective tools for agents": few, consolidated tools (a search
tool over a list tool); names and natural language over ids;
`response_format` concise/detailed (72 vs 206 tokens in its example);
pagination and truncation; descriptions written for a new team member;
MCP annotations for read-only and destructive tools; evaluate on real
transcripts (a rewritten description made later agents 40 % faster).
Claude Code defers MCP tool definitions behind a search tool once they pass
a threshold (about 10 % of the context or 10K tokens, per third-party
write-ups); Codex has deferred tools too (`omit_tools_from`
`direct|deferred|code_mode`) and compacts input schemas past 5,000 bytes.
A small server stays loaded up front, so its definitions must be tiny.

**5. Both agents' hooks can speak to the model, at the moment it matters.**
This is the finding that shapes the design. Claude Code hooks return JSON;
`hookSpecificOutput.additionalContext` is added to the model's context on
`SessionStart` (startup, resume and after compaction), `UserPromptSubmit`,
`PreToolUse` (alongside the tool's result) and `PostToolUse`; it is capped
at 10,000 characters; a hook that only prints text on `SessionStart` or
`UserPromptSubmit` needs no JSON. `PreToolUse` can also `deny` (the reason
is shown to Claude) or `ask`. Codex hooks accept the same
`hookSpecificOutput.additionalContext` on `PreToolUse`, `PostToolUse`,
`UserPromptSubmit` and `SessionStart` ("added as developer context");
plain stdout on tool events is ignored; `ask` is unsupported, `deny`
blocks. Codex names its tools `Bash` (shell), `apply_patch` (edits; also
matched as `Edit` or `Write`) and `mcp__server__tool`; Claude's
`Edit`/`Write`/`Read` carry an absolute `tool_input.file_path`. Noon's
hooks already run on every one of these events for both agents
(`provider.rs`, `codex.rs`), with a 2 s timeout, and today print nothing.
A hook that speaks costs no tokens until it has something to say, needs no
new trust (the definitions don't change; Codex trusts hooks by hash,
AG-R4a), and reaches the agent when it is about to touch the contested
file, which no tool call can guarantee.

**6. Both agents take Noon's MCP server without asking, once its tools
are pre-approved (N4, November 6).** Claude Code: `--mcp-config` with
`--allowedTools mcp__noon__*` (allow rules take a glob only after a
literal `mcp__<server>__`); without it, the default permission mode asks
on every task. Codex: `-c mcp_servers.noon.*` with
`default_tools_approval_mode="approve"`; `"writes"` would also pass tools
annotated `readOnlyHint: true` ("prompts for tools that aren't marked
read-only"; a destructive annotation always needs approval, a read
annotation takes priority; per a third-party write-up, unannotated tools
count as writes). The runtime observes a task only with the agent's
default arguments, so the declaration is the runtime's own options. Claude
Code starts a stdio server with the session, kills it with
SIGINT→SIGTERM→SIGKILL, and in an interactive session does **not** restart
a server that exits: the server must never crash. Claude caps a tool
result at 25,000 tokens (a warning at 10,000); Codex at
`tools.<tool>.output_token_limit`.

**7. The MCP specification (2025-11-25)** keeps tool annotations
(`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`), which
clients must treat as untrusted unless the server is; adds
`structuredContent` and `outputSchema`; and asks that input validation
errors be returned as tool execution errors (`isError: true`) so the model
can correct itself. Resources and prompts aren't used here: Codex and
Claude Code expose them differently, and tools are the one surface both
treat alike. A2A is for remote, opaque agents over HTTP; it says nothing
about edits to one codebase and would add a transport for nothing.

## The decision

**Agents don't talk to each other. Noon tells each agent what the others
are doing, from facts, at the moment it matters, and answers when asked.**

1. **One fact model, two thin channels.** A single read-only module in the
   runtime answers four questions from the stores: who else is on this
   project and where; what is known about one file (who changed or touched
   it, what near it changed, whether a merge will conflict on it); what is
   new since the agent was last told; where a name lives and who is there.
   A hook adapter and an MCP adapter render its answers. Texts are
   templated and golden-tested; the tool table generates the schemas, the
   capability and the docs.
2. **Push when it matters (hooks).** A brief at the start of a session
   (and after a resume or compaction), a delta at each prompt when
   something changed, and a one-line note the first time the agent reads
   or edits a file another live task changed, touched or is predicted to
   conflict on. Nothing otherwise. Deduplicated per file per task.
3. **Pull on demand (MCP).** Three read-only tools: `noon_status`,
   `noon_file`, `noon_find`. Concise by default, bounded, every reply
   stamped with its freshness. Declared by the runtime with the tools
   pre-approved (N4), annotated read-only, with a two-sentence
   `instructions` text.
4. **Facts first, declarations later, measured.** No intent or claim tool
   in this sprint. AC6 runs two real agents on a contested file with the
   channels on and decides, from the recorded outcomes and token counts,
   whether agents still need to declare intent. If so, the claims ticket
   is written then (expiring, visible, never a lock).
5. **Never block, never write, never stale without saying so.** Hooks exit
   0 and print nothing on any error, within a self-imposed 500 ms. The
   server opens the stores read-only, writes nothing, bounds every reply,
   survives bad input, and says when its index is behind. Holding or
   denying an edit stays a separate product decision (ND2): the data for
   it exists after AC1; Codex cannot `ask`, only deny.
6. **The human sees what the agents were told.** Every note and every
   question becomes an activity record the app shows on the task, so the
   user can judge what Noon says and what it costs.

### Why not the alternatives

- **Direct agent-to-agent messages:** fails across providers, spends both
  agents' context on every message, lands only at turn boundaries, and
  repeats what Noon already knows (research finding 1).
- **A larger tool catalog (the plan's AG1–AG2: nine tools):** standing
  cost in every request and a deferral risk; the three consolidated tools
  answer the same questions (finding 4).
- **MCP resources or prompts:** not treated alike by both agents; tools
  are.
- **One HTTP server in the runtime instead of a stdio server per task:**
  saves little (a stdio server is one idle Rust process of a few MiB per
  task) and adds a port, a token, and a less-travelled path in both
  agents. Both agents start stdio servers for every session today.
- **Reading the agents' prompts or transcripts to know their intent:**
  Noon never reads them (release scope). Each task's *title* is the user's
  own instruction, already shown in the app; its first line is the one
  piece of "why" Noon can share (decision 2 below).
- **Intents or claims first (the plan's AG3):** tokens and an unreliable
  habit before the facts are even delivered; AC6 measures whether they're
  needed (finding 3).
- **Denying edits on contested files:** a product decision the user hasn't
  taken (ND2); research prefers claims to locks, and Codex can't `ask`.

### Token budget (the bars; estimates at 4 characters a token, measured in AC0)

| Cost | Estimate | Bar |
| --- | --- | --- |
| Three tool definitions, in every request (cached prefix) | 1,566 characters ≈ 400–520 tokens | ≤ 600 tokens |
| Server `instructions` | 282 characters ≈ 70 tokens | ≤ 100 tokens |
| Session brief (start, resume, compaction) | ≈ 80 tokens | ≤ 150 tokens |
| Prompt delta | 0 when nothing changed | ≤ 100 tokens, and 0 in at least 4 of 5 prompts in the collision scenario |
| Collision note | ≈ 35 tokens | ≤ 60 tokens, once per file per task per 10 minutes |
| `noon_status` concise / full | — | ≤ 300 / ≤ 1,500 tokens |
| `noon_file` | — | ≤ 250 tokens |
| `noon_find` (10 results) | — | ≤ 400 tokens |

For comparison: a 2-hour task runs hundreds of tool calls; a single `Read`
of a 300-line file is about 3,000 tokens.

### Reliability and scale (the bars)

- A hook adds ≤ 30 ms at p95 (the stores opened read-only per call; the
  code graph's `overlays_path` index serves "who changed this path"); it
  never exits non-zero because of Noon; it prints nothing it isn't sure of.
- A tool answers in ≤ 300 ms typical, 2 s at most (then `isError` "Noon's
  index is busy"); SQLite busy timeout 1 s, not 5.
- Ten tasks on a 20,000-file project (the realistic soak): the server
  processes idle at a few MiB each; 50 servers started and stopped leave
  no process and no file.
- The server never exits on input: every request is `catch_unwind`, bad
  JSON is skipped, an unknown method is a JSON-RPC error, bad arguments
  are `isError` text.
- Every reply says how fresh it is (`as of 12 s ago`; "the index is
  behind: a map is being made"). A fact older than 60 s is said so.
- The stores are read as the runtime writes them (WAL, read-only
  connections, as the inspection lane already does).

### Maintainability (the shape)

- `Runtime/src/agents/`: `facts.rs` (the questions), `text.rs` (the
  templates, golden-tested), `hooks.rs` (the two hook adapters), `mcp.rs`
  (the server), `tools.rs` (the one table: name, description, schema,
  annotations, from which `tools/list`, the docs' table and the capability
  are generated, as EN3d generates analyzer names).
- Nothing new in the app except showing the records (AC5).
- Texts are short sentences in the help's voice. Agents are named as the
  user sees them.

---

## AC0: the measuring stick

**Why.** Every bar above is a guess until measured, and "it saves tokens"
needs a before and after. The stand-in model the hooks check already uses
(`scripts/check_claude_hooks_installed.py`: a model on 127.0.0.1) sees
every request body, so the standing cost and the notes can be measured
exactly, unpaid.

**Result.**
1. `scripts/measure_agent_channels.py`: starts a Claude Code task through
   Noon's runtime against the stand-in model and records, per request: the
   bytes of tool definitions (by server), the system prompt's MCP
   instructions, and every `system-reminder` carrying Noon's text. It
   reports characters and an estimate in tokens (the stand-in can't count
   real tokens; the paid run below can). A Codex variant if Codex can be
   pointed at a stand-in (`model_provider` with a base URL); otherwise
   Codex is measured in the paid run only.
2. The collision scenario in the real-agents tier
   (`scripts/test_real_agents.py`, opt-in): two tasks on one disposable
   repository, a Claude Code and a Codex task, each asked to change the
   same function in `shared.py` in a different way, then a merge. Recorded
   under `build/Agents/ac0/`: each task's screen and states, what Noon
   told it (nothing yet), whether it noticed the other, the merge's
   outcome, and the tokens per turn: Codex from a `PostModelRequest` hook
   the **test's own** wrapper adds (`token_usage`; never Noon's hooks, whose
   definitions stay fixed), Claude from the transcript's `usage` fields
   (the hook payload's `transcript_path`; a disposable task, so the policy
   of never reading transcripts isn't touched).
3. The baseline numbers in the worktable, and the bars above confirmed or
   corrected in this file.

**Checks.** The stand-in measurement runs in `verify.sh agents`' dry part
(no account); the scenario once, paid. **Size.** M. **Docs:** this file's
bars.

## AC1: the facts

**Why.** Both channels answer the same questions; one module answers them,
from the stores, read-only, and nothing else does.

**Result.** `Runtime/src/agents/facts.rs`, given a data folder, a project
and a session:
- `others()`: the project's other tasks the runtime has, live first: name
  as the user sees it, provider, state (working, waiting, review, ended),
  the first line of its title (≤ 60 characters; decision 2), files changed
  (added/modified/deleted), the top 3 systems by files (the footprint,
  `query::footprint`), last touched file and when.
- `file(path)`: who changed it (status, when), who last touched it (kind,
  when), the files near it others changed (imports both ways, depth 1,
  `coordination::dependencies`), whether a forecast predicts a conflict in
  it and with whom.
- `shared()`: the files this task shares with each other task, the
  delete/modify warnings, the forecast per pair and against the branch,
  the merge order's place.
- `find(query, limit)`: files and systems whose path or name contains the
  query (the code graph's `files` and the publication's systems), each with
  the live tasks working there.
- `since(told)`: what changed since a given state (new tasks, tasks ended,
  new shared files, a forecast that turned), for the prompt delta.
- Every answer carries `as_of` (the newest overlay `listed_at`, the touch's
  `at`, the forecast's `computed_at`) and `behind` when the base is
  building or the overlay is stale.
What it needs, all in this ticket:
- `Database::open_read_only` (`database.rs`): a read-only, no-follow
  connection with a 1 s busy timeout, no pragmas written, no migration, no
  `quick_check`; the sessions and `presence::all`.
- The runtime writes each project's newest forecasts to
  `architecture-v1/<project>/forecast.json` (atomic rename, ≤ 64 KiB,
  after each change of `ProjectForecast.serial`; the serial inside), so a
  process outside the runtime can read them; `forecast::Reader` is
  unchanged for the app.
- Agent names from `agent-identities-v1.json` in the data folder (schema 1,
  ≤ 256 KiB, read-only; a missing or invalid file falls back to "the Codex
  task started at 10:02").
- Bounds: each answer under 16 KiB of text facts; `file` ≤ 16 near files;
  `find` ≤ 50.
**Bar.** With `test_coordination.py`'s fixture (and a synthetic 10 tasks ×
5,000 files one): `others`, `file`, `shared` each ≤ 20 ms; `find` ≤ 50 ms;
`near` ≤ 300 ms; answers equal to `project.coordination.read`,
`session.footprint` and `project.map.file_edges` for the same inputs.

**Checks.** `cargo test` (unit, with a read-only data folder: the module
opens nothing writable: checked by `chmod -w` on the folder in the test);
`scripts/test_agent_facts.py` against the coordination fixture (equality,
timings, the forecast file written and read, names resolved, freshness
fields). **Size.** M. **Docs:** ARCHITECTURE (the agents module),
PROTOCOL (the forecast file's shape, named as internal).

## AC2: told when it matters

**Why.** The agent that is about to edit a contested file needs one
sentence then, not a tool it may not think to call. The hooks are already
there, trusted, and silent.

**Result.** `claude-event` and `codex-event` reply, after forwarding their
event as today:
- `SessionStart` (startup, resume, compact): the brief. Other live tasks,
  one line each (name, provider, title, files, top system, last edit);
  then the files this task shares and any predicted conflict; then one
  sentence naming the tools when the server is declared (AC4). Nothing
  when the task is alone on its project.
- `UserPromptSubmit`: the delta since the last brief or delta, or nothing.
- `PostToolUse` on `Read`, `Grep`, `Glob` (Claude) and on a finished shell
  command whose plainly read files Noon already extracts (both agents): a
  note when a read file is contested.
- `PreToolUse` on `Edit`, `Write`, `MultiEdit` (Claude) and `apply_patch`
  (Codex; the paths from the patch's `*** Update File:`/`*** Add File:`/
  `*** Delete File:` lines, read from the payload before the 16 KiB command
  limit applies): a note when the file is contested.
- A path is **contested** when another live task of the project has it in
  its overlay, last touched it within the live window, or a forecast
  predicts a conflict in it.
- The note (≤ 240 characters): who, provider, title, what and when, and
  the forecast if it conflicts: "Noon: Agent 2 (Codex, “Fix login
  redirect”) modified this file 3 min ago; a merge is predicted to conflict
  in it. noon_file has the details." Said once per (task, path) per 10
  minutes, again when the fact changes (another changer, a forecast turned
  to conflicts); the state in `told.json` in the task's hooks folder
  (`atlas-hooks-*`, `atlas-codex-*`), never in the stores.
- Output as each agent reads it: Claude and Codex both
  `{"hookSpecificOutput": {"hookEventName": <event>, "additionalContext": …}}`
  (Codex ignores plain text on tool events). `SessionStart` and
  `UserPromptSubmit` may print plain text; JSON is used for all for one
  code path.
- Each note sent is also a datagram to the task's events socket, as an
  `advice` observation (kind, path, the text) for the activity journal
  (AC5 shows it).
- Off switch: an environment variable the runtime sets per task
  (`ATLAS_AGENT_NOTES=0`), read by the hook; the hook definitions don't
  change (no new trust prompt for Codex).
- Never a non-zero exit for Noon's reasons, nothing printed on any error,
  a 500 ms self-deadline inside the 2 s hook timeout.
**Bar.** The hook's added time ≤ 30 ms at p95 on the 10 × 5,000 fixture;
every note ≤ 240 characters; the stand-in model (AC0) receives the brief
in its first request and the note in the request after the contested
`Read`, and nothing Noon-written in the others.

**Checks.** `cargo test` golden tests of every text (brief, delta, note,
each situation); `scripts/check_claude_hooks_installed.py` extended with a
second task on the same fixture repository (the stand-in sees the brief
and the note; a task alone sees nothing); `check_codex_hooks_installed.py`
extended where it can run a turn, otherwise the payload fixtures;
`test_agent_facts.py` for `told.json`'s dedupe and expiry; the real-agents
scenario (AC0) once more with notes on, recorded. **Size.** M. **Docs:**
PROVIDER_RELEASE_CONTRACT (what Noon says to agents and when), Help ("What
Noon tells your agents"), PROTOCOL (the `advice` observation).

## AC3: asked on demand

**Why.** Planning needs questions hooks can't anticipate: before touching
a module, an agent asks who is there.

**Result.** `atlas-runtime mcp --data-dir D --project P --session S
--events SOCK`: a stdio MCP server (JSON-RPC, one message a line;
`initialize` negotiating 2025-06-18 or 2025-11-25, `ping`, `tools/list`,
`tools/call`, notifications ignored), read-only, with three tools from one
table (`tools.rs`):
- `noon_status(detail: concise|full)`: this task (files changed by
  system), the other tasks (as the brief), shared files, forecasts, the
  merge order's place.
- `noon_file(path)`: AC1's `file`, in prose, with the near files named.
- `noon_find(query, limit)`: AC1's `find`.
Every tool: `annotations {readOnlyHint: true, destructiveHint: false,
idempotentHint: true, openWorldHint: false}`, a description written for a
new teammate (when to call it), `inputSchema` with `additionalProperties:
false`, no `outputSchema` (text replies; `structuredContent` can come
later without changing names). `instructions` (≤ 300 characters) say what
Noon is and that the tools never change anything. Replies are text, with
`as of` on every one; concise under 1,200 characters, `full` under 6,000;
a cut is said ("and 12 more; ask with detail: full"). Bad arguments are
`isError` text that shows the right form. Each call ≤ 2 s (then `isError`
"busy, try again"); each tool call is also an `asked` observation (tool
name and the path argument, nothing else) to the events socket. The server
never writes (a data-folder hash before and after a run proves it), never
exits on bad input, exits cleanly on EOF and SIGTERM, and runs one request
at a time (Codex `supports_parallel_tool_calls` stays false). Capability
`mcp_v1`, and P1.13a: the capability list becomes one table generating the
runtime's strings and Core's list (this is the first ticket adding a
capability since EN3d).
**Bar.** `scripts/test_mcp.py`: protocol conformance (the SDK-free
exchange N4's stub used, plus error cases), each tool's answer equal to
AC1's facts on the coordination fixture, every reply within its bound, 50
servers started and killed leave no process, a 1 MiB garbage line is
skipped, a killed client ends the server within 1 s, the tool-definition
JSON ≤ 1,800 characters.

**Checks.** `cargo test`, `test_mcp.py`, the fast gate (the capability
table's generated files checked). **Size.** L. **Docs:** PROTOCOL (the
server, its tools, generated table), ARCHITECTURE.

## AC4: declared, and the task knows

**Why.** The server is useless undeclared; declared wrongly it prompts on
every task (N4).

**Result.**
- Claude Code: the runtime adds `--mcp-config <session file>` (in the
  task's private tmp folder, the server's command and args) and
  `--allowedTools mcp__noon__*` to the arguments it already passes
  (`Observer::args`, `resume_args`); never `--strict-mcp-config`.
- Codex: `-c mcp_servers.noon.command=…`, `args=[…]`,
  `startup_timeout_sec=5`, `tool_timeout_sec=5`,
  `default_tools_approval_mode="approve"` beside the hook options
  (`hook_args`); the annotations make `"writes"` work too.
- The brief's last sentence names the tools (AC2); the effective prompt
  is unchanged (zero tokens).
- The switch (decision 1): on for every task by default; a Settings
  toggle "Agents may ask Noon" turns the server off (the hooks' notes stay
  with tier A observation); the runtime reads it per launch.
- The declaration is checked by `scripts/test_mcp_trust.py` extended to
  the real server (one paid run per provider: the agent lists the tools
  when asked, calls `noon_status`, no dialog about the server or its tools
  on either task), and by the stand-in measurement (AC0): the request
  body holds Noon's three tools and instructions and nothing else of
  Noon's.
**Bar.** The standing cost measured ≤ 600 tokens (estimated) of tool
definitions plus ≤ 100 of instructions; no prompt on two tasks in a row
for each provider.

**Checks.** `cargo test` (the arguments), `test_mcp_trust.py`, the
stand-in measurement, `test_task_context.py` unchanged. **Size.** M.
**Docs:** PROVIDER_RELEASE_CONTRACT (the declaration, as N4 wrote it, now
final), Help, the checklist ("an agent asked who else is working on a file
names the other task", "Noon's note appears in the agent's transcript when
it reads a shared file").

## AC5: the human sees it

**Why.** What Noon says to agents is part of what the user is paying for
and must be able to judge.

**Result.** The `advice` and `asked` observations reach the app through
the activity feed: the task's hover card and Coordination popover list the
last five ("Told Agent 1: Agent 2 modified Runtime/src/auth/session.rs 3
min ago", "Asked Noon about session.rs"), the row shows a small count, and
the Tasks list's activity text includes them. Help explains them in a
paragraph. Nothing is written to disk by the app for this.

**Checks.** `test_inspection_coordinator.swift` or `test_session_inspector.sh`
for the rows; the Debug build; a checklist row. **Size.** S.

## AC6: the proof, and the decision on intents

**Why.** The sprint's claim is that facts delivered at the right moment are
enough. Measure it before adding declarations.

**Result.** The collision scenario (AC0) run three times per provider
pairing (Claude–Codex, Claude–Claude, Codex–Codex) with AC2–AC4 on,
recorded under `build/Agents/ac6/`: when each agent was told, what it did
next (read the other's change, chose another file, asked `noon_file`,
carried on), the merge's outcome, and tokens per turn against AC0's
baseline. The worktable records the numbers against the bars. Then the
decision, written in this file:
- if in every run at least one agent avoided or resolved the collision
  after being told, and the merge needed no manual conflict resolution:
  intents are **not needed now**; the ticket for claims is noted as future
  work;
- otherwise, **AC7 is written here** before anything else: `noon_claim`
  (paths or a system, a note ≤ 200 characters, expiring after 30 minutes
  of inactivity, visible on the token and the row, never a lock, Codex
  `default_tools_approval_mode` covers it), its display, and the brief
  naming claims.
Either way, ND2 (hold or deny) returns to the user as a decision with the
evidence.

**Checks.** The recorded runs; the numbers in the worktable. **Size.** M
(mostly agent time, a few dollars).

---

## Order and parallelism

AC0 → AC1 → AC2 and AC3 in parallel (both on AC1's module) → AC4 → AC5 →
AC6. About two to three executor days. N6–N9 (TICKETS.md) follow AC6.

## Decisions for the user (recommendations stand unless overruled)

1. **Default on.** Every task gets the notes and the tools; a Settings
   toggle turns the tools off. Recommended: on, because the value is
   collective (an agent that isn't told collides with the ones that are),
   the standing cost is bounded and measured (AC0), and the notes cost
   nothing until a collision is near.
2. **Other tasks' titles in what agents are told.** A task's title is the
   user's own instruction, shown in the app already. Recommended: yes, the
   first line, 60 characters, because "why" is what lets an agent decide
   (Cognition's second principle), and it costs about 15 tokens.
3. **Hold or deny stays off (ND2).** Recommended: yes, until AC6's
   evidence; Claude could `ask`, Codex only deny.

## Done when

- AC0's baseline and AC6's numbers are in the worktable, with the bars met
  or the misses recorded with their reasons.
- Both real agents, on two tasks in a row each, received the brief, a
  collision note on a contested file, and answered `noon_status` with no
  dialog about Noon's server (records in `build/Agents/`).
- `verify.sh full` passes; the hooks' p95 and the server's bounds are in
  the tests; the help and the provider contract describe the channels.
- The user's hands-on: start two tasks on one file in Play and watch the
  notes appear on the task cards.

## Sources

Read on November 6, 2026. Official documentation first; third-party
write-ups are marked.

- Claude Code hooks reference: https://code.claude.com/docs/en/hooks
  (events, `additionalContext` on SessionStart, UserPromptSubmit,
  PreToolUse, PostToolUse; 10,000-character cap; exit codes; matchers for
  `mcp__` names; async hooks).
- Claude Code MCP: https://code.claude.com/docs/en/mcp (`--mcp-config`,
  `--strict-mcp-config`, plugin server names `mcp__plugin_<plugin>_<server>__<tool>`,
  `MAX_MCP_OUTPUT_TOKENS` 25,000, stdio lifetime and no restart in
  interactive sessions).
- Claude Code permissions: https://code.claude.com/docs/en/permissions
  (`mcp__<server>__*` allow rules; the server segment must be literal).
- Codex hooks: https://learn.chatgpt.com/docs/hooks (events,
  `hookSpecificOutput.additionalContext` as developer context, plain
  stdout ignored on tool events, `ask` unsupported, tool names `Bash`,
  `apply_patch`, trust by hash).
- Codex configuration reference:
  https://learn.chatgpt.com/docs/config-file/config-reference and
  https://learn.chatgpt.com/docs/extend/mcp.md (`mcp_servers.<id>` keys,
  `default_tools_approval_mode` `auto|prompt|writes|approve`, `writes`
  "prompts for tools that aren't marked read-only", `tool_timeout_sec`,
  `tool_input_schema_max_bytes` 5,000, `omit_tools_from`).
- Codex approvals: https://learn.chatgpt.com/docs/agent-approvals-security.md
  (a destructive annotation always needs approval; a read annotation takes
  priority).
- MCP specification, tools and the 2025-11-25 changelog:
  https://modelcontextprotocol.io/specification/2025-06-18/server/tools,
  https://modelcontextprotocol.io/specification/2025-11-25/changelog.
- Anthropic, "Writing effective tools for agents":
  https://www.anthropic.com/engineering/writing-tools-for-agents.
- Anthropic, "Code execution with MCP":
  https://www.anthropic.com/engineering/code-execution-with-mcp.
- Anthropic, "How we built our multi-agent research system":
  https://www.anthropic.com/engineering/multi-agent-research-system.
- Cognition, "Don't build multi-agents":
  https://cognition.com/blog/dont-build-multi-agents.
- Han & Zhang, "Exploring Advanced LLM Multi-Agent Systems Based on
  Blackboard Architecture", arXiv 2507.01701.
- Third-party: Claude Code tool search write-ups
  (https://claudelog.com/faqs/what-is-tool-search-in-claude-code/,
  https://atcyrus.com/stories/mcp-tool-search-claude-code-context-pollution-guide);
  Claude Code agent teams reverse-engineering
  (https://dev.to/nwyin/reverse-engineering-claude-code-agent-teams-architecture-and-protocol-o49);
  Codex `writes` approval mode
  (https://codex.danielvaughan.com/2026/07/24/codex-cli-writes-app-approval-mode-mcp-tool-annotations-read-only-hint-approval-flow/);
  AgentClaim (https://github.com/volkangunay/agentclaim) and the
  claims-not-locks guidance
  (https://theagenticteamreport.com/posts/merge-conflict-prevention-when-multiple-agents-edit-the-same-repo).
- Noon's own records: N4's trust spike (`build/Agents/ag0/`,
  PROVIDER_RELEASE_CONTRACT "An MCP server Noon declares"); the hooks
  (`Runtime/src/provider.rs`, `codex.rs`); the stores
  (`Runtime/src/codegraph/store.rs`, `database.rs`, `presence.rs`); the
  coordination reads (`codegraph/coordination.rs`, `coordination/forecast.rs`);
  the agent names (`Core/Sources/AtlasCore/AgentIdentity.swift`).
