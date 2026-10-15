# UI22–UI23 — agents on the map

October 14. Two reports from the user's own test run, with a Codex task and
then a Claude Code task on the Atlas repository.

## UI22 — one card per agent (`e01d939`)

**Report:** two agents showed as one card with a "2 agents" menu.

**Cause:** cards were grouped by anchor (SM09's recorded limit). Tasks without
selected systems all anchor to the project, so they shared one card.

**Change:** `WorkspaceCanvasView.agentCards` makes one card per session. The
card ID is `project|zero-padded createdAt|session`, so cards at one anchor
stack oldest first, and a new task never moves the cards already at that
anchor. The menu is gone; clicking a card opens that task.

**Review:** light fresh review, PASS. Its notes:
- a new card at a higher anchor still pushes lower cards down;
- several cards can push past the project into the next project's rows.
Both are in the acceptance checklist.

## UI23 — reads made with shell commands, and a highlight

**Report:** the map showed nothing while either agent read code.

**Cause:** the runtime recorded every tool call:
- Codex: 11 `Bash` calls and one `apply_patch`;
- Claude: 5 `Bash` calls.

Neither produced a single read event. The map only counted Claude's
Read/Edit/Grep/Glob tools, and both agents read code with `cat -n` and
`sed -n` through Bash. Codex reported no files at all, by contract.

**User decision:** recognize shell reads for both providers, and highlight the
system being read.

**Runtime:**
- **`shell_reads.rs`:** a bounded parser for literal commands.
  - Reads: `cat`, `nl`, `head`, `tail`, `sed` (refused with `-i`), `awk`.
    Searches: `grep`, `rg` (refused with `--files`).
  - Variables, globs, `~` and `..` are never files. Command substitution,
    subshells, process substitution and here-documents give nothing.
  - A relative path counts only while the directory is known, because a
    hook may report the directory from before or after the command.
  - Commands up to 16 KiB, at most 64 files, and only regular workspace files
    with no symlinks (the existing `file_identity`).
- **Claude (`provider.rs`):** after a successful Bash `PostToolUse`, the hook
  sends `ShellRead`/`ShellSearch` packets. The observer reports them as
  `read`/`search` and skips duplicate tracking and the state reducer.
- **Codex (`codex.rs`):**
  - `tool_input.command` is read as an optional field: any other form or size
    is skipped, never "unreadable".
  - Packets gain an optional `file`, and `SHELL_EVENTS` is separate from the
    registered hook events.
  - Activity validation accepts Codex `read`/`search`, never `edit`.
  - Upstream source at `rust-v0.162.1` confirms that `tool_input` is
    `{"command": <string>}`. A command's own `workdir` is not in the payload,
    so its relative paths resolve from the task's folder (documented).
- **A send fix found by the burst test:**
  - **The problem:** macOS refuses a datagram with `ENOBUFS` when the
    observer's 4 KiB buffer is full, and Claude's sender stopped at the first
    refusal. That also affected the existing PostToolBatch path, which sends
    up to 256 packets.
  - **The fix:** `provider::send_by` waits 1 ms and retries within the same
    100 ms budget. Both senders use it.

**App:**
- **Core:**
  - `ArchitectureTouch` per observed read, search or edit;
  - `ArchitectureNodeBadge.lastTouch`, the newest per drawn system;
  - Codex `read`/`search` are valid;
  - the card summary and timeline titles name the provider.
- **`ArchitectureCardView`:** when `lastTouch` grows, an accent ring fades in
  and out over about 2 s. It is event-driven, with no timer or idle redraw,
  and history never lights up on first display. Activity is polled every
  500 ms.
- **Docs:**
  - the provider contract (rules and limits);
  - the user guide's privacy paragraph (the command is never sent or stored);
  - `MAP_GUIDE.md`, "Agents on the map";
  - the acceptance checklist.

## Checks

- Rust: 347 + 1 pass; Clippy clean; fmt (`build/UI23/rust.log`,
  `clippy.log`). New tests:
  - parser forms, refusals and directory rules;
  - workspace-only files, deduplication and bounds;
  - Codex payload forms, packet validity, and the observer with no state change;
  - Claude: 1 + 64 packets through the real sender and observer, drained every
    10 ms. Before `send_by`, this failed with os error 55.
- Core: 235 pass. The two tests that encoded the old "Codex has no files" rule
  now say Codex never claims an edit, and a new overlay test covers
  `lastTouch`.
- Private Debug build succeeds, with no warnings from Atlas's code
  (`build/UI23/app-build.log`).
- **End-to-end probe:** the built `atlas-runtime claude-event` and
  `codex-event` were run on the five commands from the user's Claude session,
  in its real workspace. The three `cat`/`sed` commands give 4, 3 and 2 files;
  the two listings give none. Script:
  `scratchpad/probe/probe.py` (session scratchpad, not kept).
- **Live runtime suites** (a fake provider runs the real hook binary through
  the runtime's supervisor, database and `activity.read`):
  - **Codex** (`test_codex_activity.py`): 15 pass, plus the archive skip. The
    privacy test, renamed `..._shell_reads_only_...`, now requires:
    - the read of README.md, and 20 files from one command;
    - nothing from an opaque command, a failed command or `apply_patch`
      paths;
    - no command text stored.
  - **Claude** (`test_runtime.py`): the activity test adds a `sed`/`rg`
    command in the task's folder (README.md, new.txt; the symlink and the
    outside file refused) and a failed command (nothing). The existing
    no-`cwd` case still names nothing. The full suite passes, 57 of 57
    (`build/UI23/runtime-suite.log`).
  - **Repository identity:** 16 pass, plus 1 skip (`build/UI23/identity.log`).
- **Real Codex** (`check_codex_hooks_installed.py`, installed 0.162.1, with a
  stand-in model on 127.0.0.1 and a private `CODEX_HOME`): the model now asks
  for `echo atlas-hooks-check; cat README.md`. All 10 checks pass:
  - the `ShellRead` of README.md reaches the socket after the tool's return;
  - the runtime stores `read` README.md before "review".

## Not done

- **Visual acceptance:** user-owned; see the checklist.
- **A real Claude Code binary:** no Claude Code run uses the new read path.
  Claude has no stand-in-model harness, so its hook payload (`tool_input.command`,
  `cwd`) is exercised through the fake provider only.
- **Changed directories:** a Codex command with its own `workdir` in a
  subfolder can resolve a relative path from the wrong folder. That needs a
  same-named regular file at the task's root to misattribute.
- **Edits through shell commands** (`sed -i`, redirects) are not reported. Git
  status still shows changed files.

Model: Claude Opus 5.5 (session metadata); effort not reported. No model tag
applies to UI tickets.
