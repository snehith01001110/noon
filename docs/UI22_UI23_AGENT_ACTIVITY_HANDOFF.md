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
  and out over about 2 s. It is event-driven, with no timer or idle redraw.
  Activity is polled every 500 ms.
  - Touches are live only: recorded by the runtime within 5 s
    (`ArchitectureTouch.isLive`).
  - History paged in at launch, after a reset or after a hidden window, and
    a finished task's reads when it is selected, never light up.
  - A card appearing never lights up for what it already had.
- **The agent card:** it shows the file summary once a read, search or edit
  is observed, and the latest tool before then.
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

## Review

**Round 1 of `f086297`: FAIL, with 2 majors.**
- **M1, short-circuited commands:** in `false && cat a` or `true || cat a`,
  `a` was credited though `cat` never ran. Codex's `tool_response` for a
  command is plain output, so it never reports failure.
- **M2, history lit up:** selecting a finished task, or the launch replay
  (128 events every 500 ms), raised `lastTouch` for old reads.

**Repairs:**
- **M1:** `paths` follows control flow, so a file counts only when its
  command certainly ran. That means nothing after `||`, `exit` or `exec`. After
  `&&`, or `;` under `set -e`, a command counts only when everything before it
  certainly succeeded. Atlas knows that only for a `cd` into an existing
  directory, `true`, `:`, `echo`, `pwd`, and `cat`/`nl`/`head`/`tail` of
  existing files.
- **M2:** touches are live only, within 5 s of the runtime's timestamp.

**Minor notes, applied:**
- any `cd`, `pushd` or `popd` word makes the directory unknown, for example
  `then cd sub`;
- the Codex hook sends its event before reading the command;
- BSD `sed -I` is refused;
- the agent card shows the latest tool until a file is observed.

**Tests:** the parser gains the reviewer's inputs and a control-flow test.
Core gains `onlyRecentObservationsAreLive` and the card-summary check. The
Codex live test gains `false &&`, `true ||` and `rg -q … &&` (only the search
counts). The rerun, with logs in `build/UI23/r1/`, passes:
- Rust 348 + 1, with Clippy and fmt clean;
- Core 236;
- the Codex live suite 15, plus the archive skip;
- the runtime suite 57;
- the real Codex check, 10 of 10;
- the Debug build, with no warnings from Atlas's code.

**Round 2 (confirmation of `14a9f5a`): FAIL.** M2 was confirmed resolved,
with no other regressions. Three ways remained for a counted read to follow a
command that may not have run:
- a line break after `&&`, `||` or `|` lost the operator (`false &&⏎cat a`);
- commands inside `if`/loops/`{ …; }` counted as top-level sequences, so
  both branches of an if/else were counted;
- the success list ignored options and redirections: `head -n -5 a && cat b`
  and `cat -A a && cat b` fail on macOS, and so does `true > /missing/x && cat a`.

The minor notes covered:
- a backgrounded `cd`, and `eval`/`source`;
- stats outside the workspace;
- `:` missing from the contract's list.

**Repairs:**
- **The tokenizer:** a line break with an empty command continues the list,
  and an empty command before `;`, `&`, `&&`, `||` or `|` makes the whole
  command name nothing (the shell reports a syntax error). Commands record a
  redirection and `&`.
- **`paths`:** counting stops at the first compound command, or `exit`,
  `exec`, `eval`, `source` or `.`. Certain success needs a whole pipeline in
  this shell with no redirection. `cat`/`nl`/`head`/`tail` options must be
  BSD-valid (`plain_read`), `set` options must be valid (`valid_set`), and
  `pwd` takes no arguments. `kind` is never asked about paths outside the
  workspace, nor about operands of commands that don't run.
- **Checked on this Mac:**
  - bash: each accepted form exits 0, and `head -n -5` and `cat -A` exit 1;
  - zsh: an unmatched glob fails only its own command, and a line break
    after `&&` continues the list.
- **Rerun** (`build/UI23/r2/`, Rust and docs only, so Core and the app build
  from round 1 still apply): Rust 351 + 1, with Clippy and fmt clean; the
  Codex live suite 15, plus the skip; the runtime suite 57; the real Codex
  check, 10 of 10.

**Round 3 (confirmation of `3cd9058`): FAIL.** Round 2's line-break and
compound-command findings were confirmed resolved. Two majors remained:
- **A regression:** `plain_read` accepted any command name when there were no
  options, so `rg foo a.rs && sed -n 1,50p b.rs` credited `b.rs`.
- **Late options:** an option after a file (`head a -n 5`) fails on macOS.

The minor notes covered zsh `=word` and unmatched globs, `ERR_EXIT` and
`repeat`, `head -n 0`, and a line continuation that made an empty word.

**Repairs:**
- **`plain_read`:** it now checks the command name first, takes options only
  before the first file, and refuses a `head` count of 0.
- **`Word`:** it gains the flags `equals`, `glob` and `variable`.
- **zsh and `set -u`:** an unquoted `=word` stops the count. A glob stops it
  at any command but a known reader, and makes a reader count nothing, since
  in zsh it may not run at all. Under `set -u`, a variable stops it.
  `ERR_EXIT` is matched in any spelling; `setopt` counts as possibly
  `ERR_EXIT` and `nounset`, and `repeat` is a loop.
- **Line continuations:** a continuation never starts a word.
- **A new differential test,** `claims_match_what_bash_and_zsh_actually_ran`:
  - it builds 300 seeded chains of 2 to 5 parts, from 28 kinds of part and
    7 joiners;
  - it runs each in `bash --norc -x` and `zsh -f -x`;
  - it requires every credited file to appear in both traces.
- **What the test found and checked:**
  - on its first run, it found the zsh rule that an unmatched glob at a
    builtin stops the whole string;
  - with the reader-name check or the glob skip removed, it fails;
  - with the line-continuation rule removed, it passes, because the
    empty-command check then counts nothing.
- **Rerun** (`build/UI23/r3/`, Rust and docs only): Rust 355 + 1, with Clippy
  and fmt clean; the Codex live suite 15, plus the skip; the runtime suite 57;
  the real Codex check, 10 of 10.

**Round 4 (confirmation of `7ef4c44`): PASS**, with no blockers or majors.
- **Round 3, confirmed fixed:** the reviewer checked each finding with
  PATH shims that log the directory and arguments of every reader that
  actually starts.
- **Its own differential test:** 96 kinds of part and 10 joiners, including
  `cd`, redirections, assignments, `set` and subfolders. 1,600 chains made
  1,275 claims, with no false claim.
- **Its minor notes,** left for a follow-up (in the contract's "Known gaps"):
  1. a `cd` inside a list sent to the background with `&` is followed under
     bash, though bash runs the list in a subshell;
  2. a reader whose redirection fails never runs, but is credited. Under
     `set -u`, a variable in a redirection target isn't seen;
  3. the repository's differential test checks file names through xtrace.
     Logging shims comparing full paths, with `cd` and redirection parts,
     would be stronger.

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
