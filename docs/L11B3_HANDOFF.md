# L11.B.3 — conserve explicitly omitted references in graph budget fixture

Standing user-declared GPT-6.1 Sol / High override; parent selection unobserved.
Test-only correction on launch-l08a16 after its production change was frozenbd0.
No runtime deadline, resolver, parser, memory budget or graph behavior changed.

First A15 frozen97 full stopped at JS fixture expected20800 references but
retained+memory omission counted20743. Original diagnostics not captured;
original cause remains unestablished, not erased by subsequent passes.
Independent first unchanged full935 passed. Parent separate unchanged97 settled
full also failed, as recorded below. Existing fixture assumes only memory-budget omissions.

Independent source inspection proves two disjoint per-reference omission counts:
resolution deadline before evidence sizing, memory budget after resolution.
Parent exact unmodified actualsignedB4 fd458 and A15 893254 controls both pass
18384 retained+2416 memory=20800. A private fixture-only scheduler pause reproduces
the assertion failure with the missing references fully accounted for:
A15:18384+1647memory+769resolution=20800; B4:18384+2291memory+125resolution=20800.
Exact graphs/logs/results and ownedPID checks/stop-resume scripts retained in
build/L08A15aEvidence. These prove an inherited fixture contract defect under
legitimate resolution exhaustion; they do not prove original57 omission cause.

Corrected fixture still requires positive32MiB evidence exhaustion, exactly one
edge,20800-reference conservation across retained+both explicit omissions,
retained evidence pages/sample/byte cap and bridge responsiveness. It now rejects
all diagnostic codes except these two bounds, including parse/file/time/unresolved
omissions. No assertion or required coverage is deleted; no arbitrary missing
references are accepted. Require same paused older/current fixture controls,
full gate on final source, actual signed regressions and fresh independent
combined review with A16. This is separate from the production responsiveness fix.

Corrected actualsigned older/current post-memory scheduler controls both PASS:
B4:18384retained+1734memory+682resolution; A15:18384+1854+562, each20800.
Evidence js-budget-fixed-post-memory.log and fixed-*-post-memory-budget-graph/
result.json. Earlier controlled pause positions sometimes finished after
resolution and passed only-memory, or exhausted resolution before memory and
correctly failed the still-required positive-memory assertion. Those intentional
negative controls/logs remain; no weakening to accept missing memory exhaustion.

Parent extra unchanged97 settled full also failed stock assertion20293!=20800;
original diagnostics absent/cause unestablished, exact log/exit retained. Final
combined frozen323 review/gate includes all unchanged A15 source/required suites
plus A16 and this fixture correction. No third stock run or failure waiver.

Fresh /root/l08a16_review combined PASS323/no required findings. Independent
source confirms disjoint omission paths; independent perturbation controls accept
actual both-bound graph and reject parse/unresolved omissions, one missing
reference and absent memory exhaustion. Parent first final937 and independent
first937 both exit0; JS14/pages and all required unchanged A15/A16 regressions
pass. Signed125/native18 and all17 archive hashes pass. Fixture-only bounded
correction accepted; original unobserved failure causes remain unestablished.
