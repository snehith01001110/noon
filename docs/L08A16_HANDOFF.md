# L08.A16 — preflight validation must leave the control loop responsive

Priority inherited responsiveness gap independently reproduced during A15 review.
Standing user-declared GPT-6.1 Sol / High override; implementation active on launch-l08a16; parent selection unobserved. A15 frozen source97c641b is under independent review; source artifacts remain immutable.

Actual signed reviewed B4.Afd458 and A15 candidate893254 both run
repository_identity::load (including Git validation) on the control loop before
admitting session.integration.preflight. A private FIFO in common Git config
holds its initial read. Queued hello/shutdown wait4.979/5.004 seconds until the
existing five-second Git deadline; then exit0/no orphan. Source is unchanged by
A15. Separate evidence build/L08A15ReviewEvidence/preflight_probe.py,
preflight-results.json and preflight-probe.log; admitted-preflight paired control
also proves A15 cancels/reaps its later worker diagnostics. No risk accepted.

Bounded next action after A15 review/checkpoint: load bounded stored identity
record without Git on control loop, preserve validation/refusal before actual
preflight inside its owned job. Test live input/Stop/hello/shutdown with initial
preflight Git read stalled; preserve immutable Session/history/base/source and
existing replacement/unbound refusals. Required failing-before/passing-after,
full/signed/native and independent review. No merge/launch identity guard change.

Implementation loads the bounded historical record on controls and keeps exact
existing identity.validate calls before/after preflight inside the owned job.
No launch/merge write gate changed. New two-case black-box regression uses initial
config FIFO, actual signed A15 before, live input/Stop/other Session continuity
and exact retained metadata/history. Full/signed/native/review still pending.

New two-case regression fails on actual signed A15 runtime893254 at5.020/4.961s
for hello/shutdown and live controls; original failing log retained in
build/L08A16BeforeEvidence/new-fixture-before.log. Exact candidate passes2 plus
all17 historical repository identity regressions/no skips in fresh
build/L08A16Candidate target. This preserves existing replacement/unbound
preflight refusal. Full/signed/native/fresh review required before acceptance.

Frozenbd0ab82e164b44c1840aa24c26ef7a5736f81663 source306. First full exited101
on inherited Codex unit review_capability_stages_share_one_total_deadline's
200ms valid-first-stage assertion, under concurrent verification/build activity.
Exact source/log retained in build/L08A16aEvidence; timing cause not proven by
a retry. Signed/private native build6b91cd3b155e1101e089d2e4d051340e49af2146714d42c6e284e2d940936315
strict signature passed; actual signed suites running, native pending. Required
unchanged-source settled full after investigation; no acceptance claimed.

Actual signedbd0 runtime125 relevant checks PASS with17 actual archives/no skips
(preflight2, shutdown9, inspection18, owner15, identity17, lock2, Git21, merge41).
Private native18 PASS in build/L08A16NativeEvidence/result.json; normal check,
retained older Session/draft/output/proof/ISO/base/source, controlled restart,
exact initial root Git FIFO diagnostic→immediate native Quit in0.202s, all own
processes closed/production unchanged. First UI capture waited5s on spinner and
observed a later generic diagnostic, so excluded from initial-held-preflight
claim; corrected fixed action batch captures exact root child before immediate
Quit, restoring config only afterclosure. Original logs/proof retained.

Final candidate also includes separately bounded L11.B3 conservation fixture
repair, handoff docs/L11B3_HANDOFF.md. Runtime/Swift code remains byte-identical
bd0; new frozen full/native-source rebuild and fresh combined review required.
Parent A15 fresh reviewPASS97/935 completed; its extra unchanged parent settled
full still runs before main/Current integration. No A16 release claim.
