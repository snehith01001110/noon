# L08.A17 — preserve output from very short terminal commands

Priority interruption of pending L06.B4.B1, implementation on launch-l08a17; not accepted yet.
Standing user-declared GPT-6.1 Sol / High override; parent observed setup unknown.
Current remains accepted A16/a29; no integration, promotion or production launch.

Fresh independent final0aee full gate passed Runtime125/ISO231 but failed the
unchanged Python Runtime test_shell_metacharacters_are_literal_arguments: terminal
state ended and recorded output was empty. The original test's TemporaryDirectory
teardown removed its byte fixture; preserve the exact log/exit and acknowledge that
limitation. Parent corrected full remains ongoing; no acceptance on aggregate counts.
Parent real-runtime focused30 signedE and30 actual A16 passed, which does not erase
the original failure. Supervisor/Cargo inputs are byte-identical to accepted A16.

A deterministic Darwin PTY control supplies a causal mechanism:100/100 reads while
parent slave remains open preserve the echo;100/100 closing the last parent slave
after child wait and before master read lose the bytes. Immediate parent close
followed by child wait before read likewise loses100/100. Independent raw PTY
control confirms20/20 in both directions. Both use /bin/echo literal argv, no shell,
private owned child processes and no provider or user data. Current supervisor
drops pair.slave before cloning/spawning the output reader: a sufficiently short
child can exit before the reader starts, then the last slave close discards unread
Darwin terminal bytes. Evidence build/L06B4B1fEvidence/darwin-pty-close-control.json
and FinalReviewEvidence/darwin-last-slave-probe.json. Independent portable_pty and
controlled supervisor scheduling reproductions remain required.

Bounded repair contract: retain the parent slave until output is drained after
owned child completion. Reader polls its own retained descriptor, so keeping the
slave cannot hide EOF indefinitely. Signal owned-child completion only after exact
child/group cleanup; reader stops on a drained terminal and sends pending output
before the final exit event. Preserve the existing500ms post-exit cap, output queue
bounds, fair control handling, exact PID/lifetime ownership, parent-death watchdog,
input/resize/interrupt/stop behavior and no automatic restart. Retry Interrupted
poll/read calls instead of silently losing the reader; do not lengthen a production
deadline or add a fixed startup sleep. No polling of unowned or potentially reused
descriptors.

Before/after acceptance must use real native portable_pty and a deliberate private
post-spawn scheduling delay with queued fast-child output before the reader starts.
Verify literal short-command output is durable by terminal state and survives
restart; repeated fast commands, normal live input/resize/interrupt/stop, queued/noisy
output, short-child descendant cleanup, parent death, stdout backpressure and bounded
shutdown remain covered. Preserve causal first failures, build a fresh clean target,
run full L11/all archive inputs, actual signed combined runtime, isolated native
upgrade/history acceptance and a fresh independent correctness review. B4.B1's
source/recovery and final-gate evidence must be reconciled against the combined
freeze; pre-repair E74ea native/signed/staging are historical and cannot alone accept
a changed supervisor. Never promote the rejected653 staging or pre-A17 staging.

Independent causal follow-up: exact portable_pty controlling-terminal dependency
loses output20/20 when delaying20ms after spawn then closing the parent slave
before reading, versus20/20 preservation when retaining it through the read.
Actual archived A16/a29 runtime also loses one of100 literal command outputs
permanently: exit0, no error, empty at0/50ms/550ms and after restart. Original
retained fixture and Session a0afe7b0-37af-4087-8337-4c5088875340 recorded in
FinalReviewEvidence/fast-child-output-probe-batched.json. Pre-existing defect now
proven, not inferred solely from source equality. Original reviewer probe reached
the expected20-worktree quota on reused data; bounded fresh batches corrected
the harness without changing quota or adding cleanup authority.

Implementation retains pair.slave through the existing bounded drain. An owned
CLOEXEC master duplicate is held by the reader solely for25ms poll readiness;
blocking reads have no competing consumer and the retained slave protects the
queued bytes. Interrupted poll/read retries. After exact owned-child/group reaping,
child_done permits an empty poll to close the output sender; queued output precedes
Exited. The existing500ms cutoff and all ownership/control/output bounds remain.
No fixed startup sleep or longer production deadline.

Two meaningful permanent integration checks add12 exact literal short outputs with
restart/history/identity/no-injection assertions, and262144 binary bytes followed
by an exact final marker retained at ended state and after restart. PythonRuntime
53→55, expected combined full999→1001, actual signed225→227. Strict lint/build,
controlled private100ms scheduling before/after, normal/full/signed/native/fresh
review remain pending. Causal instrumentation is private fixture code, never a
shipping delay or configuration capability.

Frozen shipping/test source588b9ab (315 tracked inputs) passes strict Clippy/build
and focused actual native Debug Runtime55. Private same100ms post-spawn queued-output
causal copies: before2 of3 fail (original literal and repeated literal empty), after
all3 pass (including262KiB final tail). Their logs/binary hashes are retained in
build/L08A17aEvidence/causal-summary.json and L08A17BeforeCausal/AfterCausal.
Instrumented copies are never shipping builds. Parent combined full1001 started
with Runtime125 PASS; final full/native/signed/fresh review still pending. Prior
0aee parent settled999 passed but remains NOT ACCEPTED for A17; first failures
and later complete result both preserved.

Precision correction: in the portable_pty controlling-terminal causal arm, the
short child remains in Darwin exit-drain before last slave close (try_wait None),
then exits0 with empty output after close. The raw non-controlling-terminal child
was already reaped before parent close. The controlled fixture proves queued
fast-command output is discarded before reader startup; it does not claim the
retained controlling-terminal positive child is fully reaped before reading. The
shipping read/drain contract is unchanged. This is a declared documentation-only
correction after frozen588; all shipping/test inputs remain identical.

Independent shutdown finding: both frozen588 and the actual historical signed E74ea
leave a noisy SIGTERM-ignoring owned child in Darwin exit-drain after output becomes
undeliverable. Three direct supervisor controls (broken stdout plus EOF, saturated
stdout plus EOF, invalid control plus closed stdout), watchdog with unread stdout,
and actual serve-to-noisy-session followed by SIGKILL of the exact private runtime
reproduce it. All exact owned probe processes were subsequently closed; first logs
and fixtures remain in FinalReviewEvidence. This is pre-existing, not introduced
by retaining the slave. Frozen588 full1001 and private signed A build are historical
checks, not acceptance; pre-A17 staging remains ineligible.

The bounded repair holds an owned CLOEXEC terminal File in Arc through watchdog
cleanup. Only parent-loss/error teardown kills the exact unreaped child and flushes
its undeliverable terminal queue before waiting. Watchdog kill/flush is serialized
with reaping; a normally reaped child is never flushed. Natural output drain and
its500ms cap are unchanged. Actual Darwin process closure, not just signal dispatch,
must be proved before acceptance. Four permanent shutdown checks cover the three
direct failures and real runtime death, restart/interrupted identity/history/source
preservation. Failed fixtures are retained; PID-file readiness waits for complete
decimal content. Combined expected1005, signed231; all required gates pending on the
new freeze, with before/after evidence retained.

First cleanup freeze dc5a750/source316 passes strict lint/build but is NOT ACCEPTED.
All four new tests reproduce failures on actual signed E (two timeouts and two live
Darwin exit-drain children); original fixtures retained. On dc5 two pass, saturated
EOF leaves an unreaped zombie, and real runtime death still intermittently leaves
exit-drain. Independent direct/actual controls corroborate the one-flush race.
Logs build/L08A17bEvidence/shutdown-before-E.log and focused-test_terminal_shutdown.py.log.

Next repair shares exact child plus cached completion code under one ownership
mutex. Watchdog and main cannot signal/reap concurrently or inspect a reused PID.
Only undeliverable parent-loss/error teardown repeats kill/terminal discard and
nonblocking exact-child reaping for at most500ms, covering bytes queued while kill
is delivered. Main normal completion still preserves output and existing drain.
The independent watchdog reaps even when main stdout delivery is blocked. If this
bounded cleanup fails, the private supervisor exits with failure to release every
PTY descriptor/thread; it does not signal anything beyond its owned child/group.
All output/control/shutdown/regression/native/review checks pending fresh freeze.

Frozen63ac96b/source316 strict lint/build and focused shutdown4+Runtime55 PASS,
independent exact direct3/watchdog/real serve-crash restart probes PASS. Parent
full1005/all18 active19002; Runtime125 PASS before private C xcode build starts.
Independent full, actual signed231, fresh native original-path A16 upgrade and
A17 terminal acceptance, default staging verification and final review pending.
Historical588 full1001 completed0 but NOT ACCEPTED for shutdown; receipt retained
in aEvidence/full-summary.json. All retained failing parent child PIDs absent.

Source-boundary completion after63ac positive probes: Drop ignored bounded cleanup
errors whereas the watchdog forced supervisor exit. If error reporting then blocks
on undeliverable stdout with control still open, the watchdog need not reach its
fallback. This is an independent source observation, not a reproduced shipping
failure on63ac; all direct/crash probes pass. Complete the same failure-exit fallback
in Drop and retry Interrupted try_wait within the unchanged500ms cleanup bound.
Normal cached completion/output is untouched. New D freeze/final gates required;
retain63ac full/signed results as historical regression evidence. C native original
A16-path CLI23 passed, initial native inspection then owned Quit closed all tracked
processes; full native acceptance remains pending, no C Current promotion.

Final c4eecdd/source316 strict lint/build, parent focused59, independent permanent59
and exact five cleanup/crash controls PASS. Parent full1005 session7947 and independent
13731 both Runtime125 PASS before D xcode/controlled final private100ms scheduling
builds start. Final signed231/native/staging/review still pending. Root doc-only
checkpoints after this freeze do not change shipping/test inputs.

Final private signed D runtimea5bc0947/source316 deep strict verified. Native original
A16-path upgradeCLI23/native23 PASS with all legacy history/base/owner/Locked/source
proof preserved across restart and all owned GUI/CLI PIDs closed. Terminalnative23
PASS: actual GUI literal /bin/echo ended0 exact durable output/no injection; noisy
SIGTERM-ignoring shell rendered, native Stop Sessions and Quit confirmation honored,
all owned app/runtime/supervisor/child closed7.245s after confirmation under concurrent
tests; restart retains Interrupted identity/base/output without automatic launch.
First8s poll preceded confirmation and failed; original poll+alert retained as a
harness boundary, not a shutdown failure. Read-only helper column/indentation and
capture routing errors corrected with original receipts, no changed assertions.
Evidence build/L08A17DNativeEvidence and DTerminalNativeEvidence. Independent audits
PASS both native paths/staging. Defaultstage L08A17CurrentFinal exact316/deepstrict/all4
hashes/runtimea5bc matches tested D; never launched/promoted. Final full1005 parent7947
and independent13731 plus signed231 parent97854/final source review still pending.
Final controlled same100ms private D queued-output3 PASS; before2 failures retained,
dEvidence/final-causal-summary.json. No shipping delay or longer output deadline.

## Final bounded acceptance — October 9, 2026

Fresh independent `/root/l06b4b1_final_review` PASS at frozen
`c4eecddfe8e73836a349a184892dd9dc509b6d30` (316 inputs, manifest
`b7defb4a5a75722af007f76c04fbaab7a16cde6fef4d61f2471a62165fb3bf25`).
No open required findings; R1–R5 closed. Parent and independent full1005 exit0,
actual signed231 exit0, independent signed23/debug59/owned cleanup5 PASS,
original-path native upgrade CLI23/native23 and terminal23 PASS. All18 actual
archives hash-verified, zero required skips; the four named optional ISO stress
ignores remain. Final signed runtime is
`a5bc094748cd87154acfcfa6193e873f5a1c999f7bc215e5f21e6256d36bce39`.
Evidence: `build/L06B4B1FinalReviewEvidence/final-review-bounded.{md,json}` and
`build/L08A17dEvidence/`. Earlier failures and rejected candidates above remain
historical; final acceptance supersedes their pending status without erasing them.

This closes only already-version1-owned explicit reconciliation, terminal output
and exact owned cleanup, and the bounded fixture/readiness repairs. Legacy adoption,
native recovery controls, cleanup, actual provider/human/performance/distribution
and final campaign acceptance remain open. The forced bounded cleanup-helper failure
fallback was source-audited, not injected; filesystem namespace checks remain
bounded rather than atomic against arbitrary external changes between checks.
Parent native operations were independently audited from evidence/copied databases.
Standing user-declared GPT-6.1 Sol / High override; observed setup unknown.
Local fast-forward integration and verified default-ID staging promotion follow;
no production or Current launch is authorized or needed.

Accepted source locally integrated main4a7bb13; final Current promoted without
launch. Deep strict signature/all4 hashes/runtimea5bc verified after promotion,
previous a29 preserved `build/L08A16CurrentBeforeB4B1`. Production PID/start/command
unchanged. Receipt `build/L08A17dEvidence/current-proof.json`; first promotion
harness docs-equality guard corrected before any mutation, retained separately.
Next action B4.B2 explicit legacy adoption; no campaign/release completion claim.
