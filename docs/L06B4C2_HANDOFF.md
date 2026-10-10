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

## Initial implementation checkpoint

App-owned WorkspaceRecoveryModel binds inspection/report/confirmation to exact session fingerprint, connection epoch and operation token; preserves two admitted loaders until completion even after navigation/disconnect, caches at most16 completed histories, and clears advisory reports before every mutation attempt. AtlasStore connects only after handshake, reconciles real snapshots/selection, forwards changes and invalidates on disconnect/shutdown. SessionInspector adds inactive/nonarchived explicit inspection, bounded scrolling advisory popover and separate exact-history confirmation; no runtime/recovery/cleanup semantics changed. Xcode source membership includes the new model.

Twelve compiled behavioral fixture groups PASS: capability/action matrix16, unsupported/active/archived/missing no-send, canceled/stale confirmation, failure/success paired refresh, delayed navigation/two-loader/same-session bounds, identity/lifecycle/membership, client replacement/shutdown,40-history cache16, canceled replies, held old-baseline results, mismatched typed reports/outcomes, and actual controlled-process bridge deadlines/retained wire bounds/same PID input+Stop/later refresh. First fixture compilation errors and bridge hello protocol-key typo are retained in build/L06B4C2Evidence/model-first.log/model-bridge.log; repaired fixture preserves all assertions and successful logs. No candidate/native/full/independent acceptance yet; Current remains reviewed C1/runtime45e. Next immutable-source private signed build, native original-path recovery controls, full/signed gates and fresh independent review.

## Frozen candidate under verification

`0a15e0e42addf110fb19a637dbebddf539e062bb`,335 shipping inputs, canonical `1b67bb0d7c32e1ecf180b5e1a7eb63fe8cb7c4f9ec0845349224b57d3e6d1ee6`; immutable build/L06B4C2Evidence/source. Private and never-launched default staging signed runtime `294be4c1bfe9568fd5ba282ecf000c0138118df6abb54df89604a130abfa2711`; all4 source/signature proofs in build.json/staging-proof.json. Private GUI19491/runtime19541 uses six original archivedB3 disposable histories; explicit native gates ongoing. Full1135 parent80665 and independent61079, actualsigned338 parent87049 active. Fresh reviewer /root/l06b4c2_review no inherited conversation, own targets and temp root. Own model12/extra3/actual model+signed six-case controls and27 preservation assertions PASS; final gate pending.

Corrected actualsigned Core103 parent/own with all20 archives/no required skips PASS. First standalone Core omission runs retain NOT_ACCEPTED receipts. First Xcode invocation had wrong absolute TMPDIR/derived paths before compilation; raw log was inadvertently overwritten, console excerpt and honest receipt retained. No source change. First native audit expectations omitted ISO timestamp/normal lease payloads; original snapshots/failures retained and corrected audit PASS. Original first-adoption pre-lock inode inventory unavailable; do not backfill it. Capture remaining actions and perform equivalent original-path adoption control after private GUI closure/restart with before/after lock identity evidence. Owned reconciliation lock identities and protected state PASS after correcting audit metadata key names, first expectation receipt retained. Current remains accepted C1/45e; no C2 acceptance, integration or promotion.
