# L08.A15 — owned inspection processes must end with runtime shutdown

Priority repair identified during L06.B4.A independent review. Standing
user-declared GPT-6.1 Sol / High override. No implementation has started.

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
