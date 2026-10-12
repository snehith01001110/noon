# R2 — relationship evidence recovery on current main

## Change and completion checks

Bring the three A22 product repairs (`66b0edd`, `02d97e9`, `dd981744`) onto
current main `2d3725b`, preserving C2. Only InspectionCoordinator,
GraphInspector and their compiled fixture changed. No historical campaign/UI
driver or documentation state was transplanted.

An expired relationship page now recovers through an explicitly requested fresh
overview before restarting pagination, including when the revision is unchanged.
Failure stays visible until Retry/Refresh, including across background revision
changes and cache eviction. Selection/project removal and shutdown discard late
results. Queue admission remains bounded and retries after capacity frees up.
The inspector retains the matching error and Retry when its overview is evicted.

## Verification

Evidence is in `build/R2Evidence/`; all following commands exited 0:

- `bash scripts/test_inspection_coordinator.sh`: deterministic compiled model
  fixtures passed. Its real-runtime branch was explicitly skipped in this first
  run, then exercised in the separate run below.
- `ATLAS_RUNTIME=<accepted C2 embedded runtime> bash scripts/test_inspection_coordinator.sh`:
  recovery/race/queue/cache controls and real nine-repository expiry recovery,
  three-project/eight-PTY input/Stop/snapshot responsiveness passed.
- `bash scripts/test_session_inspector.sh`: six compiled fixtures passed.
- `bash scripts/test_graph_shell.sh`: 18 shell and 46 refresh-publication fixtures
  passed, including authoritative removal and rejected late results.
- Private arm64 Debug `xcodebuild`, derived data `build/R2Private`, bundle ID
  `dev.thenoonlight.atlas.release-r2`: BUILD SUCCEEDED. Existing unrelated
  IntegrationPreflight retroactive-conformance warning remains.
- `codesign --verify --deep --strict --all-architectures` on that private app: passed.
- `ATLAS_RUNTIME=<R2 embedded runtime> swift test --package-path Core`: 122
  discovered; 121 passed, one prior-runtime capability fixture skipped. The
  initial command provided an unused `ATLAS_PREVIOUS_RUNTIME` variable rather
  than the actual fixture's `ATLAS_PREVIOUS_MERGE_FIX_RUNTIME`. This skip is
  explicit, not a claimed migration pass; R5 requires the verified archive.
- Three targeted runtime removal checks with the R2 embedded runtime passed:
  chat identity/workspace/output retention, retained draft visibility/re-add,
  live-task refusal then inactive project removal/files/restart preservation.
- `git diff --check`: passed.

No automated UI testing or app launch. The compiled model fixtures do not drive
the UI. Prior A22 native evidence is retained in its original handoff and build
directories; current candidate UI acceptance belongs to the user. No full final
backend/migration gate is claimed here. The private build was not promoted to
Current, launched, published or pushed.

## Model, review and next action

Standing user-declared GPT-6.1 Sol / High campaign override applies; parent's
current model/effort selection is unverified. Fresh no-history Sol / High source
review of this combined diff and relevant evidence is required before local
integration. The reviewer should check C2 preservation and independent recovery
correctness, without automatically repeating all builds/suites.

After passing review, integrate locally into main and continue R3 unless the
pending R1 external-writer product answer permits cleanup work to resume.
R5 still needs user-owned UI acceptance and the final frozen-candidate checks.
