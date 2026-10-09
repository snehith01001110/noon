# L11.B4 — keep Swift acceptance fixtures inside Atlas

Standing user-declared GPT-6.1 Sol / High override; parent selection unobserved.
Bounded test-only repair coupled to L06.B4.B1 R3; independent review pending.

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
