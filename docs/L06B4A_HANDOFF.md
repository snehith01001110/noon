# L06.B4.A — durable workspace identity and read-only recovery inspection

Based on reviewed main62d1575/B3 source3e8796c. Branch launch-l06b4a.
Standing user-declared GPT-6.1 Sol / High override; parent selection not independently
observed. The user resumed the campaign with continue; preceding pause is revoked.
Native goal inspection still reports paused and the tools expose no resume action;
retain that existing goal without inventing an active status or creating a duplicate.

Bounded implementation: save the already verified worker Worktree filesystem
identity atomically with the immutable baseline before supervisor/provider launch.
Add explicit read-only session.workspace.inspect on the bounded inspection worker
pool. Report retained, materialized Creating, incomplete, legacy/unbound, conflict
or unavailable from exact Session/Project/private-data/ISO/Git/historical identity
evidence. Never create a missing state home, acquire/write operation/state locks,
rewrite ISO/session/baseline/identity metadata, relock/unlock, run setup/providers,
prune/remove files/refs or restart a session during inspection.

Old B3/pre-owner records remain readable; absence of historical Worktree binding
does not permit recapturing today's path implicitly. Unknown/corrupt/future bindings
are preserved. Reports are advisory, not adoption/cleanup authority. The next B4
slice adds separately explicit non-destructive reconciliation/adoption after this
foundation passes independent review. No cleanup exposure in this phase.

Acceptance: new binding survives stop/restart and actual old-runtime downgrade;
same-path workspace or Git-admin replacement is detected; missing/corrupt/oversized/
future/state/temp/symlink evidence stays byte-exact; successful/materialized/partial
Creating and older legacy cases classified; refused persistence reaches no provider;
live PID/input/history survives asynchronous inspection. Meaningful before/after
against actual signed B3, full16-archive L11 gate, actual signed embedded runtime,
private native changed creation/history/continuity, fresh independent no-context
review required. No PASS or release readiness claimed yet.

First candidate a05334a reproduced a concurrent owner-change reporting gap in
build/L06B4a1Evidence/owner-change-before.log. Candidate
3a5ba1b53a72fb7b263cd485f93f9071aed40071 adds a shared inspection deadline and
rechecks retained ISO evidence. Its immutable own-Git source301 inputs and fresh
target are in build/L06B4a2Evidence/source; all16 archive hashes were checked.
Targeted49 PASS (inspection17, ownership15, repository identity17). Parent full
gate is still running; Codex10 and Git21 have passed. Fresh independent reviewer
/root/l06b4a_review has its own source/target under build/L06B4AReviewEvidence.
Additional concurrent-directory-change and owned-diagnostic shutdown probes are
pending; full/signed/native/review acceptance is not yet established. Current
remains the reviewed B3 build and was not launched.

Fresh independent R1 reproduced workspace and Git-admin copies during inspection
being recaptured as verified; original proofs and files were retained. Parent
new paired fixture fails against actual3a5 runtime in R1-new-fixture-before.log.
Repair removes fresh capture for bound records and finally revalidates original
locked/filesystem evidence after all diagnostics. Added control/root/admin
concurrency regression; final frozen-source gates and review pending.

The reviewer separately reproduced inherited admitted diagnostic processes
surviving runtime shutdown on both3a5 and actual signed B3. Priority A15 is open
in docs/L08A15_HANDOFF.md and LAUNCH_AUDIT; repair it before broader B4 recovery.
This bounded inspection phase does not establish shutdown ownership acceptance.
