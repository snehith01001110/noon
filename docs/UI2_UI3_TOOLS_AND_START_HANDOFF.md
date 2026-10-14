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
  at `~/.local/bin`, Codex at `/opt/homebrew/bin`.

## User checks (pending)

- The composer's agent menu and Send with each agent.
- New Task: the picker, Return and Run for Codex.
- The problem line: temporarily rename `claude`, then Rescan.
- Install Command Line Tools on a Mac without them.

## Review

REVIEW_PENDING
