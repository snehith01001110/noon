# R3 — Codex prompt and foreground terminal fallback

## Result

Installed Codex is 0.162.0, newer than the existing 0.160.0 structured adapter.
Add a separately validated prompt-only `codex_terminal` launch contract. It
passes `--no-daemon -- <literal prompt>` without hooks or permission overrides,
preserves requested-area context and raw launch identity, and leaves agent state
unset. Runtime discovery advertises prompt capability separately from observation.
The native task sheet uses this explicit mode with a truthful process-only label;
opting out, advanced/custom launches and unknown versions retain the manual path.

Admission requires Codex/default arguments, exact tested version/help, and
repository validation before, between and after capability probes under one
450ms budget. Running/stopping/exit behavior remains ordinary terminal behavior;
hook-specific attention is not invented for this mode. The existing hook mode
is unchanged. See [the provider contract](PROVIDER_RELEASE_CONTRACT.md).

## Checks and limits

All commands below exited 0; logs are under `build/R3Evidence/`:

- Locked runtime build; existing Codex unit suite 16/16 and Claude unit suite
  15/15. Added terminal identity/probe-admission unit 1/1 passed separately.
- Codex runtime suite: 12 passed, one pre-G11-C archive migration test skipped.
  New checks cover current discovery, no hooks/false attention, exact literal
  argv/context, input/stop, idempotency and restart preservation; refusal of
  custom provider/arguments/unknown versions. Additional missing `--no-daemon`
  refusal check passed in its targeted rerun after adding that case.
- Task scope suite: six passed, one pre-scope archive migration test skipped.
- Four runtime controls passed: Claude literal prompt/attention; Claude privacy/
  concurrent terminal continuity; input/resize/interrupt; descendant Stop with
  workspace preservation.
- Strict Clippy on all runtime targets and formatting/diff checks passed.
- Private arm64 Debug build `build/R3Private`, bundle ID
  `dev.thenoonlight.atlas.release-r3`: BUILD SUCCEEDED; strict/deep/all-architecture
  codesign verification passed. The later changes added only test cases, with no
  change to shipping code after this build. No UI testing/app launch.
- Actual installed CLI metadata/discovery: Claude 2.1.296, Codex 0.162.0.
  Codex reports `initial_prompt`/`codex_terminal_v1` and no structured attention.

Archives were not supplied for the two migration tests; they are recorded skips,
not migration passes. R5 supplies the hash-verified archives and runs the final
matching backend/migration gate. Paid/authenticated provider tasks and native
control acceptance belong to the user; no such acceptance is claimed here.

## Model and review

Standing user-declared GPT-6.1 Sol / High campaign override applies; parent model/
effort selection remains unverified. Fresh no-history Sol / High source review
passed for frozen `41809ce`, with no findings; report: `build/R3Review/review.md`.
The reviewer inspected the source/evidence and independently passed three focused
admission, repository-replacement and process-exit/identity probes. Integrated
locally into main. This is bounded implementation acceptance, not authenticated
provider acceptance or final R5 release approval.
No production session was stopped, artifact promoted, credentials changed or
release published. R2 is independently reviewed and integrated into the base.
