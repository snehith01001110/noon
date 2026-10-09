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
- **Phase:** fresh-session **review** of the G13B-R13 repair. Tag `[model:claude-opus-5-5] [effort:high+]`.
- **Read first:** guide handoffs "G13-B R13 implementation handoff", "G13-B R10–R12 fresh-session review handoff", "G13-B R10–R12 implementation handoff".
- **Next action:** review the R13 change committed on branch `g13b-r13` (`git show g13b-r13`; `Runtime/src/merge.rs` `recover`: the `requested` short-circuit and lock lifetime; three new fixtures in `scripts/test_integration.py`; PROTOCOL/ARCHITECTURE wording). Use the review procedure. Before-runtimes: `build/G13BR10R12ReviewEvidence/reviewed-runtime` (`afead74`, SHA-256 `5315c83a…62cf8f7`) and `build/G13BR5R9ReviewEvidence/reviewed-runtime` (`7e7ce7b`, `342a24ca…8d51d60`). Archive manifest: `build/G13BR13Evidence/archives.json`. Evidence directory: `build/G13BR13ReviewEvidence/`.
- **Fresh session:** the chat that implemented R13 (October 8) cannot review it. Any other chat can.
- **If the review passes:** update Current (procedure below), then record it in the guide and here.
- **If it finds defects:** record them as G13B-R14… in the guide; the next phase becomes their implementation (any Opus 5.5 / High+ chat), followed by another fresh review.

## Queue

1. Review R13 (Now).
2. Update Current after a passing review.
3. G13-B remaining acceptance not yet run: native GUI and quit-dialog acceptance, 300-second real-time deadline, spoken VoiceOver. Native GUI work uses isolated bundles and data only.
4. Then the next eligible task from the guide's status table (G10-E4–E7, G10-G, or remaining G12 items); confirm the choice with the user if more than one is eligible.

## Waiting on the user

- **Merging `g13b-r13` into `main`:** the R13 work is committed on branch `g13b-r13` (not pushed). Merge or push only when the user says so; a passing review is the natural point to ask.
- **Open G13-B decisions:** (a) make `hook_timeout`/`output_capture_failed` crash-durable; (b) accept the 5 s bounded recovery lock; (c) a clearer message for a dangling `atlas-operation.lock` symlink (reported as `repository_missing`; nothing merged).

## Standing rules

These come from AGENTS.md, the guide and the user's earlier instructions:

- Never merge in a real user repository, stop or interrupt a user session, or relaunch the production app; launching or relaunching needs the user's explicit request.
- Don't update `build/Current` until the phase's fresh-session review passes.
- Disposable repositories and private runtime data only. Build any binary you test in a clean `CARGO_TARGET_DIR` in the session scratchpad. Never reuse a target directory across mutated source copies.
- Verify archives against the manifest's SHA-256 before using them (`run_verify.py` does this).
- Record checks actually run, failures included, and checks not run. Never record an unknown model or effort as verified.
- Commit finished phases on a task branch (for example `g13b-r13`) when the user asks to commit. Never push, or merge into `main`, without the user's instruction.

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
