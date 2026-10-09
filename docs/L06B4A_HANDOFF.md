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
against actual signed B3, full15-archive L11 gate, actual signed embedded runtime,
private native changed creation/history/continuity, fresh independent no-context
review required. No PASS or release readiness claimed yet.
