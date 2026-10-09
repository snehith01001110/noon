# L08.A15 — owned inspection processes must end with runtime shutdown

Priority repair identified during L06.B4.A independent review. Standing
user-declared GPT-6.1 Sol / High override. Implementation active on launch-l08a15 from frozen B4.Af28f10a/handofff37b131; parent selection unobserved. B4.A independently PASSf28, integrated local main24a30f9 with Current runtime fd458/signature verified without launch.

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

New explicit shutdown fixture fails against actual signed B4.A fd458 with two
owned diagnostics surviving serve exit0; exact PIDs/groups cleaned and production
PID5372/start unchanged. Evidence build/L08A15BeforeEvidence/new-fixture-before.log.
Candidate owned2 unit checks and strict Clippy passed. First nine-case run had
a fixture argument TypeError before the new live-shutdown scenario; original
log retained, corrected to pass the Session object to existing binding helper.
One initial local unit build used the shared ignored Runtime/target; excluded
from acceptance. Required candidate/full gates use fresh isolated targets.

Candidate nine shutdown black-box cases PASS, including live supervisor status
diagnostic+Shell shutdown, two admitted groups on shutdown/EOF/SIGINT/SIGTERM/
broken-response pipe, duplicate request IDs, two live sessions/input/Stop/timeout
slot recovery and actual reviewed B4.A upgrade/downgrade. Controlled live
background diagnostic finishes under existing two-second deadline; no added
background observer defect established. Owned Rust2 and strict Clippy PASS.
Full frozen gate, signed runtime/native acceptance and fresh review pending.

Frozen97c641baf242ddd72ffbb33abced383f6ae2e4c9, own Git source304/fresh target
in build/L08A15aEvidence; all17 actual archives verified. Parent full gate and
fresh independent /root/l08a15_review full gate are running; no final PASS yet.
Signed private L08A15A signature/embedded893254 exact; default-ID staging matches
and is signature-verified, not promoted/launched. Native23 PASS in
build/L08A15NativeEvidence/result.json: exact historical/current proof/history,
PID/cwd/input once, navigation/unsent input, StopSessionsQuit/restart/noauto,
clean original sources/Locked registration/filesystem identities, production
unchanged. First live Quit had16 seconds after blocked observation: preserved
and excluded from blocked-at-Quit claim. Immediate repeated native Quit during
two actual blocked diagnostic processes closes all own app/runtime/Git in0.243s,
before5s timeout, configurations restored only after closure. All owned native
processes closed. Fresh review separately reproduced inherited A16 initial
preflight validation blocking control5s; separately tracked open, not accepted.
Parent may take that one bounded implementation while immutable A15 acceptance
finishes; parent remains sole mutable implementation agent.

Parent first frozen full gate exited1: JS evidence-memory fixture expected
20800 reference accounting but retained+memory omissions totaled20743. Original
graph diagnostics were not captured, so cause remains unestablished; retain
full-gate.log/baseline-exit.txt. JS/index/test bytes unchanged by A15. Reviewer
first full passed exact JS14; independent diagnostics/older/candidate controls
are underway. No retry erasure, deadline/assertion change or final PASS claim.
Separate unchanged-source settled full required. Parent signed123/all17 actual
archives/no skips and native23 completed; they do not close this full-gate issue.

Extra unchanged97 settled full also exited1 on same stock fixture:20293!=20800.
Retain full-gate-settled.log/settled-exit.txt; original diagnostics absent and
specific cause unestablished. Do not claim this additional gate passed. Parent
will integrate/promote only after final combined323 full937 and fresh combined
review of A16/L11.B3 pass. That gate includes all unchanged A15 code/required
checks plus bounded preflight repair and independently assessed conservation
fixture correction; all original failures remain. Standalone A15 staging not
promoted; Current remains reviewed B4fd458/unlaunched.

Accepted combined checkpoint: fresh /root/l08a15_review PASS97c641b with its
first935/full and signed/native evidence remains a distinct A15 source verdict.
Final combined323 adds A16 and reviewed L11.B3 fixture repair: parent first final
937 exit0 and fresh /root/l08a16_review first937 exit0, all17 actual archives,
zero required skips/four optional ISO stress ignores. Final signed125/native18
PASS. Both earlier parent stock failures are retained, not relabeled. Combined
source may now integrate locally; standalone A15 staging remains unpromoted.
