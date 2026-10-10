# L06.B2 — per-call setup environment (A04)

Standing campaign override: user-declared GPT-6.1 Sol / High; parent observed setup unknown. Sole parent implementation on `launch-l06b2-env`; B3 frozen final review remains independent and pending.

The original default-parallel ISO baseline failed `env_vars_injected_into_post_create` and poisoned its test-local lock. Manager setup mutates process-wide environment while independent adapters and tests overlap. Original evidence remains in `build/L11Evidence/`; serial baseline passing does not close A04.

Carry all six canonical setup values and five compatibility aliases in owned `SetupContext` data, read them directly in in-process adapters, and pass them explicitly into child commands. Remove process-global apply/restore from create and attach. Preserve trait method signatures, reflink options, allocation/UUID semantics, rollback, setup failure behavior, and shell teardown replay. Contexts constructed directly without environment use empty canonical values and the explicit worktree path; they never borrow another task’s process globals. `SetupContext` becomes Clone rather than Copy because it owns environment strings; maintained vendored callers are migrated. Atlas setup remains disabled; hook descendant timeout hardening and cleanup are separate.

Acceptance: deterministic overlapping independent Managers, create and attach, callbacks and children see exact own path/branch/repository/name/port/UUID and aliases; inherited sentinel environment stays unchanged before/during/after success and failure. Preserve existing adapter/default/create/attach behavior and shell teardown tests. Run default-parallel ISO tests under the original triggering conditions, formatting/strict lint, full integrated regression and actual signed runtime acceptance. Fresh independent source/evidence review is required before local integration or Current promotion. No GUI flow changes; Atlas adapter/setup permission remains disabled.

Next: implement context and caller migration, retain causal baseline, add concurrent behavioral tests, then freeze and verify. Evidence in `build/L06B2Evidence/`; no gates claimed complete yet.
