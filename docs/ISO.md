# ISO integration

Atlas maintains ISO in `Runtime/vendor/iso-code`, originating from ISO0.1.1 commit `81c632cdd888ba69d8343e9a6ae7d07e7fc6d87c` plus historical local/Atlas safety fixes. This in-repository library is the supported source of truth; licenses and historical patches are preserved. The campaign does not inspect or change a separate ISO checkout. [ISO lifecycle contract](ISO_LIFECYCLE_CONTRACT.md) records ownership boundaries and acceptance slices. The worktable and bounded handoffs identify which implementations have passed independent review.

## Active integration

Atlas exposes restricted workspace creation and independently reviewed runtime recovery methods. General ISO setup, attachment, deletion and garbage collection remain unavailable through the Atlas protocol. The creation wrapper:

1. Discovers Git's root and common directory, including linked worktrees.
2. Acquires a repository-wide Atlas operation lock before constructing ISO.
3. Uses explicit `<git-common-dir>/atlas-iso` state, ignoring unrelated ISO home overrides.
4. Checks state before any reconciliation and persists Atlas's launch intent first.
5. Creates a unique UUID branch/path and atomically locks the checkout through Git.
6. Disables ecosystem hooks, port allocation, attach, deletion, and GC.
7. Runs preparation in a separate process with a 45-second deadline and preserves files on failure/cancellation.

Atlas's vendored patches remove recursive path deletion after failed `git worktree add`, propagate Creating/Active persistence errors, stop list from falling back to raw Git on unreadable state, preserve corrupt JSON unchanged, and fsync the containing directory after atomic state rename. The G13-B follow-up also preserves permanent lock I/O errors, retrying only actual contention so recovery cannot stall on an unwritable operation-lock file. Atlas takes `atlas-operation.lock` with `acquire_existing`, which never creates a missing repository directory (G13B-R10). Tests cover the retained corruption contract and actual Atlas failure paths.

## Reviewed recovery boundaries

L06.B1 closes the reproduced A12 replacement-repository gap with persistent registered filesystem identity and checked lock acquisition. Path equality alone does not prove ownership. L06.B3 adds durable original owner intent and locked-worktree launch validation; future/corrupt or conflicting metadata is retained.

L06.B4.A provides read-only advisory workspace inspection. Independently reviewed B1/B2/B3 recovery slices provide separate explicit already-owned reconciliation, exact legacy owner adoption, and incomplete-creation annotation. They preserve original files/history/baselines, require their own capability and current evidence, and never authorize cleanup. No startup, navigation or polling performs those mutations. C1 transport/DTO freeze910 is independently accepted with parent/independent full1123 and actual signed338 checks. C2 native explicit inspection and separately confirmed metadata actions are independently accepted at freeze0a15/source335 with full1135+1135/signed338/14 and original-path native/refusal/relaunch evidence; navigation still grants no recovery or cleanup authority. See the worktable and L06.B4 handoffs for frozen commits and evidence.

## Outstanding maintained-library hardening

The earlier review found defects in ISO's general GC dry-run behavior, stale/active ownership bookkeeping, setup descendant timeouts, teardown loading, port availability and forced locked deletion. Those general-purpose APIs have **not** been declared safe for Atlas exposure. A04/L06.B2 independently fixes the process-global setup environment race using owned per-call context and explicit child environments; it does not resolve the other setup/attachment concerns. These general APIs remain unreachable through Atlas's protocol. Do not expose them by simply adding RPC methods; first fix and test their contracts.

Atlas workspaces stay locked and are not automatically garbage-collected, including completed sessions. Reviewed R1 cleanup can explicitly remove eligible stopped, clean, merged workspace files under closed-external-writer boundary A. Full-trace cleanup (CL1, request version 2) also removes ignored files, then the task's worktree registration, its exact ISO entry (`forget_cleaned`) and its merged branch; once no Atlas workspace remains, `remove_empty_home` and the runtime remove `atlas-iso` and `atlas-operation.lock` (CL3). Version 1 requests keep the R1 behavior. Neither a stale PID nor a session's age is sufficient deletion authority. See [the cleanup plan](CLEANUP_PLAN.md) and [R1 handoff](R1_CLEANUP_HANDOFF.md); user acceptance remains pending.

The existing ISO suite is retained in the vendor directory, including four opt-in stress tests. Atlas adds black-box regression coverage with temporary repositories. Passing these tests establishes the restricted integration's behavior; it is not a claim that every ISO feature is production-ready.

R1 combines the original advisory preview/no-effect journal with a separately reviewed fixed-manifest removal contract and dedicated exact Locked file-effect scope. It carries original raw file/index/configuration/ref and operation evidence through deletion, durably records Deleting before effects and never retries unresolved effects automatically. The generic Manager.delete path removes .DS_Store before its dirty check and logs some persistence failures rather than stopping; Atlas does not expose that path. Cleanup refuses dirty/untracked/ignored or unverifiable work and revalidates original identity before removal.
