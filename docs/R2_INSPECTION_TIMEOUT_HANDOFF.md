# R2 inspection timeout containment — October 12, 2026

Result: a slow repository inspection fails locally without closing the shared
runtime and stopping its sessions. Indexing/map implementation is owned by the
user's other agent; this change touches only bridge admission/deadlines and their
regressions. The October 12 release-readiness request resumes R1–R5 independently
of the pending systems-map review. No indexing implementation is included.

Model: standing user-declared GPT-6.1 Sol / High campaign override applies.
Parent exact selection/effort remain unverified. Fresh source review will use a
no-history GPT-6.1 Sol / High subagent under AGENTS.md's explicit review authority.

## Contract and source

The seven inspection methods listed in PROTOCOL.md retain their wire reservations
until a response arrives, including after the caller's deadline. Exact duplicate
method/parameters and more than two outstanding inspections are refused. Sorted
JSON object keys prevent insertion order from bypassing duplicate detection;
expired reservations count toward the existing 32-request global cap. Replies
release admission even when their continuation has expired. Terminal controls,
actual runtime exit detection and fatal control/handshake behavior are preserved.
There is no mutation retry, deadline increase, or indexing/source-schema change.

## Verification

Evidence is under the main checkout's `build/ReleaseReadiness-*.log`.
Commands below run from `build/ReleaseReadinessWorktree`.

- Before repair: restored the original RuntimeClient from `9e35fdd`, then ran
  `ATLAS_RUNTIME=/Users/nayak/Documents/atlas/Runtime/target/debug/atlas-runtime
  swift test --package-path Core --filter inspectionTimeoutPreservesTwoLiveSessions`.
  Exit 1: the first delayed inspection disconnects the runtime; the second read
  and snapshot cannot proceed. `ReleaseReadiness-core-before.log` retains this.
  Repaired source was restored in a finally block before the final checks.
- Affected transport checks: `ATLAS_RUNTIME=... swift test --package-path Core
  --filter 'delayedInspection|timedOutInspections|inspectionRejects|actualExitStill|inspectionTimeoutPreservesTwoLiveSessions|workspaceInspectionTimeout|delayedActivity|unresponsiveRuntime|workspaceAdmission'`.
  Exit 0; eight tests, including seven parameterized inspection-method cases.
  `ReleaseReadiness-core-transport-final.log`.
- Full affected package/build: `ATLAS_RUNTIME=/Users/nayak/Documents/atlas/Runtime/target/debug/atlas-runtime
  ATLAS_PREVIOUS_MERGE_FIX_RUNTIME=/Users/nayak/Documents/atlas/build/G13BFixEvidence/before-runtime
  swift test --package-path Core`. Exit 0; 129 tests, no skips.
  `ReleaseReadiness-core-full.log`.
- Archive SHA256 matches the recorded R5 archive:
  `7d177d20794becb4506777287390ada358c6ec167b89ad6afe7fe10d59ae6921`.
  Reused runtime SHA256:
  `dc63cbf34332c5728a98edc53bd85ada3b0ea5570c7c532044eb51d7a61b72bb`.
  Rust source is unchanged by this repair; no new Rust build/regression is implied.
- The live bridge test starts two real Shell PTYs with ISO workspaces in private
  repositories/data. A proxy delays actual graph/change replies. Both terminals
  accept input after bridge timeouts; late replies permit a new inspection;
  stopping one keeps the other interactive. Real runtime shutdown disconnects
  the bridge. Restart preserves workspace/branch/base/creation identity and output,
  leaves sessions stopped and the source README/HEAD content intact.
- Initial verification failures are retained: test-macro compilation errors
  (`core-targeted.log`), expected-disconnect teardown handling
  (`core-targeted-repaired.log`) and a fixture retry before a late wire reply had
  arrived (`core-live.log`). These were test-fixture defects; final checks include
  explicit late-response synchronization and expected disconnected teardown.

## Remaining gates

Fresh source review and local integration are pending at this freeze. Native app
build/signature, full final-candidate backend/migration gate, authenticated
Claude/Codex/UI acceptance, notarization and install/upgrade remain pending.
Core compilation/tests verify the affected library; no new app artifact is claimed.
Only about 282 MiB of disk space remained after the Core build; a new native/Release
build needs disk headroom. No unrelated build caches or other-agent artifacts were
deleted. The cause of original slow real-provider launches and Git/map commands
remains unresolved; containing their bridge timeout consequence does not diagnose
those causes. No app/provider was launched, no user session stopped, and no push
or publication occurred. All shell processes/data here are disposable test fixtures.
