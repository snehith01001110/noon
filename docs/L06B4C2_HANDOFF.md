# L06.B4.C2 — explicit native workspace recovery

Implementation entry contract: repaired C1 freeze910d450 has passed fresh independent final review and was locally integrated c389c87; Current runtime45e verified without launch, previous A05 preserved. Standing user-declared GPT-6.1 Sol / High override applies to implementation and fresh review; parent observed setup remains unknown. Parent owns all implementation. Reviewers do not edit shipping source or drive the GUI concurrently.

## Observable behavior

Inactive, nonarchived session histories offer **Inspect workspace** beside Recent observations. An explicit click opens a compact advisory popover and sends one inspection. Startup, selection, project focus and regular snapshots send no recovery requests. Terminal history, Changes, draft state and normal session controls retain their existing behavior.

Show the captured session title, original path and branch, observed status/message and Refresh. The known diagnostic and separately negotiated capability can offer exactly one action:

- Legacy `owner_missing` and unowned: **Adopt workspace**.
- Owned `worktree_binding_missing`, or materialized `creation_unfinished`/`baseline_unpersisted`: **Reconcile workspace**.
- Incomplete `materialization_incomplete`: **Record incomplete workspace**.
- Retained, preparing, unknown, conflicting or unavailable evidence: refresh only.

Each action opens a separate confirmation for that exact history/path/branch. Explain the metadata action, preservation of files/history, and that no provider starts and no files are removed. Cancel sends no mutation. A cached inspection is advisory; the runtime validates current evidence again. No cleanup controls or deletion authority belong to this task.

## State and transport boundaries

AtlasStore owns one WorkspaceRecoveryModel and forwards its published changes. Connect it only after the existing client handshake succeeds; update membership/identity from real snapshots; invalidate on disconnect/shutdown. Do not change runtime ownership or stop sessions when navigating.

Bind entries, pending results and confirmations to connection epoch, operation token and session fingerprint: id/projectID/workspace/branch/baseCommit/inactive state/nonarchived membership. Selection changes cancel pending confirmation and cannot transfer a response or mutation to another session. Identity/lifecycle/membership/client changes invalidate prior reports and results. Keep at most two loader operations and sixteen cached entries; never evict in-flight admission to start another request. The C1 client separately retains actual wire reservations after local timeout until a real response or bridge closure.

Invalidate the advisory report before every mutation attempt, including failure or uncertain timeout. Never infer authority from human error text, replay, retry or guess an outcome. A valid completed action may perform its paired read-only refresh. After an uncertain result require a later explicit Refresh; same-session admission may still be refused while the actual wire reply is pending. Keep that local message visible without terminating the bridge or disabling unrelated input/Stop.

## Verification and review

Permanent compiled app/model fixtures use independently controlled delayed responders and cover capability/action combinations, unsupported/active/archived no-send behavior, canceled/stale confirmations, selection/identity/membership/client changes, bounded cache/capacity, old late results, report invalidation on all mutation outcomes, shutdown and uncertain outcome. Use a real C1-controlled bridge where needed to prove retained wire admission and unrelated input/Stop continuity. Add the meaningful fixture runner to scripts/verify.sh.

Native acceptance uses private app data and disposable original archived paths. Exercise retained history, ownerless legacy, materialized unfinished creation, partial/missing checkout; inspection, actual confirmation/cancel, success/refusal/repeat/relaunch. Record exact DB/output/baseline/files/Git/lock identity preservation and absence of automatic requests/provider launches/removal. Include existing terminal/Changes/draft/project focus/layout behavior and explicit stale confirmation handling.

Freeze source, build/sign private and default staging bundles, run full and actual signed-runtime gates with every archive verified, and obtain a fresh independent review of source and behavior before local integration/Current promotion. Preserve first failures with original attribution. Never launch Current or production, push/publish, or modify another checkout. L07 cleanup and final human/provider/performance/Release acceptance remain separate.
