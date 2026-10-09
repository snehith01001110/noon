# L08.A17 — preserve output from very short terminal commands

Priority interruption of pending L06.B4.B1, not accepted or implemented yet.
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
post-spawn scheduling delay proving the child exited before the reader starts.
Verify literal short-command output is durable by terminal state and survives
restart; repeated fast commands, normal live input/resize/interrupt/stop, queued/noisy
output, short-child descendant cleanup, parent death, stdout backpressure and bounded
shutdown remain covered. Preserve causal first failures, build a fresh clean target,
run full L11/all archive inputs, actual signed combined runtime, isolated native
upgrade/history acceptance and a fresh independent correctness review. B4.B1's
source/recovery and final-gate evidence must be reconciled against the combined
freeze; pre-repair E74ea native/signed/staging are historical and cannot alone accept
a changed supervisor. Never promote the rejected653 staging or pre-A17 staging.
