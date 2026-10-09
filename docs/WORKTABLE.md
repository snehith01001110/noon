# Atlas worktable

The single place that says what we are working on. A new chat reads this and continues without the user pasting instructions. The [execution guide](GRAPH_WORKSPACE_IMPLEMENTATION.md) remains the record of tasks, handoffs and evidence; this page only points into it.

## How to resume

When the user says "keep working", "continue", "next" or similar:

1. Read [AGENTS.md](../AGENTS.md), then **Now** below and the handoff it names in the guide.
2. Run the AGENTS.md model check for the phase in **Now**. Model comes from session metadata. If effort is not stated in this chat, ask once in one line ("Which effort: High, Extra High, Max?"); a one-word answer is the declaration. A mismatch still gets the full warning.
3. Check **Fresh session** in **Now**. A new chat is fresh for any review whose work it did not do itself in this same chat. If this chat did the work being reviewed, say so and stop at that phase.
4. Do the next action using the matching procedure below. Stop only when something in **Waiting on the user** blocks the next action, or a decision belongs to the user.
5. Before ending, update this page: **Now**, **Queue**, **Waiting on the user**, and one line in **Log**. Keep it short; details go in the guide's handoff.

## Now

- **Task:** G13-B Explicit manual merge (guide § G13-B; status row G13-B).
- **Phase:** **fresh-session review** of G13B-R15 (low; wording), which also closes the R14 review. Tag `[model:claude-opus-5-5] [effort:high+]`.
- **State:** R15 implementation is committed on branch `g13b-r15` (from `g13b-r14`, not merged, not pushed). It passed an 836-check gate (exit 0) and built as signed `dev.thenoonlight.atlas.g13br15` (not launched), with 26/26 embedded merge fixtures. Evidence: `build/G13BR15Evidence/`; guide § "G13-B R15 implementation handoff".
- **Next action:** in a fresh chat, run the **Review** procedure on `g13b-r15` against `a6fa5a8`. Check the wording against Git's `merge --abort`/`reset --merge` behavior for unstaged, staged and untracked changes. Put evidence in `build/G13BR15ReviewEvidence/`.
- **Fresh session:** the October 9 chats that did the R14 review and the R15 implementation (both the paused one and the one that finished it) **cannot** review R15. Any other new chat can.
- **After R15 passes review:** update Current, merge `g13b-r15` into `main` (it contains `g13b-r14`), record it in the guide and here; then the next eligible task.

## Queue

1. Fresh-session review of R15 (Now); then update Current and merge `g13b-r15` into `main`.
2. Then the next eligible task from the guide's status table (G10-E4–E7, G10-G, or remaining G12 items). If more than one is eligible, pick by the guide's dependency order and say which in the progress update.

## Waiting on the user

- **Spoken VoiceOver** for the merge sheet and outcome needs a person listening (not blocking).
- **Open G13-B decisions** (product choices; not blocking): (a) make `hook_timeout`/`output_capture_failed` crash-durable; (b) accept the 5 s bounded recovery lock (now applies only to `merging` rows); (c) a clearer message for a dangling `atlas-operation.lock` symlink (reported as `repository_missing`; nothing merged).

## Standing rules

These come from AGENTS.md, the guide and the user's earlier instructions:

- **Work without asking for approval** (user instruction, October 9, 2026; see AGENTS.md § Autonomy). Contact the user only when blocked on something only they can provide.

- Never merge in a real user repository, stop or interrupt a user session, or launch or relaunch the production app (`build/Current`, bundle `dev.thenoonlight.atlas`) without the user's explicit request. Isolated test bundles with private data and disposable repositories may be built and launched without asking.
- Don't update `build/Current` until the phase's fresh-session review passes.
- Disposable repositories and private runtime data only. Build any binary you test in a clean `CARGO_TARGET_DIR` in the session scratchpad. Never reuse a target directory across mutated source copies.
- Verify archives against the manifest's SHA-256 before using them (`run_verify.py` does this).
- Record checks actually run, failures included, and checks not run. Never record an unknown model or effort as verified.
- Commit each finished phase on a task branch (for example `g13b-r13`) without asking. After a phase's fresh-session review passes, merge the branch into local `main` (fast-forward when possible) without asking. Never push without the user's instruction.

## Procedures

**Review** (fresh session):
- Read the implementation handoff and `git diff`/`git show` for the change. Look for write-path, crash-consistency and process-ownership bugs, and confirm PROTOCOL.md matches the behavior.
- Check provenance patches where vendored code changed.
- Reproduce every finding in disposable repositories with probes. Show that it fails on the reviewed runtime, and on the previous runtime where relevant.
- Run the unit tests, the merge integration fixtures with verified archives, fmt and strict Clippy.
- Put evidence in `build/<Task><Phase>ReviewEvidence/`. Add a "fresh-session review handoff" to the guide and update the status row.
- Pass only with no open findings, or with findings the user explicitly accepts.

**Implementation:**
- Fix within the task's scope. Add regressions that fail on the reviewed runtime and pass after.
- Run the full gate: `python3 build/<Evidence>/run_verify.py`, a copy of the latest one together with its `archives.json`.
- Do a separate signed Debug build: `xcodebuild … -derivedDataPath build/<Name> PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.<name> build`, then `codesign --verify --deep --strict`. Don't launch it.
- Run the merge fixtures against that build's embedded runtime.
- Write the implementation handoff and update the status row. The next phase is a fresh-session review.

**Update Current** (after a passing review only):
- Build the production identity: `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Current build`, using the default bundle identifier.
- Verify the signature and record the hashes. Don't launch or relaunch it.

## Log

One line per chat, newest last.

- 2026-10-08 — R10–R12 fresh-session review at `afead74`: R10–R12 verified, found R13 (not passed). Same chat then implemented R13: 833-check gate exit 0, signed Debug build `dev.thenoonlight.atlas.g13br13`, 26/26 embedded merge fixtures. Added this worktable and CLAUDE.md. User said to commit: committed on branch `g13b-r13`, not pushed. This chat is not fresh for the R13 review.
- 2026-10-09 — R13 fresh-session review at `7d8d720` (Opus 5.5 / High, match): passed, no findings. 26/26 merge fixtures, 2/2 archive migrations, fmt/Clippy, before/after on `afead74`/`7e7ce7b`, busy-lock probe. Current rebuilt from `7d8d720`, signed, not launched. Evidence `build/G13BR13ReviewEvidence/`. User said to commit to `main` and to stop asking for approval of routine actions: added AGENTS.md § Autonomy and updated the standing rules; committed and fast-forwarded `main` to `g13b-r13`.
- 2026-10-09 — Native acceptance (Opus 5.5 / High): GUI merge, both quit-dialog choices during a running merge and relaunch recovery passed; the real 300 s deadline failed → G13B-R14 (macOS metadata change blocked `reset --merge`). Same chat implemented R14: 835-check gate exit 0, signed build `g13br14`, 26/26 fixtures, GUI deadline now restores. Committed on `g13b-r14`. Not fresh for the R14 review.
- 2026-10-09 — R14 fresh-session review at `a6fa5a8` (Opus 5.5 / High, match): repair verified (regressions fail on `94b19b5`, 121 units, 26/26 merge fixtures with 13 verified archives, fmt/Clippy, Git probes A–D). Found R15 (low: PROTOCOL/detail overstated never-overwrite; staged changes are discarded): not passed. Same chat started R15 on `g13b-r15`; paused at the user's request mid-gate (uncommitted; gate rerun needed). Added `/pause` skill. Not fresh for the R15 review.
- 2026-10-09 — Resumed R15 implementation (Opus 5.5 / High, match). The first gate rerun failed on the known codex timing test under load (passed 5/5 alone, kept); rerun 836 checks, exit 0. Signed `g13br15` build, not launched, 26/26 embedded merge fixtures. Handoff written; committed on `g13b-r15` along with the `/pause` skill. Not fresh for the R15 review.
