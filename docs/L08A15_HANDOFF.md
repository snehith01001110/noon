# L08.A15 — owned inspection processes must end with runtime shutdown

Priority repair identified during L06.B4.A independent review. Standing
user-declared GPT-6.1 Sol / High override. Implementation active on launch-l08a15 from frozen B4.Af28f10a/handofff37b131; parent selection unobserved. B4.A whole acceptance still pending, isolated source unaffected.

Fresh reviewer /root/l06b4a_review reproduced the same ownership gap with its
independently built B4.A source3a5ba1b and actual signed reviewed B3 runtimec665:
hold an admitted GitReader config read on a disposable FIFO, then shut down the
runtime. Serve exits0 but its exact blocked Git child remains reparented to PID1.
The reviewer recorded PID, start time and command before terminating only its
proven fixture-owned diagnostic groups. Evidence:
build/L06B4AReviewEvidence/shutdown-results.json and shutdown-probe-corrected.log.
The first project.map harness used project_id instead of id and failed before
the probe; its log is retained and excluded. This is inherited, not a newly
invented B4.A regression. The new inspect method uses the same detached worker
architecture. Ordinary timeout tests pass but do not cover runtime exit.

Next bounded action: own admitted diagnostic jobs and their Git process groups
across graceful shutdown/EOF/error exit. Cancel and reap only owned diagnostics,
preserve terminal/session/history/workspace ownership and keep input/Stop
responsive. Require paired before/after for existing and new inspection methods,
blocked config/process-group disappearance on shutdown, timeout slot recovery,
full regression, actual signed/private native evidence and fresh independent
review. Never target the production app or an unrelated process. Keep this
launch blocker open until repair passes; no acceptance of the risk is implied.

Implementation contract: give each admitted inspection its own cancellation scope
and job identity; every scoped Git command holds an admission permit across
spawn, cancellation, reaping and pipe drain. Shutdown cancels all scopes, waits
for admitted command permits to drain, and refuses new commands afterward.
Command RAII terminates/reaps only its own unreaped process group on unwind;
never signal a PID already reaped. Existing terminal, workspace creation, merge
and supervisor ownership remain under their existing contracts. Do not cancel
a running merge as though it were a read-only inspection. Scope APIs are private
to runtime execution; no new product UI or permission flow.
