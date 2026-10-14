# UI2 + UI3 — tools check, Rescan, and one way to start a task: handoff

**Result:** a person can see why a task can't start and fix it in place, and
starting a task works the same way for Claude Code and Codex.

## UI2 — tools check and Rescan

- **The runtime's `tools.check`** (advertised as `tools_check_v1`) reports
  Apple's Git and the agents.
  - Git: `xcode-select -p` first, which never shows Apple's install dialog,
    then `/usr/bin/git --version`. The answer is available with its version,
    `command_line_tools_missing` or `git_unusable` (for example, Xcode's
    license not yet accepted). Each probe is bounded to 2 s.
  - Agents: the existing `providers` list.
- **Agent discovery** adds `~/.npm-global/bin`, `~/.volta/bin`, `~/.bun/bin`,
  the newest nvm Node folders, and `/opt/local/bin`. An app opened from the
  Finder only gets the system PATH.
- **The app** loads `tools.check` on connection (`providers` from an older
  runtime). It offers:
  - **Rescan** in the composer, New Task and the launch sheet;
  - **Install Command Line Tools** (`xcode-select --install`, Apple's
    installer) when they are missing.

## UI3 — one way to start a task

- **AtlasCore's `AgentLaunch`** works out, for Claude Code and Codex:
  - **the launch mode:** Claude with hooks; Codex with hooks or in terminal
    mode, by capability;
  - **a plain summary** of what Run does;
  - **or the reason it can't start**, in words a person can act on: not
    found (with where Atlas looked), a Codex version that can't receive tasks,
    or a missing or unusable Git.
- **The composer:** a real agent menu with a checkmark, the unavailable
  agents marked, More Options… and Rescan. Send uses the chosen agent. When
  the agent can't start, the hint line shows the problem with its fix
  buttons.
- **New Task:**
  - the agent picker sits under the project, above the prompt, offering the
    two supported agents;
  - Return and "Run with <agent>" do the same thing for both;
  - Save Draft stays, and a note says other agents and custom commands run
    from a saved draft;
  - the made-up "Other terminal agent" choice is gone.
- **The choice** is remembered (`atlas.preferredAgent.v1`).
- **`AtlasStore.runTask(agent:…)`** replaces `runClaudeTask`, keeping UI1's
  submission IDs (now keyed by agent too) and late-error reporting.
- **The user guide** describes the checks and Rescan.

## Checks

- Core 218, including the new `AgentLaunchTests`: modes, missing and
  unsupported agents, Git problems, decoding.
- Rust 303, clippy clean.
- `test_runtime.py`, including the new `tools.check` test (the same agents
  as `providers`; Git reported).
- The private Debug build succeeds.
- **Live `tools.check` on this Mac:** Git 2.54.0 (Apple Git-157), Claude Code
  at `~/.local/bin` ready. Codex at `/opt/homebrew/bin` is **0.162.1** and is
  refused by the exact-version gate (see the review), so Codex can't start
  tasks here until the user decides.

## User checks (pending)

- The composer's agent menu and Send with each agent.
- New Task: the picker, Return and Run for Codex.
- The problem line: temporarily rename `claude`, then Rescan.
- Install Command Line Tools on a Mac without them.

## Review

One light fresh review of `2164420` found 2 majors. They were repaired on top
of the stack (UI9 and UI4 build on this branch).

1. **The unsupported-Codex message said "update Codex".** This Mac's Codex
   is 0.162.1, newer than the gate's exact 0.160.0 and 0.162.0.
   - **Now:** the runtime probes the refused version and reports it in the
     descriptor's new `problem` field. The text is "Codex 0.162.1 isn’t a
     version Atlas has been checked with (0.160.0 or 0.162.0). A newer Codex
     needs an Atlas update; until then, save a draft to run it as a plain
     terminal." Core's fallback for older runtimes says the same, without the
     version.
   - **Whether to accept 0.162.1 is the user's decision.** Its `--help` still
     lists `--no-daemon` and `[PROMPT]`, the options the terminal contract
     checks.
2. **Agents found in nvm or bun folders could be unrunnable.** Their
   `#!/usr/bin/env node` launchers need a Node that isn't on the runtime's
   PATH. Codex was then misreported, and Claude looked ready but would die.
   - **The runtime** checks the launcher's interpreter against its own PATH,
     which sessions inherit, and reports a plain `problem` when it is
     missing.
   - **The app** starts the runtime with the existing user folders on PATH
     (`RuntimeEnvironment.path`: `.local`, `.cargo`, `.npm-global`, `.volta`
     and `.bun` `bin` folders, the newest nvm Node, Homebrew, `/usr/local`
     and MacPorts). So a found agent's interpreter is found too.

**Notes, also fixed:**
- A stale developer folder (`xcode-select -p` succeeds but has no
  `usr/bin/git`) counts as missing Command Line Tools.
- An unknown stored agent falls back to Claude Code.
- New Task's problem line is hidden while disconnected.
- The checked menu item shows "(not available)".

**After:**
- Rust 304, including the interpreter check.
- Core 222, including the runtime-reason test and the PATH builder.
- `test_runtime.py`.
- The private Debug build succeeds.

**Confirmation:** **PASS**. Its probes ran a real Mac and a Mac whose only Node is nvm's, with and without the folder on PATH. Two notes were applied afterwards:
- Atlas's original PATH folders keep precedence;
- `env VAR=1` launchers are read correctly.

**Integrated:** merge `MERGE_UI_STACK`.
