# Provider contract for the public release

AG-R1 (November 5): real authenticated tasks run through the runtime with
`verify.sh agents` (Claude Code 2.1.318, Codex 0.166.0): a task, its states
and activity, Stop with a background command, and Resume into a next prompt.
The app's own screens with real agents still wait for the user's hands-on
acceptance.

| Provider/version | Atlas launch and observation contract | Current evidence |
| --- | --- | --- |
| Claude Code, any version (installed 2.1.318; earlier 2.1.299, 2.1.296) | Literal prompt, isolated CWD, session-only hook plugin, existing login/permissions. Base hook observations remain; PostToolBatch is enabled from the inspected 2.1.289 contract onward. A turn that ends while a subagent it started runs in the background stays Working; one that leaves only shells or monitors running shows Running in background (Stop's `background_tasks`; observed on 2.1.301, shells on 2.1.303). Files: Read/Edit/Write/Grep/Glob, and the files a finished Bash command plainly read or searched. | Installed version checked, and the installed 2.1.299 binary names the PostToolBatch event; base prompt, attention, privacy and concurrent terminal fixtures pass. Real authenticated tasks on 2.1.318 (`verify.sh agents`): it asks to trust every new task workspace, with "No, exit" selected (Noon shows Needs input meanwhile), but not again on Resume; Working, the tool and the watched write, Review; Running in background for a background shell, which Stop ends; Resume shows the earlier conversation and continues into a next prompt. |
| Codex 0.160.0 and later with stable hooks (installed 0.180.0, source reviewed through 0.180.0) | `codex_hooks`: foreground literal prompt and invocation-only hooks; tools/attention/finished turns, and the files a finished shell command plainly read or searched (never edits). A turn that leaves a command running shows Running in background until it ends (the agent's process tree; checked end to end on 0.162.1). Hook definitions are identical for every task, so the user trusts them once. | Adapter regression fixtures pass, including identical definitions across tasks. Version/help/features admission; installed 0.166.0 discovery checked (`check_codex_hooks_installed.py`, all checks). Upstream hook files compared through 0.180.0. The installed 0.180.0 check also received a generated title and a Noon tool reply in the same chat. Real authenticated tasks on 0.166.0 (`verify.sh agents`): it asks to trust the repository root once. On 0.162.1 it then asked to review Noon's seven hooks, with "Review hooks" selected; until they're trusted Noon sees only writes ("connecting", Needs input). Since AG-R4a the hooks' definitions are the same for every runtime build, so they're trusted once (checked by `check_codex_hooks_installed.py` with a second build); the first task after updating from an earlier build asks once more, and switching between an earlier build and a newer one asks each time. Then Working, the hooks' turn and shell command, the watched write, Review. On 0.166.0, a `nohup … &` command it ran was never seen running once its shell command returned (polled every 0.2 s), so Stop had nothing to end; whether Codex ended it or it never started isn't known. Resume shows the earlier conversation, but no hook fires until the next prompt (Noon shows "connecting" meanwhile). On Resume, an update offer can appear with "Update now" (`npm install -g`) selected. |
| Codex 0.160.0 and later whose hooks aren't stable | `codex_terminal`: `--no-daemon -- <literal prompt>`, isolated CWD, terminal replies/approvals and process status. No hook/config/permission override is added. Files the agent writes are observed from its workspace (AM4); reads need hooks. | Disposable launch/input/stop/restart/scope fixtures pass, including a newer fixture version. |
| Codex older than 0.160.0 or without the options, custom commands, Gemini/OpenCode | Manual terminal/process fallback; no inferred structured activity beyond files the agent writes, observed from its workspace (AM4); reads need hooks. User supplies instructions/options. Background/daemon behavior of arbitrary commands is outside the managed provider contract. | Experimental; no exhaustive version compatibility claim. |

**Observation tiers (AM5):**
- **Tier A, hooks** (Claude Code, Codex with stable hooks): reads, edits,
  searches, approvals and finished turns, plus every workspace write.
- **Tier B, workspace** (any command in the terminal: Codex without hooks,
  Gemini CLI, OpenCode, custom commands): edits and Git state; the task looks
  busy (Working, a glowing token) while it writes in its workspace and its
  terminal prints, both within five seconds (AG-R3, the runtime's rule,
  wherever the project is shown); the user's own save while the agent prints
  nothing doesn't count. No reads, approvals or finished turns. A Codex task
  whose hooks weren't trusted stays "Waiting for Codex" and counts as
  this tier: it moves on edits and looks busy while it writes and prints.
- **Tier C, manual:** observation unavailable (the watcher couldn't start); process
  status only.

Changing custom arguments, the executable, or opting out of task submission keeps
the manual launch path. Atlas does not upgrade providers, authenticate accounts,
grant permissions, infer tests passed from a finished turn, or attach to an
existing provider conversation. The task's requested areas are context, not an
access sandbox. Source repository files, session identity, creation baselines and
retained workspaces remain subject to the existing preservation rules.

**Shell reads (user decision, October 14):** agents often read code with shell
commands rather than a file tool, so Atlas reads the command a finished `Bash`
call reports (`tool_input.command`, both providers) and attributes the files it
plainly read (`cat`, `nl`, `head`, `tail`, `sed` without `-i`, `awk`) or
searched (`grep`, `rg`). This is
`Runtime/src/shell_reads.rs`:
- Only literal words count. A variable, glob, `~` or `..` is never a file, and
  a command with command substitution, subshells, process substitution or a
  here-document gives no files.
- Each path must be a regular file inside the task's workspace, with no
  symlinks, and at most 64 files are reported per command.
- Neither agent reports a command's exit status, so a file counts only when
  its command certainly ran:
  - never after `||`;
  - nothing from the first `if`, loop or `{ …; }`, or `exit`, `exec`, `eval`
    or `source`, onward;
  - after `&&`, or `;` under `set -e`, only when everything before it
    certainly succeeded. Atlas knows that only for a whole pipeline run in this
    shell with no redirection:
    - a `cd` into an existing folder;
    - `true`, `:` or `echo` with literal arguments, and `pwd`;
    - valid `set` options;
    - `cat`/`nl`/`head`/`tail` of existing files, with option forms macOS
      accepts, before the first file. A GNU-only option such as `head -n -5`,
      an option after a file, and `head -n 0` all fail on macOS.

    A search or script (`grep`, `rg`, `sed`, `awk`) can fail, so it never
    counts as succeeded.
  - **zsh**, the macOS default shell, stops at more:
    - a glob that matches nothing stops the whole command at a builtin, and
      keeps any other command from running, so a command with a glob counts
      nothing;
    - an unquoted `=word` stops the whole command;
    - `ERR_EXIT` may be spelled any way.

    Under `set -u`, a variable stops the count.

  A line break after `&&` or `||` continues the command, as in the shell. A
  command Claude reports as failed counts nothing. A differential test runs
  generated command chains in the real bash and zsh and checks that every
  credited file belongs to a command that ran.
- **Known gaps** (from the final review, left for a follow-up):
  - A `cd` inside a list sent to the background with `&` (`cd sub && npm run
    dev & …`) is followed under bash, which runs the list in a subshell, so a
    later relative read can be credited to the wrong folder.
  - A read whose redirection fails, such as a write outside Codex's sandbox,
    never runs, but its files are still credited. A command that ran but
    failed before reading (a bad `sed` script) still counts.
  - A command's reads (up to 64 files, a packet each) go through a Unix
    datagram socket with macOS's 4 KiB buffer. The supervisor drains it
    every 10 ms, and the hook gives the batch 100 ms, because the agent waits
    for it. On a loaded Mac the batch's tail can be dropped: GitHub's runner
    lost 5 of 65 (CI1). The command's own return goes first, so a task's
    state is never affected. A larger `SO_RCVBUF` on the receiver would
    remove the loss (follow-up).
- A relative path resolves from the directory the hook reports. In a command
  with any `cd`, `pushd` or `popd`, it counts only after a `cd` to an absolute
  path.
- Codex 0.167.1 reports the execution directory in local tool hooks' `cwd`
  (0.169.0's `tool_cwd`; a command on a remote executor keeps the session's);
  relative paths resolve from that directory and remain bounded to the
  workspace. Older versions that omit it fall back to the task's folder,
  so a same-named file there can be credited instead of one in a subfolder.
  Remote executor paths are not covered by this local-hook guarantee.
- The command itself is never sent or stored, only the files' workspace
  paths.
- **A task's copies (XP8):** the agent is given its copies as working
  folders (`--add-dir`, both agents, on start and resume; as XP0
  measured, both name them to the model, and Claude Code still asks for an
  edit or shell write there as in its own workspace). Its file tools and
  plainly written shell reads there are the copy's reads, searches and
  edits; any program's writes there are seen by the copy's own watcher.
  Codex's patches in a copy are seen by that watcher, as in the workspace.
- **Files in other imported projects (XP4, `activity_places_v1`):** a file
  tool's path, a plainly read or searched file, a plainly written target
  (AF1's forms) and, for Codex, a path an `apply_patch` names, that is a
  regular file of an imported project outside the task's workspace is
  recorded as `outside` with the file (relative to the checkout holding it)
  and its place: the project, and `folder` (the project's own folder) or
  `other` (any other checkout). The nearest `.git` above the path decides
  the project, so a repository nested in another counts only when it is
  imported itself. The hook reads the projects (read-only, from
  `atlas.sqlite3`) only for a path outside the workspace. Rules and gaps:
  - plain literal shell forms only, as above; a shell command looks only in
    projects' own folders and Noon's task workspaces, never in another
    worktree elsewhere (a file tool's path can be anywhere);
  - imported projects only: a path in a folder Noon doesn't hold is never
    recorded;
  - a program's own write outside the task's workspace is seen only when a
    hook names it (a build script's output isn't);
  - terminal providers (Gemini CLI, OpenCode, custom commands) are never
    seen outside their workspace;
  - Codex's `apply_patch` paths come as the model wrote them; relative ones
    join the payload's `cwd` (XP0: the task's workspace). A patch over
    16 KiB isn't read.
- On the map, only activity recorded in the last 5 seconds lights up.
  History replayed at launch, or a finished task's reads when it is selected,
  never does.

**Latest versions (user decision, October 14):** Atlas always supports the
latest Claude Code and Codex. Version checks are minimums, not exact lists:
the Codex terminal contract accepts 0.160.0 and later while `--help` still
lists `--no-daemon` and `[PROMPT]`, with revalidated repository identity, and
refuses with a reason when an update drops them. Codex structured hooks
accept the same versions while `features list` reports `hooks stable true`.
Claude Code has no version gate; its PostToolBatch hook starts at 2.1.289, its
Interrupt hook at 2.1.335.

**An answered approval (PN3, December 22):** no hook of either agent says that you
approved: the next is the tool's return, minutes later for a long command. So the key
that answers the dialog in the task's terminal (on the Mac or the phone) settles the
approval asked first: Return, 1–9, Esc or Ctrl-C, and Codex's letters `y a p d n`.
Pastes, arrows, clicks and new lines in a text don't. A question is settled by its own hook, or by
leaving it. A refusal and an interrupted turn read "ready", from Claude Code's
Interrupt (before 2.1.335, from its idle notice a minute later) or Codex's; with a prompt
queued, Claude Code goes on with that, so it stays "working". An agent still running in the background
after an interrupt shows with its next tool. When a hook says that another request
went on than the one a key settled (two asked at the same moment), Claude Code's is put back.
Known limit: Noon goes by the key and doesn't read the dialog, so one
pressed for something else while it's open (a number to move through a dialog's own
text field, say) clears "Needs approval" early; the dialog stays in the terminal.

**Background subagents (October 16):** for Claude Code, a reply that ends
while a background subagent still runs keeps the task Working, and "Response
finished" comes when Claude's reply after the last one ends. Codex is not
covered: its Stop payload doesn't list running agents. Codex 0.162.1 has
SubagentStart/SubagentStop hooks, but using them changes Atlas's hook
definitions (one more trust prompt) and is a separate follow-up. Until then a
Codex task may show "Response finished" while a subagent still works.

**Commands left running (October 18):** a turn that ends while a command the
agent started still runs (tests, a build, a dev server) shows "Running in
background", busy and without attention, and "Response finished" comes once
it ends. Claude Code lists them in Stop's `background_tasks` (shells and
monitors) and wakes its agent when they end. Codex's hooks don't list them,
so Atlas reads the agent's process tree: a child of the agent's process group
in a session of its own is a command (Codex 0.162.1 starts each command that
way; its MCP servers get process groups of their own and don't count). A
command holds only the reply that left it running: one still running when
the next turn starts (a dev server) holds no later reply, and a new one
holds again. For Claude a prompt after a held reply is told apart from
Claude waking the agent by the next Stop: fewer commands means one ended.
`check_codex_hooks_installed.py` checks the Codex rule against the installed
Codex, since the process layout isn't a Codex promise.

Codex discovery allows two seconds total for the version/help/features checks.
A managed launch whose cached choice is terminal-only checks again at submission,
so a temporary startup timeout does not keep later tasks without activity hooks.
Custom launches and an explicit observation-off choice keep their existing behavior.
Already-running terminal-only tasks cannot acquire hooks in place.

**A model or effort switched in the task's terminal (November 19,
`agent_choice.rs`).** Claude Code 2.1.329's hooks name the effort
(`effort.level` on tool and Stop payloads) but not the model after
`/model`, which it saves as the default for new sessions (`model` in its
user `settings.json`). Codex 0.169.0's name the model on every payload but
not the effort, which its `/model` picker saves (`model_reasoning_effort` in
`config.toml`, the active profile's first). So a root hook sends a `Choice`
packet for the payload's value, and at a session's start and a turn's end
one for the saved value; only those keys are read from those files. The
supervisor keeps the first value of each (or the launched one) and records a
later change on the task (`agent_model`, `agent_effort`, `agent_choice_at`);
the app makes it the project's remembered choice for that agent. A saved
setting is the agent's for all its sessions, so a saved reading carries the
file's modification time, and its change counts for a task only when the
task's own terminal was typed in within the 5 seconds before that time (1 s
of slack for file systems that round to the second; focus reports aren't
typing); otherwise (another task's terminal, one outside Noon, a prompt typed
afterwards) it is only the next baseline. A removed setting (`/model default`) reads as `default`, the app's
"Agent's default". A subagent's values are ignored.
`check_claude_hooks_installed.py` checks that a Stop names the effort and
`check_codex_hooks_installed.py` that payloads name the model.

**When Codex ships a release,** run two checks:
- `scripts/check_codex_hooks_upstream.py` compares the upstream files that
  define hook payloads, configuration, trust, execution, thread titles,
  terminal output and plugin loading against the last reviewed release
  (`REVIEWED`, now `rust-v0.180.0`). Review the listed diffs (`--diff`)
  against `Runtime/src/codex.rs`, `codex/plugin.rs` and `agent_title.rs`.
- `scripts/check_codex_hooks_installed.py` runs the installed Codex, after
  updating it, with a private `CODEX_HOME` and a stand-in model server on
  127.0.0.1 (no account, no settings changed). It checks that Codex lists
  Atlas's seven hooks without warnings, that trust given once covers a later
  task, that every hook Atlas reads (including an approval request) reaches
  the task's socket, and that a task through Atlas's runtime is observed from
  ready to review. It requires a generated title both with and without
  Noon's tools. With tools, the first turn must offer all three and receive
  a real `noon_status` reply recorded against that same task. Check both
  scripts before updating `REVIEWED`. Both passed on 0.180.0.

Until a change is reviewed, a payload whose form Atlas can't read (not JSON, an
unknown event, a field Atlas needs missing or of another type) becomes a minimal
notice from the hook. Size alone never does: the hook reads only the fields it
uses and skips the rest, such as an MCP screenshot's result, and drops a payload
over 64 MiB. Atlas then stops claiming that turn's status, shows "Waiting for Codex"
with attention, records one incomplete-activity note, and resumes with
the next prompt; the terminal keeps working. A change that keeps the same form
but changes what an event means can't be detected this way, which is what the
two checks above are for. [Official OpenAI hooks documentation](https://learn.chatgpt.com/docs/hooks)
requires review/trust of non-managed hooks; Atlas does not bypass that policy.
Conversation titles (PL6, November 16): Noon reads the title an agent sets on
its terminal (OSC 0 and 2, never changing the bytes; cleaned of spinners and
control characters, at most 80 characters, never used in a path or command).
Claude Code 2.1.325 sets it within 1–2 s of the first prompt ("✳ <title>");
Codex 0.169.0 does with `-c tui.terminal_title=["thread-title"]`, which Noon
passes (its thread's id first, the title about 5 s in). Codex 0.180.0
can show the first prompt while it names the chat. Its
[temporary title thread](https://github.com/openai/codex/blob/rust-v0.180.0/codex-rs/tui/src/temporary_structured_request.rs#L76-L125)
replaces command-line MCP server definitions with disabled entries, which
can lose their transport and prevent the title request
([openai/codex#53087](https://github.com/openai/codex/issues/53087)).
It disables plugins separately. Noon supplies its tools through a
task-specific plugin when available (AC4 below). The chat keeps the tools
and Codex generates the title. Noon reads the updated terminal title and
leaves any user rename in place. It never reads the transcript or asks
another model for a title.

Settings → General → Skip cross-task tools for Codex is off by default.
It preserves the former “Prioritize Codex chat titles” opt-out. It can help
when plugins are unavailable and the direct server declaration keeps Codex
from naming a chat. Only new Codex tasks use the changed setting.
Folder trust (PL4, November 16): a task's workspace is a Git worktree, and both
agents trust a worktree when they trust the repository's own folder (checked on
Claude Code 2.1.325 and Codex 0.169.0), so each asks once per project and Noon
records no trust. `scripts/agent_trust_probe.py`, run by both installed-agent
checks, catches an agent update that asks in every workspace again.
Skills in the first message (SK0, November 17): the task box's text is the
agent's first message, and each agent runs a skill it names there, as if typed
in its terminal: Claude Code a message starting `/<skill> <arguments>` (the
skill's body reaches the model with `$ARGUMENTS` filled), Codex a `$<skill>`
mention anywhere in it; both from the repository (committed, so in the task's
worktree: `.claude/skills`, `.agents/skills`) and from the user's own folder
(`CLAUDE_CONFIG_DIR/skills`, `CODEX_HOME/skills`). Checked on Claude Code
2.1.327 and Codex 0.169.0 in their own terminal interfaces against a stand-in
model (no account) by `scripts/agent_skill_probe.py`, which both installed-agent
checks run; a message naming no skill reaches the model without any.

**A new conversation in the task's terminal (N11).** Claude Code runs
with `--session-id <task id>`, and Noon's hooks follow one conversation at
a time: the launched one until a root `SessionStart` whose `source` is
`clear` or `resume` names another (`/clear`, `/resume`); from then on only
that one's events count. The conversation is kept beside the task's hook
socket and in the runtime's data folder (`conversations/<task id>`, removed
with the task), and Resume continues it (`--resume <it>`). Any other
conversation's events, a nested agent's (which starts as `startup`) or one
of a subagent's starts, are dropped as before. Codex follows its thread the
same way (`/clear` sends `clear` from 0.167.0's `SessionStart`; Resume
still takes the folder's newest, `resume --last`). A move the supervisor
wasn't told of (a full socket) is told by the next hook, before its own event.
Commands the last conversation left running hold no reply of the new one. Both record a
`conversation` activity (`clear` or `resume`), and the task reads Ready.
`check_claude_hooks_installed.py` checks that Claude's `SessionStart`
names its `source`; print mode can't run `/clear`, so the switch itself is
checked by the runtime suite's fixture.

**When Claude Code ships a release,** run
`scripts/check_claude_hooks_installed.py` (AG-R4c). It starts the installed
Claude Code through Noon's runtime with Noon's session-only hook plugin, in
print mode, against a stand-in model on 127.0.0.1. The wrapper clears every
inherited `ANTHROPIC*` and `CLAUDE*` variable and `AWS_BEARER_TOKEN_BEDROCK`,
then sets a dummy key and a private `CLAUDE_CONFIG_DIR`. It refuses to run
under managed settings (`/Library/Application Support/ClaudeCode`, or a
configuration profile in `/Library/Managed Preferences`). It checks:
- ready, working and review;
- a `Read`'s start and its return as the read of README.md;
- a command's approval request (the approval state), and that print mode
  denied the command;
- that the turn's requests reached the stand-in.

And, in its own terminal interface: a skill in the first message, one trust question
for a repository and its worktrees, and what Noon says when an approval is answered with a
number, Return, "No" or Esc, and with two asked at once (PN3).

On 2.1.356 all checks pass. They leave out the `Notification` hook behind Needs
input; only `verify.sh agents` (AG-R1, on the user's account) covers those.

**Messages between agents (MG10).** Noon doesn't carry messages between agents. When
Claude Code hands one to an agent, Noon's prompt hook reads the opening tag of that
prompt (which process sent it) and records which of its tasks messaged which, and when;
the record holds no text. What the agent's own screen shows of a message is terminal
output, which Noon keeps like all of it. That tag is the one thing Noon looks for in a
prompt.

**A task's attachments (AT2, `attachments/given.rs`).** The files a user
attaches to a new task (PROTOCOL.md, "A task's attachments") are named to its
agent by path, the one way both agents document and the only one that takes any
kind of file. At a start with attachments the supervisor adds one block after
the instructions and the scope and systems blocks: a line saying what they are,
then for each file still on disk its path, kind (a file's size) and the name the
user knows, quoted. The paths are the agent's own `TMPDIR`'s, so the block isn't
stored on the record. Nothing is added on Resume.
- **Claude Code** reads each file with its Read tool. `--allowedTools` carries
  `Read(//<folder>/**)` for the attachments folder as `TMPDIR` names it and
  again for where that link leads (a rule is matched against both: probed on
  2.1.358), beside `mcp__noon__*` in the one option, on a start and on Resume,
  which doesn't restore it. A folder whose path holds a character that means
  something in a rule, or one the agent replaced by a link, gets none: Claude
  Code asks. Never `--add-dir` (the folder
  would be writable by the mode) or `@path` (not with a space, not documented
  for the first prompt).
- **Codex** gets each image as `--image=<path>` before `--`, which attaches it to
  the first message (0.160.0 to 0.180.0); never `-i <path>`, which takes the
  prompt too. Resume passes none: Codex keeps the images in its session. Other
  files are read with its tools; both sandbox modes Noon offers can.

**What Noon tells agents, and when (AC2, the agents' coordination sprint).**
Through the hooks it already has (no definition changed, so no new trust
prompt), Noon's hook command prints one line of
`{"hookSpecificOutput": {"hookEventName", "additionalContext"}}` at four
moments, and nothing otherwise:
- **Session start** (startup, resume, compaction): a brief, when another
  task of the project runs: up to three of them (name, provider, how many files in
  which system, last edit; "And 2 more." for the rest),
  the files this task shares with them and their merge forecast. At most
  600 characters.
- **A prompt:** what changed since the agent was last told (a task started
  or ended, a file newly shared, a forecast turned to conflicts), or nothing.
  **A merge** (PA1): when a task is merged into the project's branch (by
  Noon, or since OG1 in a terminal or by a pull, seen in the branch), each
  task that was running then (its copy predates the merge) is told once, at
  its next prompt, which of its files the merge touched (files it changed,
  files its changes import, files that import them; three named) and the
  command that shows the change (`git diff HEAD...<branch> -- <path>`),
  said as final and not its to change; a merge that touched none of its
  work is one short sentence. It is never told to merge or rebase, and its
  copy is left alone. Reading or editing a file a merge changed gets one
  note per file per merge. `noon_status` lists such merges, `noon_file`
  leads with one. A task that took the merge since ("Update from …") or was
  still preparing when it began isn't told.
  **Commits no task landed** (MG7: the user's own, a pull's, another
  branch's, a squash) are told the same way, as the branch's: "main gained 8
  commits. It changed 2 files you changed (…)". Several such moves not told
  yet are one. A task that has them all, or whose files already read the same,
  isn't told, nor is anyone of a branch reset or rewritten; what a rewrite
  dropped before it was told is forgotten. A merge's sentence is marked
  told only once it is printed, and never crowds out the prompt's other
  news (it waits for the next call). **News at a tool call** (PA2): a merge
  and a forecast turned to conflicts don't wait for the user's prompt; a
  working agent's next tool call carries them, ahead of its notes, at
  most once a minute (the forecasts looked at once a minute; a merge costs
  one indexed read a call), and the prompt doesn't repeat them. Since MG2 that
  is any finished call, whether or not it names a file: Claude Code's hook
  fires for every tool, failed calls included; Codex's (probed on 0.169.0)
  for shell commands, whatever their exit status, and for other tools that
  succeed, not for one that fails. The cost of a call that names no file, p95
  on the setup below: 0.03 ms within a minute of the last news (no database
  opened), 0.26 ms otherwise, 13 ms at the one call a minute that looks at
  the forecasts. A landing waits, about two seconds, while the
  task's branch has just moved and Noon hasn't read it yet: it may have been
  merged by this very call. No hook
  definition changed (no new trust prompt); Claude Code's `PostToolBatch`
  is where this would move if the definitions change for another reason.
  **Subagents** (MG1): Claude Code's hooks fire for an agent's subagents too.
  A subagent is told only the notes on the files it reads or edits,
  remembered apart from the main agent's (its own keys in `told.json`, the
  newest 128 for an hour): no brief, merge, update, dependency or forecast
  news, which would be used up without reaching the task's own agent. Codex's
  subagents are told nothing.
  **An update** (PA7): after the user's "Update from …", the agent is told
  once, first, at its next tool call or prompt, which files arrived in its
  branch (three named) and to read them again before relying on them,
  said as final. **A dependency** (PA3): the first time another task changes
  a file this task's changes import, or that imports them (one import deep,
  each task's own edges; a likely edge said as "may import"), the prompt
  says so once for each task and changed file (two a prompt), naming one of
  the agent's own files "and 2 more of yours" (MG5), and points at `noon_file`; a clean
  forecast is told as "no text conflicts" everywhere.
  Measured (release, 10 tasks × 5,000 files, a 2,000-file merge, the
  forecasts looked at every call): read 8.6 ms, edit 1.1 ms, prompt 6.4 ms,
  brief 24 ms at p95.
- **A read** (Claude's Read, Grep, Glob; both agents' plainly read shell
  commands) and **an edit about to happen** (Claude's Edit, Write,
  MultiEdit; a Codex patch, through its `apply_patch` or a shell command
  running it; either agent's shell command that writes a file, AF1:
  output redirections (`>& file` included), here-documents into a file, `tee`, `sed -i`,
  `perl -i`, plain literal words only; a subshell or a substitution ends
  what is followed, so the commands before it still count, XP11; in the
  workspace or one of the task's copies): a note on each file (two at most)
  another live task changed (in its change list, or an edit in the
  activity journal in the last 60 seconds that the list hasn't caught up
  with), touched in the last 5 seconds, or is predicted to conflict with
  this task on. A note repeats for a file after 10 minutes, or at once when
  what it says changed. It names the file (MG5), a long path by its end
  ("…/AtlasCore/Protocol.swift"), and is at most 240 characters. A task with no listed
  changes is said to be still working, with the file it last touched
  (the brief, `noon_file`), so "no changes" never reads as an all-clear.
  A running task whose changes Noon couldn't list (the last listing failed
  or was cut off, or none came in the task's first two minutes) is named in
  the brief and in every reply of the three tools, however short ("Noon
  doesn't have all changes of “…” yet, so …"); its counts read "at least"
  or "maybe more", and the merge order says who isn't in it. The agent's own
  task is named so only by `noon_status`. It ends only with a listing that
  works (MP4).
  A task's name (which can be the title its agent gave the conversation)
  is told as its first line, at most 60 characters, with control,
  zero-width and direction characters removed and Noon's own quotation
  marks “ ” replaced, so it can't start a line or close its quotes. In
  every text Noon prints to an agent, the tools' replies included, a line
  break or hidden character that a path, a system's or a project's name
  holds becomes a space; an ordinary path is told exactly, spaces
  included (PA8). **A task's one name** is the user's name for it, else the
  title its agent gave the conversation, else its instruction's first line.
  When it changes after an agent heard the old one (`told.json` keeps the
  name last used), the next mention with room for it reads “new” (earlier “old”),
  once (MG5). A copy of a task goes by its task's name.
  **What a task was asked (MG9)** is the first line of the instruction it
  was started with, at most 120 characters, cleaned as a name is and quoted
  (“login” (Codex), asked “Fix the login redirect”), when its name isn't that
  line. The brief tells as many as leave its other sentences in, `noon_status`
  the same (`detail: "full"` for the rest). Nothing is summarised, and later
  prompts aren't read.
Verified with the installed agents and stand-in models
(`check_claude_hooks_installed.py`, `check_codex_hooks_installed.py`):
Claude Code 2.1.319 sends each as a system message ("SessionStart hook
additional context: Noon: …", "PostToolUse:Read hook additional context:
Noon: …"); Codex 0.166.0 as input text of its next request. The hook works
within 500 ms (p95 on 10 tasks of 5,000 changed files: a note 3 ms, a
prompt 8 ms, a brief 29 ms) and prints nothing on any error. A read that
doesn't return (a network home folder) is ended from outside, before the
agents' own 2 s limit shows the user an error: the event is reported
first, nothing is printed, and the next hook tells what wasn't told
(`hook_limit.rs`). A stall before the event (more than 1.5 s) loses that
event, as the agents' limit did. What it told is kept beside the task's
events socket (`told.json`) and recorded in the activity journal
(`advice`). A task started with notes off
(`ATLAS_AGENT_NOTES=0`, AC4's switch) is told nothing.

**A command that names a contested file (MG6).** Before a shell command runs
(both agents; a subagent's too), each path in its text that another running
task has changed gets the ordinary note, whatever language would write it:
"Noon: your command names src/a.ts, which “…” modified 3 min ago." A path is
a whole word or a whole quoted string, taken against the folder its part of
the command runs in (`cd`, a subshell's own, `git -C`, else the agent's) or
written out under the task's workspace; the same path in another checkout, or
in a folder that can't be told, isn't one. The parts that can only read
(`cat`, `grep`, `sed` without `-i`, Git's commands that don't change the
working files, `agents/contested/reading.rs`) are left out, unless their
output is redirected to the path, or what they print is piped to a program
that runs it, patches from it or writes the files it names: a plain read gets
its note after it, as above. Two notes a command, the files
not told of yet first, each repeated as any note is. It is recorded as the
note it is, never as a read or an edit, and the command isn't kept. Replayed
on five agents' commands of December 21, 2026: writes by script to a file
another task had changed, 32; never warned of, 8 before and 3 after; notes an
agent, 1.0 to 1.6 times as many (naming reads too, up to 2.75 times). The
whole hook with 500 contested paths, release, p95: 0.9 ms for a 16 KiB
script, 8.0 ms at the limit of 256 KiB, past which a command isn't searched.
Not seen: a path built from pieces, or named in a script file the command
runs (one the same command writes is).

**Told across projects (XP10).** A task with copies of other projects
(XP6–XP8) is told, through the same moments and bounds:
- **The brief** adds one advice naming each copy: "Noon: you also have your
  own copy of NAME at PATH (its original is at PATH). Work in the copy: Noon
  reviews and merges it." A copy cleaned up since the task started: "Noon:
  your copy of NAME was removed; this task no longer works there." Within
  600 characters; past them the rest are counted and the agent is pointed at
  `ATLAS_TASK_COPIES`, which names every copy (removed ones marked). It is
  an advice of its own, so a start's output joins two and can reach 1,201
  characters.
- **A read or edit in a copy** (Claude's file tools before or after, both
  agents' plainly read shell commands, a Codex patch) is noted as any file
  is, from that copy's project's facts: the other tasks there, another
  task's copy named as its task.
- **An edit in a project's own folder** (XP4's `outside` record with a place,
  so after Claude's Edit or Write succeeds, or a shell write or Codex patch
  there): once per project per task per 10 minutes, "Noon: this file is in
  NAME's original folder. Your copy is at PATH; changes here aren't reviewed
  or merged with this task." or, without a copy, "…in NAME, which this task
  has no copy of; the change lands in its folder directly." The task's own
  project's folder is said the same way, its copy being the task's own
  workspace. When name and path pass 400 characters, the copy is "the
  workspace you started in" for the task's own project, and
  `ATLAS_TASK_COPIES` for another. Reads there say nothing.
- **`noon_file`** takes a path in a copy (answered from its project, its
  `diff` too);
  **`noon_status`** adds "In your copy of NAME (PATH): …" for each running
  copy, naming at most 8 tasks in all (the rest counted); a copy whose
  facts can't be read is said on its own line, the rest of the answer
  unchanged.
  On an overloaded computer (MG11) it says so, whatever else is cut: "This
  computer is overloaded: load 47 on 18 cores; tests with time limits may
  fail."
Real agents (XP11, `test_real_agents.py test_task_across_two_projects`,
November 13): Claude Code 2.1.325 and Codex 0.169.0 each edited only the
task's workspace and its copy, also when the instruction named the
original folder; both projects merged. Claude Code in auto mode made
both edits in one shell command that also ran the server in a subshell,
which then named no file to its hooks: the watchers saw those writes, each
under its own record. Since November 20 the writes before a subshell count.
Measured with the installed agents and a stand-in model
(`measure_agent_channels.py --copies 2`, Claude Code 2.1.325, Codex
0.169.0): a task without copies costs what it did (standing 65 and 1,529
characters, instructions 290 and 282); with two copies the brief is one
398-character advice in both agents.

**Noon's own server, declared (AC4).** Every observed task's agent gets
Noon's read-only MCP server (`atlas-runtime mcp`, three tools: `noon_status`,
`noon_file`, `noon_find`) on start and Resume unless disabled at launch.
Claude Code uses `--mcp-config` and `--allowedTools mcp__noon__*`. Codex uses
`default_tools_approval_mode="approve"` only for Noon's server. When
`features list` reports `plugins stable true`, Noon enables a temporary
[local plugin](https://developers.openai.com/plugins/build/plugins) on this
invocation with `-c plugins.noon@<market>.enabled=true`. The observer keeps
the manifest and `.mcp.json` in a locked folder under Noon's private
`codex-plugins` app data, outside the workspace and scratch space. A unique link in
`$CODEX_HOME/plugins/cache` exposes `<market>/noon/local` until the observer
exits. A later launch can remove abandoned folders and matching links after
a crash. Noon never edits Codex's settings or installs a marketplace.

At launch and Resume, after setup, Noon checks both user and worktree
configuration for disabled plugins and explicit `mcp_servers.noon` entries
that would take precedence over the plugin. Either case, an unreadable
configuration, a custom profile, a conflicting command-line option or an
unusable cache keeps the direct `-c mcp_servers.noon.*` declaration. This
pins the command and task arguments. Codex may keep the prompt as its title
on that path.

Measured without an account (`measure_agent_channels.py --call mcp__noon__noon_status`):
Claude Code 2.1.319 carries the three tools' names (65 characters) in every
request and loads them with ToolSearch before a call, which its print mode
then answers (the pattern pre-approves); Codex 0.166.0 carries the
`mcp__noon` namespace (1,529 characters, its instructions included) and
answers the call. The brief's last sentence names the tools only when they
are declared. With the real agents under their default permissions, see
`build/Agents/ac4/` (`test_mcp_trust.py`, `test_noon_server_declared_*`).

**An MCP server Noon declares (N4, November 6; `scripts/test_mcp_trust.py`,
opt-in like the agents tier; records in `build/Agents/ag0/`):** a stand-in
stdio server (`scripts/mcp_stub_server.py`, one `ping` tool) was declared to
the installed agents, each declaration on two tasks in a row, the task asked
to call the tool once. Every task started the server, listed its tool and
called it; no dialog asked about the server itself, on the first task or the
second (the folder-trust dialog was the usual one).
- **Claude Code 2.1.319:** declared in a plugin's `.mcp.json` (a second
  `--plugin-dir`, as Noon's own plugin would carry it) or with
  `--mcp-config`. In the default permission mode (run with `--mcp-config`
  only; the plugin route ran in the user's auto mode), calling the tool asks on
  every task ("Tool use: noon — Ping Tool (MCP) … Do you want to proceed?";
  Noon shows Needs input; its "don't ask again" covers that task's folder
  only). With `--allowedTools mcp__noon__ping` (and `--mcp-config`) nothing
  asks. A user whose mode approves tools by itself (auto mode, as here)
  isn't asked either way. The plugin route's tool names weren't checked
  against `--allowedTools`, and only the literal name was checked, not the
  `mcp__noon__*` pattern AC4 passes (AC4 checks it).
- **Codex 0.166.0:** declared with `-c mcp_servers.noon.command=…` and
  `-c mcp_servers.noon.args=[…]` beside Noon's hook options. With on-request
  approvals, each task asks 'Allow the noon MCP server to run tool "ping"?'
  (Allow, Allow for this session, Always allow, Cancel); with `-c
  mcp_servers.noon.default_tools_approval_mode="approve"` nothing asks. A
  configuration that approves everything ("YOLO mode", as here) isn't asked
  either way.
- **So** Noon declares its server read-only with its own tools pre-approved:
  for Claude Code, `--mcp-config` with `--allowedTools` naming its tools;
  for Codex, the plugin or direct declaration above with
  `default_tools_approval_mode="approve"`. A tool that writes would rightly need the agent's approval
  and isn't part of the read-only server (AG3 holds). The runtime observes a
  task only with the agent's default arguments, so the declaration is the
  runtime's own options, never the user's.

On the final release candidate, the user runs one authenticated task per provider
in a disposable repository, handles input/approval, inspects output/changes,
switches projects while work runs and stops the task. Record the exact versions
and outcomes. Final migration archives and candidate-wide checks remain R5.

Evidence for this slice: `build/R3Evidence/installed-contracts.json`, provider
fixture/unit/control logs, private arm64 Debug build and strict signature check.
