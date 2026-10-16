# Codex map activity repair — October 16

Result: a supported Codex with moderately slow metadata startup retains its activity
hooks, and a cached managed terminal fallback is checked again at task submission.
The map can then use its existing working pulse and observed-file movement.

## Diagnosis and scope

Read-only session metadata showed the two running Codex tasks had integration
`codex_terminal` and no `agent_state`. No prompt, transcript, output or credential
was inspected. The installed Codex 0.162.1 supports hooks. Both a private copy of
the running app runtime and the current runtime detect hooks once warm. Historical
startup timing is unknown; a reproduced discovery failure is the three probes'
450 ms combined budget. A fixture with three successful 200 ms probes falls back
to terminal-only before the repair (`build/CodexMapActivity/failing-before.log`).
The app caches that result at connection until Rescan.

The observation check now has a shared two-second deadline, retaining the output
limit and owned-process-group cleanup. Composer and saved-draft managed fallback
launches refresh discovery before choosing hooks. The selected integration is frozen
per pending launch ID through local timeouts, then cleared on a confirmed result;
a retry cannot change a launch already admitted by the runtime. Changed explicit
observation-off/custom intent is rejected instead of silently reusing hooks, with
the pending selection retained. Explicit observation-off/custom
launches stay unobserved. No hook definitions, trust records, permissions, session
identities or running processes are changed. Existing terminal-only tasks cannot
acquire hooks while running; the updated build's new tasks use this repair.

Model: standing campaign GPT-6.1 Sol / High override applies to this R3 provider
repair; parent model/effort are unverified by current session metadata. Required
review uses a fresh GPT-6.1 Sol / High subagent with no inherited conversation.
This is provider admission/launch work, not a new SM map implementation ticket.

## Verification

Commands run in this worktree; logs under `build/CodexMapActivity/`:

| Command | Result / log |
| --- | --- |
| `cargo build --locked --manifest-path Runtime/Cargo.toml` | Exit 0; `runtime-build.log` |
| `cargo test --locked --manifest-path Runtime/Cargo.toml codex::tests` | Exit 0; 21 pass; `rust-tests.log` |
| `python3 -m unittest discover -s scripts -p test_codex_activity.py` | Exit 0; 16 pass, one prior-runtime archive check skipped (archive not supplied); `codex-tests.log` |
| `python3 scripts/check_codex_hooks_installed.py` | Exit 0; actual Codex 0.162.1, private CODEX_HOME, local stand-in model: trust persists, every hook arrives, ready/working/tool/read/review journal sequence passes; `installed-codex.log` |
| `swift test --package-path Core --filter 'supportedAgentsGetTheirLaunchModes|ArchitectureOverlayTests|ActivityTests|SessionActivityPresentation'` | Exit 0; 29 pass; `core-tests.log` |
| `swift test --package-path Core --filter 'aSlowLaunch|launchesReject'` | Exit 0; three slow/duplicate launch transport checks pass; `launch-transport-tests.log` |
| `swift test --package-path Core --filter 'pendingLaunchKeeps|supportedAgentsGetTheirLaunchModes|aSlowLaunch|launchesReject'` | Exit 0; five pass including observation-off and pending launch retries; `launch-repair-tests.log` |
| `cargo clippy --locked --manifest-path Runtime/Cargo.toml --all-targets -- -D warnings` | Exit 0; `clippy.log` |
| `cargo fmt --manifest-path Runtime/Cargo.toml -- --check` | Exit 0; `fmt.log` |
| Private Debug `xcodebuild` | Exit 0, including the final Swift retry repair; deep/strict/all-architectures codesign exit 0; `app-build.log`, `codesign.log` |

The first Rust run retained an old assertion that a hanging probe took less than
two seconds; it failed at the new two-second deadline. Its assertion now allows
one second scheduling tolerance, while the logical shared-budget test checks the
exact deadline across every stage. The rerun above passes. The new black-box
regression covers discovery and start plus working → finished → working turns.
Existing Codex fixtures cover trust, approvals, owner/turn isolation, late callbacks,
terminal fallback, restart and live PTY continuity. No new persistence schema.

Initial fresh review found one P2: an observation-off retry could silently reuse
frozen hooks. Repaired by retaining requested/selected modes together and rejecting
changed intent with a `pending` failure (which preserves the frozen attempt).
`AgentLaunchAttempt` has a regression for observation-off, provider changes,
automatic upgrades and attempts to add hooks to an admitted terminal launch.
Fresh independent source review and targeted repair re-review **PASS** at
`38bd112`, with original finding preserved in `build/CodexMapActivity/review.md`.
Final build/signature checks pass. Integrated into local main by fast-forward;
documentation-only completion updates reuse these source/artifact checks.
User visual acceptance of the pulse and token movement remains
pending. No app launch, GUI automation, paid provider task, production interruption,
push or publication. Release candidate needs rebuilding for the changed runtime.
