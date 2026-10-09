# ISO integration

Atlas maintains ISO in `Runtime/vendor/iso-code`, originating from ISO0.1.1 commit `81c632cdd888ba69d8343e9a6ae7d07e7fc6d87c` plus historical local/Atlas safety fixes. This in-repository library is the supported source of truth; licenses and historical patches are preserved. The campaign does not inspect or change a separate ISO checkout. [ISO lifecycle contract](ISO_LIFECYCLE_CONTRACT.md) records actual ownership gaps, required boundaries and implementation/acceptance slices; it does not claim those fixes are already implemented.

## Active integration

Only workspace creation is exposed by Atlas. Its wrapper:

1. Discovers Git's root and common directory, including linked worktrees.
2. Acquires a repository-wide Atlas operation lock before constructing ISO.
3. Uses explicit `<git-common-dir>/atlas-iso` state, ignoring unrelated ISO home overrides.
4. Checks state before any reconciliation and persists Atlas's launch intent first.
5. Creates a unique UUID branch/path and atomically locks the checkout through Git.
6. Disables ecosystem hooks, port allocation, attach, deletion, and GC.
7. Runs preparation in a separate process with a 45-second deadline and preserves files on failure/cancellation.

Atlas's vendored patches remove recursive path deletion after failed `git worktree add`, propagate Creating/Active persistence errors, stop list from falling back to raw Git on unreadable state, preserve corrupt JSON unchanged, and fsync the containing directory after atomic state rename. The G13-B follow-up also preserves permanent lock I/O errors, retrying only actual contention so recovery cannot stall on an unwritable operation-lock file. Atlas takes `atlas-operation.lock` with `acquire_existing`, which never creates a missing repository directory (G13B-R10). Tests cover the retained corruption contract and actual Atlas failure paths.

## Outstanding maintained-library hardening

The earlier review found additional defects in ISO's GC dry-run behavior, stale/active ownership bookkeeping, process-global setup environment, setup descendant timeouts, teardown loading, port availability, and forced locked deletion. Those general-purpose APIs have **not** been declared fixed. They are unreachable through Atlas's protocol. Do not expose them by simply adding RPC methods; first fix and test their contracts.

Atlas workspaces stay locked and are not automatically garbage-collected, including completed sessions. A future explicit cleanup action needs fresh Git identity/dirty/merge checks, a live-session ownership check, and a separately reviewed deletion contract. Neither a stale PID nor a session's age is sufficient deletion authority.

The existing ISO suite is retained in the vendor directory, including four opt-in stress tests. Atlas adds black-box regression coverage with temporary repositories. Passing these tests establishes the restricted integration's behavior; it is not a claim that every ISO feature is production-ready.

Priority A12 is reproduced in the current restricted creation path: a replacement repository at the same canonical path can accept a launch under the original Project ID. L06.B1 must establish persistent registered filesystem identity and compatibility rather than assuming path equality proves ownership. Current creation-only behavior remains accurately described above; this gap is not waived by restricting general cleanup APIs.
