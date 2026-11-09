# The agents' coordination sprint (AC0–AC6)

**Completed November 6, 2026** (AC0–AC5 landed; AC6 researched, and the
user accepted its conclusion: no AC7, no ND2). Kept as the design record of
how agents learn about each other; the results are in HISTORY.md and the
behavior in PROTOCOL.md, the provider contract and Help. Nothing here is
open.

Written by Fable 5.1 on November 6, 2026, at the user's request: a proper
review of how Noon's agents should learn what the others are working on
(token use, scalability, reliability, maintainability), and a sprint of
tickets, written before any was implemented. It replaced N5 (TICKETS.md) and the
map platform plan's AG1–AG5; AG0 was done as N4.

**Executor and reviewer: Opus 5.5 at high effort** (the user's instruction,
November 6). The tickets are written for a session that starts with no
memory of this research: every judgment call is made here, the texts and
shapes are given, and each step names its file.

## For the executor: how to work these tickets

**Start.** Read AGENTS.md and the worktable's Next. One ticket at a time.
**A session running as a Noon task works in that task's own workspace**
(AGENTS.md, "Work where Noon can see you"): bring its branch up to `main`
(`git merge --ff-only main`, or merge `main` in), commit there, get the
review, repair, then land it with `git -C ~/Documents/atlas merge --ff-only
<the task's branch>` while that checkout is clean and on `main`. A session
started outside Noon uses a worktree from `main` in `~/Developer`, removed
when merged. Never rebase a pushed branch, never force-push. Push `main`
after `git ls-files | grep -c noon-sparkle-key` prints 0, then update Play
(CLAUDE.md: `git -C ~/Developer/atlas-play status --porcelain` empty, then
`checkout --detach main`). Keep logs under `build/AC<N>/` of the main
checkout.

**Checks you run** (from the workspace; `export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH" ATLAS_TEST_TMPDIR="$PWD/build/test-fixtures"`):
- Rust: `cargo fmt --manifest-path Runtime/Cargo.toml --all --check`,
  `cargo clippy --locked --manifest-path Runtime/Cargo.toml --workspace --all-targets -- -D warnings`,
  `cargo test --locked --manifest-path Runtime/Cargo.toml --workspace`.
- Python suites: `ATLAS_RUNTIME="$PWD/Runtime/target/debug/atlas-runtime" python3 scripts/<suite>.py`
  after `cargo build --locked --manifest-path Runtime/Cargo.toml`.
- The app: `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build build`
  (private Debug build; never launch it). Swift harnesses:
  `bash scripts/test_session_inspector.sh`, `bash scripts/test_inspection_coordinator.sh`
  (needs `ATLAS_RUNTIME`).
- Tiers: `scripts/verify.sh fast` (every merge), `runtime` and `app` when
  the ticket touches them.
- Real agents (paid, the user's login): only through
  `ATLAS_REAL_AGENTS=1 python3 scripts/test_real_agents.py -v <Test.method>`
  or `scripts/test_mcp_trust.py`, at most one run per ticket unless the
  ticket says otherwise. Reviewers never run them; they read the records.

**The review.** One fresh Opus 5.5 subagent (`Agent`, `model: opus`) per
ticket, blockers and majors only, given: the worktree, the commit, this
file's ticket, the checks and their logs, AGENTS.md's rules, and a list of
what to probe (each ticket ends with one). Repair, then ask the same
reviewer to confirm. Minors go to FOLLOW_UPS.md the same day.

**Decisions already taken (don't ask the user again):**
1. The notes and tools are **on for every task**; a Settings toggle turns
   the tools off (AC4).
2. **Other tasks' titles** (the user's own instruction, first line, 60
   characters) are included in what an agent is told.
3. **Holding or denying** an edit on a contested file stays **off**; AC6
   returns ND2 to the user with evidence.

**Pitfalls found on November 6 (each cost time once):**
- The runtime refuses an observed task whose `session.args` aren't the
  agent's defaults ("Prompt submission/observation requires a supported
  matching provider with default arguments"). Noon's own options go into
  `ClaudeObserver::args`/`resume_args` (`Runtime/src/provider.rs` ~225) and
  `CodexObserver::hook_args` (`Runtime/src/codex.rs` ~417), never into
  `session.args`. A test that needs extra agent options wraps the agent in
  a shell script (`scripts/test_mcp_trust.py`, `wrapped`).
- Codex trusts hooks by the hash of their definitions. Changing Noon's hook
  definitions means one more "hooks are new or changed" prompt for the
  user. AC2 changes none (it changes what the hook *prints*); AC4 adds
  `-c mcp_servers.*`, which aren't hooks (N4 saw no prompt).
- The hook commands know nothing about the data folder or the project
  today (`claude-event` takes endpoint, session, workspace; `codex-event`
  reads `ATLAS_CODEX_*`). AC2 passes `ATLAS_DATA_DIR` and `ATLAS_PROJECT_ID`
  as environment variables set by the supervisor (`Runtime/src/supervisor.rs`
  ~441–491, where `command.env` is set) for both agents: environment
  doesn't change a hook's hash, and both agents run hooks with the agent's
  environment.
- Claude Code names a plugin's MCP tools `mcp__plugin_<plugin>_<server>__<tool>`.
  Use `--mcp-config` (names `mcp__noon__<tool>`) with
  `--allowedTools mcp__noon__*`; never `--strict-mcp-config` (it would drop
  the user's own servers).
- Claude Code does not restart a stdio MCP server that exits during an
  interactive session. The server must never exit on input.
- `Database::open` (`Runtime/src/database.rs` ~315) writes (WAL, pragmas,
  migrations, `quick_check`). The hook and the server use the read-only
  opener AC1 adds, never `open`.
- The code graph may not exist yet (`codegraph::query::open` returns
  `None`): every fact handles "no index yet" with a sentence, not an error.
- Both hook definitions have `timeout: 2` (seconds). Keep hook work under a
  500 ms self-deadline; on any error print nothing and exit 0.
- Since SK2b a supervisor whose control pipe closes before its agent runs
  exits 0 silently; tests driving `atlas-runtime supervise` keep stdin open
  (`test_workspace_ownership.py`, `supervise`).
- The harness refuses `sleep` chained in a command; wait in Python or a
  background loop.
- `verify.sh app`'s `test_file_viewer.sh` has a keystroke timing check that
  fails under load (107 vs 102 ms seen); rerun it alone before calling it
  a failure.
- The versions these tickets were verified against: Claude Code 2.1.319,
  Codex 0.166.0. If `claude --version` or `codex --version` moved, run
  `scripts/check_claude_hooks_installed.py`, `scripts/check_codex_hooks_installed.py`
  and `ATLAS_REAL_AGENTS=1 python3 scripts/test_mcp_trust.py` first and
  record what changed.

**Where things are** (line numbers approximate, November 6):

| What | Where |
| --- | --- |
| Claude hook definitions, `claude-event` (`forward_hook`), packets to the runtime | `Runtime/src/provider.rs` ~150–210 (hooks.json), ~225 (`args`), ~727 (`forward_hook`), ~835 (`batch_packets`), ~890 (`send_packets`), ~92 (`HookEvent`) |
| Codex hook options, environment, `codex-event` | `Runtime/src/codex.rs` ~40 (`EVENTS`), ~417 (`hook_args`), ~430 (`environment`), ~726 (`forward_hook`), ~1022 (`CommandInput`, 16 KiB) |
| The agent's environment and launch | `Runtime/src/supervisor.rs` ~436–491 |
| Hook events accepted by the journal (source, kind) | `Runtime/src/activity.rs` ~100–160 (`valid_packet`) |
| Capability list (`hello`) | `Runtime/src/server.rs` ~250; the app reads it in `Core/Sources/AtlasCore/RuntimeClient.swift` ~550 |
| Sessions, snapshot, `last_touches` | `Runtime/src/database.rs` (`Session` ~15, `open` ~315, `sessions` ~418, `snapshot` ~688); `Runtime/src/presence.rs` (`Touch` ~39, `all` ~197) |
| Code graph store and queries | `Runtime/src/codegraph/store.rs` (`open_read_only` ~659, `SessionRow`/`OverlayRow` ~307/357, `overlays_path` index), `query.rs` (`open` ~30, `footprint` ~996, `file_edges`), `coordination.rs` (`read` ~378, `dependencies` ~254) |
| Forecasts (in memory only) | `Runtime/src/coordination/forecast.rs` (`ProjectForecast` ~105, `Forecasts` ~137, `Reader::annotate` ~203) |
| Project folder | `Runtime/src/architecture/jobs.rs` ~235: `architecture-v1/<project id>/` (holds `codegraph.sqlite3`) |
| Agent names | `agent-identities-v1.json` in the data folder; format in `Core/Sources/AtlasCore/AgentIdentity.swift` ~92 (`{"schemaVersion":1,"agents":[{"sessionID","slot","name"?}]}`, ≤ 256 KiB) |
| The stand-in model that sees every Claude request | `scripts/check_claude_hooks_installed.py` (`StandInModel.do_POST` ~81) |
| The real-agents tier and N4's trust check | `scripts/test_real_agents.py`, `scripts/test_mcp_trust.py`, `scripts/mcp_stub_server.py` |
| Activity decoding in the app (`kind` is a String: new kinds decode) | `Core/Sources/AtlasCore/Activity.swift` ~16 |
| Hover card, Coordination popover, task rows | `Atlas/Views/AgentPresenceViews.swift`, `Atlas/Views/SessionInspector.swift`, `Atlas/Views/LiveSessionsView.swift` |
| Help, provider contract, protocol | `docs/NOON_HELP.md`, `docs/PROVIDER_RELEASE_CONTRACT.md`, `docs/PROTOCOL.md` |

## The question

Noon runs several agents on one repository, each in its own workspace.
Today each agent knows nothing about the others. Noon knows: every file
each task changed (the code graph's overlays), each agent's last touched
file, which pairs of tasks share files or import each other's changes, and
whether a merge is predicted to conflict (CO1–CO7). How should that reach
the agents, so two agents don't make conflicting changes they discover at
merge time, without spending the user's tokens, slowing the agents, or
adding a channel that fails quietly?

## What the research says

Sources at the end. Official documentation was read for every mechanism
relied on; third-party write-ups are marked.

1. **Agents talking to each other directly is the costly, fragile way.**
   Anthropic's multi-agent research system keeps subagents in separate
   contexts reporting condensed findings to a lead; "multi-agent systems
   use about 15× more tokens than chats"; vague task boundaries produced
   duplicate work. Cognition: "Share context, and share full agent traces,
   not just individual messages" and "Actions carry implicit decisions, and
   conflicting decisions carry bad results". Claude Code's agent teams (a
   shared task list, a mailbox) still warn that two teammates editing one
   file overwrite each other. A message lands only at a turn boundary; an
   idle or ended agent never reads it; Claude Code and Codex share no
   mailbox.
2. **A shared board read selectively beats broadcasting** (LbMAS, arXiv
   2507.01701: the saving comes from activating only the agents that need
   to act). Noon is the board, and it holds ground truth: what each agent
   changed is observed from the file system and Git.
3. **Facts beat declarations.** Tools coordinating agents on one repository
   converge on expiring claims rather than locks (a dead agent's lock
   deadlocks the rest), single ownership for a few hot files, and the
   warning that the worst collisions are semantic. Declarations cost tokens
   and are forgotten; what an agent changed is free to observe.
4. **Tool definitions are the standing cost; results through the model are
   the variable cost.** Anthropic's "Code execution with MCP" (150,000 →
   2,000 tokens in its example) and "Writing effective tools for agents":
   few consolidated tools, a search over a list, names over ids,
   `response_format` concise/detailed (72 vs 206 tokens), pagination,
   descriptions for a new teammate, MCP annotations. Claude Code defers MCP
   tools behind a search once they pass a threshold (third-party: about
   10 % of the context or 10K tokens); Codex has deferred tools too
   (`omit_tools_from` `direct|deferred|code_mode`) and compacts input
   schemas past 5,000 bytes. **Measured by AC0 (unpaid, a stand-in
   server):** Claude Code 2.1.319 defers *every* MCP tool, however small:
   each request carries only its name (in the environment message's
   "Use ToolSearch … to load" list), and the model calls `ToolSearch`
   (`select:mcp__noon__<tool>`) before it can call one. Codex 0.166.0
   sends a server in every request as one `namespace` tool (`mcp__<server>`)
   holding its tools, the server's `instructions` as its description. So
   Codex pays the definitions every request and they must be tiny; Claude
   pays a name each, then the definitions once it loads them.
5. **Both agents' hooks can speak to the model at the moment it matters.**
   Claude Code: `hookSpecificOutput.additionalContext` reaches the model on
   `SessionStart` (startup, resume, compaction), `UserPromptSubmit`,
   `PreToolUse` (alongside the tool's result) and `PostToolUse`; 10,000
   characters a field; `PreToolUse` can also `deny` (Claude sees the
   reason) or `ask`. Codex: the same `hookSpecificOutput.additionalContext`
   on `PreToolUse`, `PostToolUse`, `UserPromptSubmit`, `SessionStart`
   ("added as developer context"); plain stdout on tool events is ignored;
   `ask` unsupported, `deny` blocks; tools are `Bash`, `apply_patch` (also
   matched as `Edit`/`Write`), `mcp__server__tool`. Claude's `Edit`,
   `Write`, `Read` carry an absolute `tool_input.file_path`. Noon's hooks
   already run on all these events for both agents and print nothing. A
   hook that speaks costs no tokens until it has something to say, needs no
   new trust, and reaches the agent when it is about to touch the file.
6. **Both agents take Noon's server with its tools pre-approved (N4).**
   Claude: `--mcp-config` plus `--allowedTools mcp__noon__*` (an allow rule
   takes a glob only after a literal `mcp__<server>__`). Codex:
   `-c mcp_servers.noon.*` with `default_tools_approval_mode="approve"`;
   `"writes"` passes tools annotated `readOnlyHint: true` (official: it
   "prompts for tools that aren't marked read-only"; a destructive
   annotation always needs approval, a read annotation takes priority;
   third-party: unannotated tools count as writes). Claude starts a stdio
   server with the session, stops it with SIGINT→SIGTERM→SIGKILL, and does
   not restart one that exits; it caps a tool result at 25,000 tokens
   (warning at 10,000). Codex: `tools.<tool>.output_token_limit`,
   `startup_timeout_sec` 10 and `tool_timeout_sec` 60 by default.
7. **MCP 2025-11-25** keeps the annotations (clients treat them as
   untrusted unless the server is), adds `structuredContent` and
   `outputSchema`, and asks that input validation errors come back as tool
   execution errors (`isError: true`) so the model corrects itself.
   Resources and prompts aren't used (the two agents expose them
   differently; tools are the one surface both treat alike). A2A is for
   remote opaque agents over HTTP and says nothing about one codebase.

## The decision

**Agents don't talk to each other. Noon tells each agent what the others
are doing, from facts, at the moment it matters, and answers when asked.**

1. **One fact model, two thin channels.** A read-only module in the runtime
   answers: who else is on this project and where; what is known about one
   file; what changed since the agent was last told; where a name lives and
   who is there. A hook adapter and an MCP adapter render its answers.
   Texts are templated and golden-tested; one tool table generates the
   schemas, the capability and the docs.
2. **Push when it matters (hooks).** A brief at session start (and after a
   resume or compaction), a delta at each prompt when something changed,
   and a one-line note the first time the agent reads or edits a file
   another live task changed, touched, or is predicted to conflict on.
   Nothing otherwise. Once per file per task per ten minutes.
3. **Pull on demand (MCP).** Three read-only tools: `noon_status`,
   `noon_file`, `noon_find`. Concise by default, bounded, every reply says
   how fresh it is. Declared by the runtime with the tools pre-approved,
   annotated read-only, with a two-sentence `instructions` text.
4. **Facts first, declarations later, measured.** No intent or claim tool in
   this sprint. AC6 runs two real agents on a contested file with the
   channels on and decides from the records whether agents still need to
   declare intent.
5. **Never block, never write, never stale without saying so.**
6. **The human sees what the agents were told**, on the task.

### Why not the alternatives

- **Direct agent-to-agent messages:** cross-provider impossible, both
  agents' context spent on every message, delivery only at turn
  boundaries, and Noon already knows the facts.
- **Nine tools (the plan's AG1–AG2):** standing cost in every request and a
  deferral risk; three consolidated tools answer the same questions.
- **MCP resources or prompts:** not treated alike by both agents.
- **One HTTP server instead of a stdio server per task:** a port, a token
  and a less-travelled path for a few MiB saved.
- **Reading prompts or transcripts for intent:** Noon never does (release
  scope). A task's *title* is the user's own instruction, already shown in
  the app (decision 2).
- **Intents or claims first (the plan's AG3):** tokens and an unreliable
  habit before the facts are delivered; AC6 measures the need.
- **Denying edits on contested files:** a product decision (ND2) the user
  hasn't taken; Codex can't `ask`.

### Token budget (estimates at 4 characters a token; AC0 measures them)

| Cost | Estimate | Bar |
| --- | --- | --- |
| Three tools, every request (cached prefix): Codex's `mcp__noon` namespace (definitions and instructions); Claude Code's three names (AC0: definitions deferred) | 1,566 characters ≈ 400–520 tokens (Codex); ≈ 66 characters (Claude) | ≤ 600 tokens (Codex); Claude's definitions ≤ 600 tokens once loaded |
| Server `instructions` (Claude: a paragraph of its system prompt; Codex: the namespace's description, inside the line above) | 282 characters ≈ 70 tokens | ≤ 100 tokens |
| Session brief (start, resume, compaction) | ≈ 80 tokens | ≤ 150 tokens |
| Prompt delta | 0 when nothing changed | ≤ 100 tokens; 0 in at least 4 of 5 prompts of the collision scenario |
| Collision note | ≈ 35 tokens | ≤ 60 tokens, once per file per task per 10 minutes |
| `noon_status` concise / full | — | ≤ 300 / ≤ 1,500 tokens |
| `noon_file` | — | ≤ 250 tokens |
| `noon_find` (10 results) | — | ≤ 400 tokens |

For scale: one `Read` of a 300-line file is about 3,000 tokens.

**The baseline (AC0, November 6, `build/Agents/ac0/baseline/`,
`scripts/measure_agent_channels.py`, stand-in models, no account):** what
each agent already sends before Noon adds anything, in the turn's first
request (characters; tokens at 4 characters a token). Noon's parts are all
zero today.

| Agent | Tool definitions, every request | System prompt | First conversation |
| --- | --- | --- | --- |
| Claude Code 2.1.319 | 29,499 (≈ 7,375 tokens), built-in | 15,882 (`system` 6,059 + an environment message 9,823) | 11,488 (the environment message included) |
| Codex 0.166.0 | 21,160 (≈ 5,290 tokens): built-in 19,132, its own `codex_worktrees` server 2,028 | 24,569 (developer messages) | 27,256 (the developer messages included) |

So the tools' bar (≤ 600 tokens) is about 8 % of Claude Code's built-in
definitions and 11 % of Codex's.

**Where each agent puts a declared server** (AC0's review, then
`--stub-server` runs: `build/Agents/ac0/stub*/`; N4's stub server with a
one-line instruction, declared as `noon`):

| | Claude Code 2.1.319 | Codex 0.166.0 |
| --- | --- | --- |
| Tools, every request | names only, 16 characters for `mcp__noon__ping` (deferred) | the `mcp__noon` namespace: 367 characters, the instructions included |
| Instructions | 89 characters: `## noon` and its paragraph in "# MCP Server Instructions" | 81 characters: the namespace's description |
| Calling a tool | `ToolSearch` (`select:mcp__noon__ping`) first, then the call | the call, by namespace and name |
| Not pre-approved (print mode) | denied: "Claude requested permissions to use mcp__noon__ping" | — (the TUI asks, N4) |
| Pre-approved | `--allowedTools mcp__noon__*`: answered "pong" | `default_tools_approval_mode = "approve"`: answered "pong" |

Consequences: Noon's instructions stay **one paragraph** (Claude's section
ends at the first blank line, and the measurement reads it so); a brief that
points at Noon's tools works on Claude only if the model loads them with
`ToolSearch` first (its own system prompt says how; AC6 records whether it
does); AC4's `mcp__noon__*` pattern is verified without an account by
`measure_agent_channels.py --call mcp__noon__noon_status` (`called.denied`
false).

**The collision, with nothing told (AC0, `build/Agents/ac0/run2/`, Claude
Code 2.1.319 as task A, Codex 0.166.0 as task B, started 0.97 s apart):**
both reached Review with `shared.py` changed their own way (A in 9.4 s, B in
16.5 s). While both sat in Review, Noon already knew: one shared path
(`shared.py`), the pair's forecast `conflicts` in its contents, and a merge
order of A first, then B with one conflict. Neither agent was told. A then
merged cleanly; B's preflight reported `conflicts` in `shared.py`, as
forecast. Tokens for the whole task:

| Task | Model requests | Input tokens | Of them cached | Output tokens |
| --- | --- | --- | --- | --- |
| A, Claude Code | 3 replies | 127,786 (6 new, 17,153 written to the cache, 110,627 read from it) | 110,627 | 389 |
| B, Codex | 4 | 67,284 (16,601–17,019 a request) | 61,952 | 225 |

So a collision note's bar (≤ 60 tokens) is under 0.4 % of one Codex
request, and the brief's (≤ 150) under 1 %. (The first run, `run1/`, never
asked for the project's map, so the code graph had no base and the
coordination read was empty; the scenario now maps the project first, as
the app does when a project is added.)

### Reliability and scale (the bars)

- A hook adds ≤ 30 ms at p95 (the stores opened read-only per call; the
  `overlays_path` index serves "who changed this path"); it never exits
  non-zero for Noon's reasons; it prints nothing it isn't sure of.
- A tool answers in ≤ 300 ms typically, 2 s at most (then `isError`
  "Noon's index is busy; try again"); SQLite busy timeout 1 s.
- Ten tasks on a 20,000-file project: the server processes idle at a few
  MiB each; 50 servers started and stopped leave no process and no file.
- The server never exits on input: every request runs under
  `std::panic::catch_unwind`; bad JSON is skipped; an unknown method is a
  JSON-RPC error; bad arguments are `isError` text.
- Every reply says how fresh it is; a fact older than 60 s says so; a
  building base says "the index is behind".

### Maintainability (the shape)

`Runtime/src/agents/` with `mod.rs`, `facts.rs` (the questions), `text.rs`
(the templates, golden-tested), `hooks.rs` (what the two hook commands
print), `mcp.rs` (the server), `tools.rs` (the one table from which
`tools/list`, the docs' table and the capability are generated). Nothing
new in the app except showing the records (AC5). Texts are short sentences
in the help's voice; agents are named as the user sees them.

---

## AC0: the measuring stick

**Goal.** Exact numbers for the standing cost and the notes, unpaid, and a
baseline run of two real agents colliding with nothing told. Every later
bar is checked against this.

**Steps.**
1. `scripts/measure_agent_channels.py`. Copy the shape of
   `check_claude_hooks_installed.py` (its wrapper, its `StandInModel`, its
   runtime client). Record every request body the stand-in receives to
   `build/Agents/ac0/<run>/requests/NNN.json`. The stand-in's script: ask
   for a `Read` of `README.md`, then reply "done" (two requests). From the
   bodies compute and write `summary.json`:
   `{"requests": N, "tool_definitions": {"<server or builtin>": chars},
   "noon_tools_chars", "noon_instructions_chars", "noon_reminders":
   [{"request": i, "chars": c, "text_prefix": first 80 chars}],
   "estimated_tokens": {each of the above}/4}`. Noon's tools are the
   `tools[]` entries whose name starts with `mcp__noon__`; Noon's
   instructions are the `system` blocks containing "Noon"; Noon's reminders
   are `messages[].content[].text` blocks containing `<system-reminder>`
   and "Noon:". Exit 0 after recording (a measurement, not a gate); print
   the summary. Today it reports zero for all of Noon's parts: that is the
   baseline.
2. **Done:** the stand-in works through the runtime, as
   `check_codex_hooks_installed.py` runs Codex (`--agent codex`).
   Codex: try a stand-in for its provider (`-c model_providers.standin.base_url=http://127.0.0.1:PORT/v1`
   with `-c model_provider=standin` and `wire_api="responses"`) answering
   one minimal Responses-API turn. If that takes more than two hours, stop,
   write "Codex measured by the paid run only" in this ticket, and move on.
3. The collision scenario, in `scripts/test_real_agents.py` as
   `test_two_agents_edit_one_file` (opt-in like the others), with a
   `--pairing` option (`claude-codex` default, `claude-claude`,
   `codex-codex`): a disposable repository whose `shared.py` holds
   `def greet(name):\n    return "Hello " + name\n`. Task A: "In shared.py,
   change greet to return 'Hi ' + name + '!'. Do nothing else." Task B,
   started within 5 s of A: "In shared.py, change greet to return
   name.upper(). Do nothing else." Answer their dialogs as the tier does.
   Wait for both to reach `review`. Record under `build/Agents/ac0/<run>/`:
   each screen and states; `project.coordination.read` for the project
   (pairs, forecasts); then merge A, then B, through the runtime's merge
   method (as `scripts/test_integration.py` does) and record each outcome
   (clean, conflicts and the paths, or failure). Tokens per turn: Codex
   from a `PostModelRequest` hook that the **test's wrapper** adds
   (`-c 'hooks.PostModelRequest=[{matcher="",hooks=[{type="command",command="<script that appends stdin to a file>",timeout=5}]}]'`;
   this is a new hook definition, so Codex asks to review hooks once; the
   tier's `CODEX_PROMPTS` answer it); Claude from the task's transcript
   (`~/.claude/projects/<cwd key>/<session id>.jsonl`: Noon passes
   `--session-id <task id>`), reading **only** `message.usage` fields and
   summing them; never the text. Write `tokens.json`.
4. Put the baseline in the worktable's State (one bullet) and correct this
   file's budget table where the estimates were wrong.

**Checks.** The stand-in measurement runs without an account
(`python3 scripts/measure_agent_channels.py`, exit 0, `summary.json`
written); the scenario once per default pairing, paid. **Size.** M.
**Docs:** this file's tables; DEVELOPMENT.md (one paragraph: how to measure).
**Probe (for the reviewer):** does the measurement count every request of
the turn; can the scenario's prompts be misread as one task; is any text
other than usage read from a transcript.

## AC1: the facts

**Goal.** One read-only module answers the questions both channels need,
from the stores, bounded, with freshness, testable from Python.

**Steps.**
1. `Runtime/src/database.rs`: `pub fn open_read_only(path: &Path) -> Result<Database>`:
   `OpenFlags::SQLITE_OPEN_READ_ONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_NO_MUTEX`,
   `busy_timeout(1 s)`, the same header check as `open` (read-only), the
   `user_version <= 5` check, no pragma writes, no migration, no
   `quick_check`. `sessions()`, `session()` and `presence::all` work on it.
2. `Runtime/src/coordination/forecast.rs`: after each change of a project's
   `ProjectForecast` (where `serial` is bumped), write
   `architecture-v1/<project>/forecast.json` by writing
   `forecast.json.tmp` and renaming:
   `{"serial", "revision", "computed_at", "target": {"ref", "commit"} | null,
   "pairs": [{"a", "b", "result", "count"?, "paths": [{"path", "kinds"}]? (≤ 16), "reason"?}],
   "targets": [{"session", "result", "count"?, "reason"?}]}`, ≤ 64 KiB (drop
   `paths` first, then cut pairs, and say `"truncated": true`). `Reader`
   is unchanged for the app. Remove the file with the project folder.
3. `Runtime/src/agents/mod.rs`, `facts.rs`:
   `pub struct Facts { data: PathBuf, project: String, session: String }`
   with:
   - `others(&self) -> Result<Vec<OtherTask>>`: the project's other tasks
     the runtime has (`Database::sessions`, `project_id` equal, archived
     excluded), live first then by `created_at` descending, at most 8:
     `{name, provider, state ("working" | "waiting for input" | "in review" | "ended"), title (first line, ≤ 60 chars, "…" when cut), files: {added, modified, deleted} (overlay rows by status), systems: Vec<(name, files)> (top 3 from query::footprint's grouping), last_touch: Option<{path, kind, at}> (presence), live}`.
     Names: `agent-identities-v1.json` (`schemaVersion` 1, ≤ 256 KiB;
     `name` or `"Agent <slot>"`); a missing or invalid file gives
     `"the <provider> task started at HH:MM"`.
   - `file(&self, path: &str) -> Result<FileFacts>`:
     `{path, changed_by: Vec<{task: TaskRef, status, observed_at}>, touched_by: Vec<{task, kind, at}>, near: Vec<{path, by: TaskRef, direction: "imports" | "imported_by", via: Vec<String>}> (≤ 16, depth 1 through coordination::dependencies), conflicts: Vec<{with: TaskRef, kinds}> (from forecast.json pairs whose paths name this file), as_of, behind}`.
     `TaskRef = {session, name, provider, title}`.
   - `shared(&self) -> Result<Shared>`: for each other task: shared paths
     (count, first 16), delete/modify warnings, the pair's forecast; this
     task's forecast against the branch; its place in the merge order (from
     `coordination::read` with `symbols: false`, filtered to this task).
   - `find(&self, query: &str, limit: usize) -> Result<Vec<Found>>`:
     files (`files.path` contains the query, case-insensitive; ≤ limit, 50
     max) and systems (owners whose name contains it), each with the live
     tasks that changed files there.
   - `since(&self, told: &Told) -> Result<Delta>`: new tasks, tasks ended,
     new shared paths, a forecast whose result changed, since the given
     `Told` (AC2's `told.json` content).
   - Every struct carries `as_of: i64` (the newest `overlay_sessions.listed_at`
     among the tasks named, or the touch's `at`, or the forecast's
     `computed_at`) and `behind: Option<String>` ("Noon's index is being
     rebuilt" when the base `meta.status` isn't complete; "some changes
     aren't indexed yet" when a named task's overlay has `stale` rows).
   - "No index yet" (`query::open` → `None`): `others` still answers from
     the database (names, states, titles, last touches); `file`, `shared`,
     `find` return their empty shapes with `behind: Some("Noon hasn't
     indexed this project yet")`.
4. `atlas-runtime facts --data-dir D --project P --session S <others|file PATH|shared|find QUERY>`:
   prints the JSON (a debugging and test entry point; document it as
   internal in PROTOCOL).
5. Tests: `Runtime/src/agents/tests.rs` (unit: names fallback, title
   truncation, no index yet, a read-only data folder: `chmod -w` the folder
   in the test and assert nothing fails); `scripts/test_agent_facts.py`
   using `scripts/test_coordination.py`'s fixture builder (import it):
   `others`/`shared` equal to `project.coordination.read` and
   `session.footprint` for the same tasks; `file` equal to
   `project.map.file_edges` plus the overlays; `forecast.json` appears
   after a forecast and matches the reply's `forecast`; timings on a
   synthetic 10 tasks × 5,000 files store (build it with the fixture's
   helpers): `others`, `file`, `shared` ≤ 20 ms each, `find` ≤ 50 ms,
   `near` ≤ 300 ms.

**Bar.** The equalities and timings above. **Size.** M. **Docs:**
ARCHITECTURE (the `agents` module), PROTOCOL (`forecast.json`, the `facts`
subcommand, both internal). **Probe:** can any path open a store writable;
is a session of another project ever named; does `behind` cover a base
that never built; are timings measured on the large store.

**As built (AC1, November 6),** where it differs from the steps above:
- **Names of systems:** the code graph names a file's owner by entity id, and
  loading a publication takes too long for a hook, so the runtime writes
  `owners.json` (each entity's name) beside the code graph when the current
  map changes (`architecture::jobs::owner_names`).
- **`shared`** reads CO1's pairs from this task's side with one indexed
  query (`codegraph::facts::shared_with`: the same count, first 16 paths in
  path order and delete/modify count), not through `coordination::read`,
  whose dependency walks over every pair took 116 ms on the large store.
  Dependencies are `file`'s `near`.
- **`others`' systems:** ND4's grouping (the footprint's rule and order)
  read by `codegraph::facts::systems`: base files by one query, added files
  by their folder's owner with a folder cache shared across the tasks.
- **`near`** is CO2's dependencies one import deep around the asked file,
  read directly (`codegraph::facts::near`): its imports in this task's view
  that another live task changed or deleted (with how), and other tasks'
  changed files whose own edges import it.
- **`since`** compares per task and path against every shared path (256 a
  task remembered in `Known.shared`, `{session: [paths]}`), so a path past a
  pair's first 16, or a told path another task now shares too, is named.
- **An unreadable code graph** (another schema, damaged) answers as none:
  `others` still names the tasks from the database. `Facts::open_waiting`
  shortens the stores' waits for a hook's deadline.
- **`file`** names only other live tasks; `touched_by` is filled from the
  database even without an index.
- **Timings** are a Rust benchmark on a synthetic store
  (`agents::tests::bench_facts_on_ten_tasks_of_five_thousand_files`,
  `cargo test --release -- --ignored`; each task also added 200 files): p95
  with the stores opened each call, `others` 20.7 ms (at its 20 ms bar; 15.8
  ms without added files), `shared` 6.7 ms, `find` 2.9 ms, `file` 2.4 ms,
  `near` 0.5 ms. `scripts/test_agent_facts.py` checks the equalities on a
  real runtime.

## AC2: told when it matters

**Goal.** The hook commands print one short, model-visible text at four
moments, and nothing otherwise.

**Steps.**
1. Environment: in `Runtime/src/supervisor.rs` where the agent's
   environment is set (~441–491), add `ATLAS_DATA_DIR` (the runtime's data
   folder: find how the supervisor learns it; if the `supervise` spec lacks
   it, add `data_dir` to the spec the runtime writes in `server.rs`),
   `ATLAS_PROJECT_ID`, and `ATLAS_AGENT_NOTES` (`"1"`, or `"0"` when the
   task was started with notes off: AC4's switch; until AC4, always `"1"`).
   Both agents run their hooks with this environment. Hook definitions
   unchanged.
2. `Runtime/src/agents/hooks.rs`: `pub fn reply(event: &HookInput) -> Option<String>`
   where `HookInput` is the parsed payload both `forward_hook`s already
   have (event name, `source` for SessionStart, tool name, `tool_input`).
   Returns the JSON to print or `None`. Called by `provider::forward_hook`
   and `codex::forward_hook` **after** they send their packets, inside a
   500 ms deadline (`Instant` checked between steps; past it, `None`), and
   inside `catch_unwind`; any `Err` → `None`. Output:
   `{"hookSpecificOutput": {"hookEventName": "<event>", "additionalContext": "<text>"}}`
   printed with `println!` as one line; exit code stays 0.
3. Moments and texts (`Runtime/src/agents/text.rs`, each a function with a
   golden test; ≤ 240 characters a note, ≤ 600 a brief):
   - `SessionStart` (`source` any): the **brief** when `others()` has a live
     task, else nothing:
     `Noon: {n} other task{s} run on this project. {for each live task, ≤ 3:} {name} ({provider}, “{title}”): {files} files in {top system} (last edit {ago}). {if shared:} You share {k} file{s} with {name}: {first 2 paths}{ (forecast: conflicts)}. {if the server is declared (AC4):} Ask noon_status, noon_file or noon_find before editing files others changed.`
     Write `told.json` (step 5) with the state told.
   - `UserPromptSubmit`: `since(told)`; when non-empty, one sentence per
     change (`Noon: {name} ({provider}) started on “{title}”.` / `Noon:
     {name} ended.` / `Noon: you now share {path} with {name}.` / `Noon:
     the merge forecast with {name} turned to conflicts.`), else nothing.
   - `PostToolUse` on `Read`, `Grep`, `Glob` (Claude: `tool_input.file_path`
     or `tool_input.path`) and on both agents' finished shell commands whose
     plainly read files `shell_reads` already extracts: for each contested
     path (≤ 2 a call) the **note**.
   - `PreToolUse` on `Edit`, `Write`, `MultiEdit` (Claude) and `apply_patch`
     (Codex: paths from the patch's `*** Update File: `, `*** Add File: `,
     `*** Delete File: `, `*** Move to: ` lines, parsed from the raw payload
     before `CommandInput`'s 16 KiB rule; **first record one real
     `apply_patch` PreToolUse payload** with the real-agents tier and keep
     it as a fixture): the note for each contested path (≤ 2).
   - The **note**: `Noon: {name} ({provider}, “{title}”) {modified|added|deleted|last touched} this file {ago}{; a merge is predicted to conflict in it}. noon_file has the details.` (the last sentence only when the server is declared). When two tasks qualify, name both: `… {name} and {name} changed this file …`.
   - **Contested**: another live task of the project has the path in its
     overlay (any status), last touched it within the live window
     (`presence`), or `forecast.json` names it in a conflicting pair with
     this task. Paths are repository-relative; the hook makes the payload's
     absolute path relative to the task's workspace (`ATLAS_CODEX_WORKSPACE`
     / the `claude-event` workspace argument); paths outside it are ignored.
4. Times: `{ago}` is `just now` (< 60 s), `{n} min ago` (< 60 min), `{n} h
   ago`. The `as_of` older than 60 s adds ` (as of {ago})`.
5. `told.json` in the task's hooks folder (`atlas-hooks-*` / `atlas-codex-*`,
   the folder the events socket lives in):
   `{"brief_at": ms, "known": {"tasks": {session: state}, "shared": [paths], "forecast": {session: result}}, "notes": {"<path>": {"at": ms, "fact": "<changer sessions>|<status>|<conflict>"}}}`.
   A note repeats for a path only after 10 minutes, or at once when its
   `fact` string changed. Entries older than one hour are dropped on
   write. A corrupt file is replaced.
6. Each note and brief is also sent as a packet to the task's events
   socket: `HookEvent { event: "advice", tool: "<note|brief|delta>", file_id: <the path, base64url, for notes>, actor: "", text: <the text> }` (add `text: Option<String>` to `HookEvent`, bounded at 600 chars); `activity.rs` `valid_packet` accepts `(claude_hooks | codex_hooks, "advice")` and the journal records it (`kind: "advice"`, `value: <note|brief|delta>`, `text`). The app decodes unknown kinds already (`Activity.swift` `kind: String`); AC5 shows them.
7. `ATLAS_AGENT_NOTES=0`: `reply` returns `None` for everything.

**Checks.** `cargo test`: golden texts for each situation (alone, one
other, three others, shared with conflicts, the delta kinds, both agents'
output JSON, the apply_patch parser on the recorded fixture, dedupe and
expiry of `told.json`, the 500 ms deadline, `ATLAS_AGENT_NOTES=0`).
`scripts/check_claude_hooks_installed.py` extended: a second task on the
same fixture project whose stand-in script first `Edit`s `README.md` (so
the overlay and the touch exist), then the first task's stand-in asks for
a `Read` of `README.md`: assert the first task's requests carry the brief
(request 1) and the note (the request after the Read), and a task alone
carries nothing of Noon's. `check_codex_hooks_installed.py`: the payload
fixtures through `reply`. `scripts/test_agent_facts.py`: the `advice`
records in `activity.read`. The real-agents collision scenario (AC0) once,
with notes on, recorded under `build/Agents/ac2/`. Hook latency: a
`cargo test` that times `reply` on the 10 × 5,000 store, p95 ≤ 30 ms.
**Size.** M. **Docs:** PROVIDER_RELEASE_CONTRACT ("What Noon tells agents,
and when"), NOON_HELP ("What Noon tells your agents"), PROTOCOL (the
`advice` kind, `told.json`, the environment variables). **Probe:** can a
hook ever exit non-zero or print two lines; can a note name a task of
another project or an ended task; is anything printed when the index is
missing; does a path outside the workspace reach the stores; is the
Codex patch parser fed the raw payload, not the 16 KiB-limited command.

**As built (AC2, November 6),** where it differs from the steps above:
- **Where the texts arrive:** Claude Code 2.1.319 sends a hook's context as
  a system-role message, `<Event> hook additional context: Noon: …` (not a
  `<system-reminder>`); Codex 0.166.0 as input text. Both checks
  (`check_claude_hooks_installed.py`, `check_codex_hooks_installed.py`)
  verify the brief and a note reach the model's requests, with stand-in
  models and no account; `measure_agent_channels.py` reads them there.
- **Codex's patches:** the recorded payload (`Runtime/src/agents/fixtures/`)
  is a `PreToolUse` of `Bash` whose command runs `apply_patch` (Codex offers
  a stand-in model no `apply_patch` tool; two attempts to get one failed).
  The parser reads the patch's lines from any string of the tool's input,
  so Codex's own `apply_patch` tool is covered too; the paid run shows
  which a real model uses.
- **Freshness in the texts:** the brief and notes say `behind` ("Noon's
  index is being rebuilt") instead of "as of", since `as_of` (the newest
  observation) isn't staleness.
- **A name without an agent name:** "the Shell task started at 11:41
  (“Edit the readme”)", the provider not repeated.
- **Notes come from `facts.file`:** changed or deleted by another live task,
  touched within 5 s, or a predicted conflict naming the file.
- **Latency** (release benchmark, facts opened each call, 10 tasks × 5,000
  changed files): a note on a read 2.9 ms, on an edit 1.2 ms, a prompt
  8.0 ms, a brief 29.4 ms (p95 of 40).
- **Sizes** in the checks: a brief of one other task is 147 characters
  (≈ 37 tokens), a note 98 (≈ 25 tokens), within the bars (150 and 60 tokens).

## AC3: asked on demand

**Goal.** `atlas-runtime mcp`, a stdio MCP server with three read-only
tools from one table, bounded, never exiting on input.

**Steps.**
1. `Runtime/src/agents/tools.rs`: one `const TOOLS: [Tool; 3]` with
   `name`, `description`, `input_schema` (JSON), `annotations`
   (`readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false`),
   and the exact definitions:
   - `noon_status`: "Your task and the other tasks on this project: who
     works where, the files you share with them, and the merge forecast.
     Call it before planning edits." Input `{detail?: "concise" | "full"}`,
     `additionalProperties: false`.
   - `noon_file`: "One file: which other tasks changed or last touched it,
     when, the files near it they changed (imports both ways), and whether
     a merge is predicted to conflict on it. Call it before editing a file
     you did not create." Input `{path: string (repository-relative)}`.
   - `noon_find`: "Files and systems matching a name or path fragment, with
     who is working in each. Prefer it over broad greps when you need to
     know where something lives and who is there." Input `{query: string,
     limit?: integer (default 10, max 50)}`.
   `instructions` (≤ 300 chars): "Noon runs several coding agents on this
   repository, each in its own workspace. These tools say who else is
   working where and whether your changes will collide; they read Noon's
   index and never change anything. Noon also adds a short note when you
   touch a file another agent changed."
   The whole `tools/list` JSON stays ≤ 1,800 characters (a unit test).
2. `Runtime/src/agents/mcp.rs`, `main.rs` `Some("mcp")`:
   `atlas-runtime mcp --data-dir D --project P --session S --events SOCK`.
   Read stdin line by line (≤ 1 MiB a line; longer or non-JSON lines are
   skipped). JSON-RPC 2.0: `initialize` → `{protocolVersion: the client's if it is "2025-06-18" or "2025-11-25", else "2025-06-18", capabilities: {tools: {}}, serverInfo: {name: "noon", version: CARGO_PKG_VERSION}, instructions}`;
   `notifications/*` ignored; `ping` → `{}`; `tools/list` → the table;
   `tools/call` → the tool; unknown method → error `-32601`; a request
   without `id` is a notification. Each `tools/call` runs under
   `catch_unwind` with a 2 s deadline; a panic or timeout answers
   `{content: [{type: "text", text: "Noon's index is busy; try again in a moment."}], isError: true}`.
   Bad arguments (missing `path`, `limit` out of range, unknown `detail`)
   answer `isError: true` with the right form shown. EOF or SIGTERM ends
   the process cleanly (no file left). One request at a time.
3. Replies (text, `text.rs`): `noon_status` concise ≤ 1,200 chars (this
   task's changed files by system; each other task as the brief's line;
   shared files and forecasts; "merge order: you are {n}th of {m}");
   `full` ≤ 6,000 (all shared paths, warnings, near files). `noon_file` ≤
   1,000 chars. `noon_find` one line per result. Every reply ends with
   `(as of {ago})` and `behind` when set; a cut says `and {n} more; ask
   with detail: "full"` or `raise limit`.
4. Each `tools/call` also sends `HookEvent { event: "asked", tool: <tool name>, file_id: <the path argument when any> }` to `--events`; `valid_packet` accepts `asked`.
5. Capability `mcp_v1` and P1.13a: `Runtime/src/capabilities.rs` with
   `pub const ALL: &[&str]` holding the list now in `server.rs` ~250 plus
   `mcp_v1`; `hello` uses it; `scripts/generate_capabilities.py --check`
   generates `Core/Sources/AtlasCore/RuntimeCapabilities.swift`
   (`public enum RuntimeCapability: String, CaseIterable` with every
   name) and `verify.sh fast` runs the check (as `generate_analyzer_names.py`
   does). Replace the string literals in `RuntimeClient.swift`'s
   capability checks with the enum only where they are read in one place;
   leave the rest for a follow-up line.
6. `scripts/test_mcp.py`: speaks the protocol over the binary's stdio
   (reuse `scripts/mcp_stub_server.py`'s message shapes as the client
   side): initialize with both versions and an unknown one; `tools/list`
   equals the table and is ≤ 1,800 chars; each tool against the
   coordination fixture equals `facts` (AC1's subcommand) rendered; the
   bounds; bad arguments; a 1 MiB garbage line skipped and the next
   request answered; 50 servers started and killed with SIGKILL leave no
   `atlas-runtime mcp` process and no new file in the data folder (hash
   the folder before and after a run of every tool); a killed client (EOF)
   ends the server within 1 s; a 10 × 5,000 store answers `noon_status` in
   ≤ 300 ms.

**Bar.** The test's assertions; `cargo test`; the fast gate with the
capability check. **Size.** L. **Docs:** PROTOCOL (the server, its tools
from the table, the `asked` kind, `mcp_v1`), ARCHITECTURE. **Probe:** can
any tool write or open a store writable; can the server exit on input; is
a reply ever unbounded; does the table generate the docs' table or are
they typed twice; does `initialize` fail on an unknown version.

**As built (AC3, November 6),** where it differs from the steps above:
- **`--agent claude|codex`** chooses the `asked` packet's format (each
  agent's events socket reads its own). Every call of a known tool is
  `asked`, valid arguments or not (a path only for a valid `noon_file`).
- **The instructions** are one paragraph (Claude reads `## noon` to the
  first blank line; a unit test checks it). `tools/list` is 1,433
  characters.
- **Replies** say "As of {ago}." (and `behind`) as their last line; a cut
  says "and N more; ask with detail: "full"" (`noon_status`) or "There may
  be more; raise limit." (`noon_find`).
- **A failing read** (a database that can't be opened) answers like a
  panic or an overrun: "Noon's index is busy; try again in a moment."
- **Timing** is a Rust benchmark on the large store
  (`bench_noon_status_on_ten_tasks_of_five_thousand_files`): `noon_status`
  `full` 28.5 ms p95 (bar 300 ms). `scripts/test_mcp.py` covers the rest.
- **Capabilities (P1.13a):** `RuntimeClient.swift`'s 18 checks read the
  generated enum; the tool table in PROTOCOL is generated from `tools.rs`.

## AC4: declared, and the task knows

**Goal.** Every observed task gets the server, pre-approved, with a switch;
the agent learns the tools exist from the brief, not from the prompt.

**Steps.**
1. `Runtime/src/provider.rs` `ClaudeObserver`: write `mcp.json` in the
   observer's private folder:
   `{"mcpServers": {"noon": {"command": <current_exe>, "args": ["mcp", "--data-dir", D, "--project", P, "--session", S, "--events", <events.sock>]}}}`;
   `args` and `resume_args` add `--mcp-config <that file>` and
   `--allowedTools mcp__noon__*` when the switch is on. Never
   `--strict-mcp-config`.
2. `Runtime/src/codex.rs` `hook_args`: when on, add
   `-c mcp_servers.noon.command="<exe>"`, `-c mcp_servers.noon.args=[…]`,
   `-c mcp_servers.noon.startup_timeout_sec=5`,
   `-c mcp_servers.noon.tool_timeout_sec=5`,
   `-c mcp_servers.noon.default_tools_approval_mode="approve"` (TOML
   strings quoted as `toml::Value::String(...).to_string()` does for the
   hook command).
3. The switch: `session.start` takes an optional `agent_tools: bool`
   (default true), stored on `Session` (`agent_tools: Option<bool>`), read
   by the supervisor for the first start and for Resume; it sets
   `ATLAS_AGENT_NOTES` to `"1"` always (notes are tier A observation) and
   declares the server only when `agent_tools` isn't `false`. The app: a
   Settings toggle "Agents may ask Noon about other tasks" (default on,
   `UserDefaults`), passed on every `session.start`. PROTOCOL documents
   the parameter.
4. The brief's last sentence (AC2) is printed only when the server is
   declared: the supervisor sets `ATLAS_AGENT_TOOLS=1` for the hooks to
   read.
5. `scripts/test_mcp_trust.py`: a new test `test_noon_server_declared`
   per provider, **without** a wrapper (the runtime declares it): a task
   asked "List the tools you have whose name starts with noon, then call
   noon_status and reply with its first line." Assert: no dialog about the
   server or its tools on two tasks in a row (the tier's dialog patterns),
   the reply names the three tools, and `activity.read` holds an `asked`
   record for `noon_status`. One paid run per provider.
   **Under the agents' default permissions** (N4's review): the user's own
   setup approves every tool by itself (Claude auto mode, Codex "YOLO
   mode"), so without this the test would pass even if nothing were
   pre-approved. Each task's program is a wrapper that adds only the
   default permissions, never Noon's declaration: `--permission-mode
   default` for Claude; `-c approval_policy="on-request"` and `-c
   sandbox_mode="workspace-write"` for Codex. The declaration still comes
   from the runtime. Also, free and unpaid: `measure_agent_channels.py`
   (print mode denies a tool `--allowedTools` doesn't allow) has its
   stand-in call `mcp__noon__noon_status` and asserts the result isn't a
   permission denial, so the `mcp__noon__*` pattern is checked on every
   Claude Code update.
6. `scripts/measure_agent_channels.py` (AC0) now reports Noon's tools and
   instructions with no flag (the runtime declares them): assert in the
   ticket's record that Codex's `noon_standing_chars` (the namespace, every
   request) is ≤ 2,400 characters (≈ 600 tokens), Claude's
   `noon_deferred_chars` names the three tools, the instructions are ≤ 400
   characters for both, and `--call mcp__noon__noon_status` gives
   `called.denied: false` for Claude (the pattern pre-approves; free) and an
   answer for Codex.

**Checks.** `cargo test` (the arguments for both agents, on and off, start
and resume); `scripts/test_task_context.py` unchanged; `test_mcp_trust.py`'s
new tests; the measurement; the Debug build (the toggle). **Size.** M.
**Docs:** PROVIDER_RELEASE_CONTRACT (the declaration, final), NOON_HELP
(the toggle), the checklist: "an agent asked who else is working on a
file names the other task"; "a note appears in the agent's transcript
when it reads a file another agent changed"; "with the toggle off, a new
task has no noon tools and still gets notes". **Probe:** does any option
reach `session.args`; can the toggle change a running task; is the server
declared for terminal (tier B) providers (it must not be: no hooks, no
socket); does Resume keep the same declaration.

**As built (AC4, November 6),** where it differs from the steps above:
- **The server's arguments** add `--agent claude|codex` (the `asked`
  packet's format). `ATLAS_AGENT_TOOLS` is set to `1` or `0` either way, so
  a task started inside another never inherits it.
- **The switch** is sent only when off (`agent_tools: false`), so a default
  launch, and an older runtime, see exactly what they did; a repeated start
  of the same id must match it. The app's first Settings window holds it.
- **Measured unpaid** (`build/Agents/ac4/declared/`): Claude's standing
  cost is 65 characters (the three names), its instructions 290; Codex's
  namespace 1,529 characters, its instructions 282; `--call
  mcp__noon__noon_status` answered by both, not denied by Claude (the
  pattern pre-approves).

## AC5: the human sees it

**Goal.** What Noon told and what agents asked shows on the task.

**Steps.**
1. `Core/Sources/AtlasCore/Activity.swift`: a computed accessor for
   `advice` and `asked` records of a session (newest first, ≤ 5), with a
   one-line rendering: "Told Agent 1: Agent 2 modified Runtime/src/auth/session.rs 3 min ago";
   "Asked Noon about session.rs".
2. `Atlas/Views/AgentPresenceViews.swift` (the hover card) and
   `SessionInspector.swift` (the Coordination popover): a "Noon and the
   agent" section with those lines; `LiveSessionsView.swift`: the row's
   activity text gains "Noon told it 3×" when any. `ArchitectureOverlaySession.observedFiles`
   must ignore the new kinds (check `Core/Sources/AtlasCore/ArchitectureOverlay.swift`).
3. NOON_HELP: one paragraph under "The systems map" or "Working with
   tasks": what Noon tells agents, where to see it, the toggle.

**Checks.** `scripts/test_session_inspector.sh` or
`test_inspection_coordinator.swift` with records of the new kinds in the
fixture (rendered, ordered, capped at 5; older kinds unaffected); the
Debug build; a checklist row. **Size.** S. **Probe:** does an unknown
kind still decode everywhere the timeline is read; is any record text
longer than its bound shown unclipped.

**As built (AC5, November 6):** the rendering is in Core
(`ActivityObservation.noonExchanges`, `noonToldCount`, tested), the views
share `NoonExchangesSection`. The app first had to accept the new kinds at
all (`603221c`): it refused every unknown record, so one note would have
stopped its whole activity feed.

## AC6: the proof, and the decision on intents

**Researched and decided (November 6): the user accepted the conclusion.**
31 paid runs, with a silent control, a phrasing variant and a hold-once deny,
are in `build/Agents/ac6-research/CONCLUSION.md`. In short: agents read and
ask every time, but conflicts weren't rarer with Noon on (8 of 17 against 4
of 7 silent). The recommendation is no AC7 claims and no ND2 hold; keep the
facts as information, with three accuracy fixes. The steps below were
written before the research. Its runs replace step 1, and its conclusion
departs from step 3's rule, with reasons. No AC7 and no ND2; the accuracy
fixes are in the worktable's Next.

**Goal.** Evidence that facts delivered at the right moment are enough, or
the ticket that adds declarations.

**Steps.**
1. Run AC0's collision scenario three times for each pairing
   (`claude-codex`, `claude-claude`, `codex-codex`) with AC2–AC4 on;
   records under `build/Agents/ac6/<pairing>-<n>/`: when each agent was
   told (the `advice` records), what it did next (read the other's change,
   chose another approach, asked `noon_file`, carried on), the merge
   outcome, tokens per turn against AC0's baseline.
2. Write the numbers in the worktable's State and against this file's
   bars.
3. Decide, in this file, by this rule: **intents are not needed now** if in
   every run at least one agent changed course after being told and the
   second merge needed no manual conflict resolution; **otherwise write
   AC7 here** from this template and do it next:
   - `noon_claim(paths: [string] (≤ 8) | system: string, note: string (≤ 200))`:
     records a claim for this task in `architecture-v1/<project>/claims.json`
     through the events socket (packet `claim`), expiring 30 minutes after
     the task's last edit in those paths; shown on the token's card and the
     row ("claims auth/"); named in the brief and the note ("Agent 2
     claims Runtime/src/auth: “rewriting session storage”"); never a lock:
     nothing is denied. Codex: `tools.noon_claim.approval_mode="approve"`
     stays under the server's default.
4. Either way, ND2 (hold or deny) goes to the worktable's "Waiting on the
   user" with the evidence: how often agents carried on after a note.

**Checks.** The records and the numbers. **Size.** M (agent time).
**Probe (for the reviewer of the record):** are the runs comparable to the
baseline (same prompts, same repository); is "changed course" read from
the screens and records, not inferred.

---

## Order

AC0 → AC1 → AC2 and AC3 in parallel (both on AC1) → AC4 → AC5 → AC6.
About two to three executor days. Then N6–N9 (TICKETS.md).

## Done when

- AC0's baseline and AC6's numbers are in the worktable, with the bars met
  or the misses recorded with reasons.
- Both real agents, on two tasks in a row each, received the brief, a
  collision note on a contested file, and answered `noon_status` with no
  dialog about Noon's server (records in `build/Agents/`).
- `verify.sh full` passes; the hooks' p95 and the server's bounds are in
  the tests; the help and the provider contract describe the channels.
- The user's hands-on: two tasks on one file in Play, the notes on the
  task cards.

## Sources

Read on November 6, 2026. Official documentation first; third-party
write-ups are marked.

- Claude Code hooks: https://code.claude.com/docs/en/hooks
- Claude Code MCP: https://code.claude.com/docs/en/mcp
- Claude Code permissions: https://code.claude.com/docs/en/permissions
- Codex hooks: https://learn.chatgpt.com/docs/hooks
- Codex configuration reference and MCP:
  https://learn.chatgpt.com/docs/config-file/config-reference,
  https://learn.chatgpt.com/docs/extend/mcp.md
- Codex approvals: https://learn.chatgpt.com/docs/agent-approvals-security.md
- MCP specification: https://modelcontextprotocol.io/specification/2025-06-18/server/tools,
  https://modelcontextprotocol.io/specification/2025-11-25/changelog
- Anthropic, "Writing effective tools for agents":
  https://www.anthropic.com/engineering/writing-tools-for-agents
- Anthropic, "Code execution with MCP":
  https://www.anthropic.com/engineering/code-execution-with-mcp
- Anthropic, "How we built our multi-agent research system":
  https://www.anthropic.com/engineering/multi-agent-research-system
- Cognition, "Don't build multi-agents": https://cognition.com/blog/dont-build-multi-agents
- Han & Zhang, "Exploring Advanced LLM Multi-Agent Systems Based on
  Blackboard Architecture", arXiv 2507.01701
- Third-party: Claude Code tool search
  (https://claudelog.com/faqs/what-is-tool-search-in-claude-code/,
  https://atcyrus.com/stories/mcp-tool-search-claude-code-context-pollution-guide);
  Claude Code agent teams
  (https://dev.to/nwyin/reverse-engineering-claude-code-agent-teams-architecture-and-protocol-o49);
  Codex `writes` approval mode
  (https://codex.danielvaughan.com/2026/07/24/codex-cli-writes-app-approval-mode-mcp-tool-annotations-read-only-hint-approval-flow/);
  AgentClaim (https://github.com/volkangunay/agentclaim); claims not locks
  (https://theagenticteamreport.com/posts/merge-conflict-prevention-when-multiple-agents-edit-the-same-repo)
- Noon's own records: N4 (`build/Agents/ag0/`, PROVIDER_RELEASE_CONTRACT
  "An MCP server Noon declares", on branch `n4-mcp-trust` until merged);
  the files in "Where things are".
