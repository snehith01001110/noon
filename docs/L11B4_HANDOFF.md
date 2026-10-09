# L11.B4 — keep Swift acceptance fixtures inside Atlas

Standing user-declared GPT-6.1 Sol / High override; parent selection unobserved.
Bounded test-only repair coupled to L06.B4.B1 R3; final combined independent PASSc4eecdd. See final acceptance below; earlier pending entries are historical.

macOS Foundation temporaryDirectory ignores an explicit TMPDIR. A read-only
probe reproduced this, and the preceding gates used some isolated OS temporary
fixtures. They did not use real user data, but do not meet the campaign's strict
inside-Atlas fixture rule. Preserve that limitation and preceding logs in
build/L06B4B1bEvidence/fixture-confinement-finding.json.

Core and Terminal tests now share package-local fixture-root helpers. They use
ATLAS_TEST_TMPDIR when explicitly supplied, otherwise derive build/test-fixtures
from their source location. The actual compiled inspection-coordinator and layout
fixtures use the same policy. verify.sh exports and creates an explicit root.
Each helper prints its actual root; data-only /tmp strings in decoder examples
remain unchanged. Product behavior and test assertions are unchanged.

Fresh candidate checks passed Core90, Terminal25, actual compiled coordinator20
and layout12: 147 affected checks. Their logs print the actual root
/Users/nayak/Documents/atlas/build/L11B4CandidateEvidence/t. Evidence:
build/L11B4CandidateEvidence/results.json, fixture-gate-0.log,
fixture-gate-1.log, fixture-gate-2.log and fixture-layout.log. The coordinator's
historical summary says16; the actual individual PASS records total20.

Final frozen full regression and independent review remain required. The new
launchers must export both TMPDIR and ATLAS_TEST_TMPDIR into their owned Atlas
evidence directories. Do not rewrite preceding OS-temp evidence as confined.

The final parent regression exposed a separate fixture readiness gap: direct
SQLite access after Client process construction could unlink retained sidecars
during runtime startup verification. Fresh independent paired actualsignedE
reproduction gives original30/1 exact EOF-ENOENT failure versus same assertions
plus hello30/0. Corrected healthy restarts now handshake in four fixture suites;
global Client/negative startup cases/product inputs unchanged. Full999, affected
signed89 and independent exact-delta review must pass; original failure retained
in build/L06B4B1eEvidence and causal probe in FinalReviewEvidence.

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
