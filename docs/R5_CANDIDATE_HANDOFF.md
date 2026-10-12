# R5 — final source-bound backend candidate checkpoint

Shipping source is reviewed/integrated `907484b`. This checkpoint does not claim
public readiness: notarization and user UI/provider/install acceptance remain.
Documentation updates after this source do not change runtime/app code. Refresh
bundled status docs before the eventual notarized distribution package.

## Candidate and actual checks

Developer ID Release app: `build/R4Release/Build/Products/Release/Atlas.app`.
Preliminary ZIP: `build/R4FinalPackage/Atlas-0.1.0-arm64-unnotarized.zip`.
SHA256: `f8cb02c7367f86b0cb5f6f7e22a9c7577fbc85b11f6cb26db0a1a85cf908c740`.
Build/signatures/84-entry extraction/arm64/min27.0/no-debugging-entitlement
checks passed; [R4 handoff](R4_RELEASE_HANDOFF.md) records limits.

Evidence is under `build/R5Evidence`, except reused runtime/static/build logs
under `build/R1CommitEvidence` and `build/R4FinalEvidence`:

- Full repaired Rust runtime suite: 158 units plus one integration, exit 0
  (`runtime-full-repaired.log`), source `907484b`.
- Full ISO vendor suite: 249 passed, four explicitly ignored stress cases,
  exit 0 (`iso-full.log`). Ignored: 100 sequential create/delete cycles,
  100 SIGKILL cycles, SIGKILL mid-operation stress and 1000-orphan GC stress.
  These generic vendor stress cases are not unperformed migration archives.
- Core: 123 passed, no skips, exit 0 (`core-full.log`). Actual bridge tests use
  the matching private R1 Debug runtime; the Python gate below uses Release.
  All 20 legacy runtime archive variables were populated after SHA256 equality
  checks against `build/L07A21bR2FinalEvidence/archives.json`. Verified paths/hashes
  are in `build/R5Evidence/archives.json`; independent reviewer rechecked them.
- Release-runtime Python/backend gate passed: 616 tests across 29 scripts, no
  skips/failures, exit 0 (`runtime-python-full.log`, per-script exits/durations
  in `python-results.json`). It runs each existing
  `python3 scripts/test_*` entry from `scripts/verify.sh`, plus
  `scripts/test_workspace_cleanup_commit.py`, with the same 20 verified archive
  variables and the candidate's embedded runtime. Disposable fixtures only.
  All selected scripts completed. `launcher-associations.json` records the
  exact parent-reported runtime paths for Python/Core/model/Terminal commands.
- Four existing model CLI scripts passed, exits 0 (`model-results.json`,
  `model-checks.log`): layout workspace, graph shell/refresh publications,
  workspace recovery and inspection coordinator. These operate on models and
  isolated runtimes without opening application windows.
- Terminal: exactly the pure transport test
  `controlFailuresForLiveOrUnknownSessionsAreNotHidden` passed, exit 0
  (`terminal-transport.log`). No application/window/presentation was created.
- SwiftTerm provenance verification passed for 85 files (`swiftterm-vendor.log`).
  Strict Clippy and format/diff checks from repaired R1 source pass and are reused.

The legacy `test_session_inspector.sh` enters NSApplication/DiffScrollView and
is excluded. Terminal presentation/conceal/accessibility/window/attachment cases
are excluded from automated acceptance under the user's no-UI-testing instruction.
Those cases remain user-owned; they are not represented as automated passes.
Do not invoke the unmodified blanket `scripts/verify.sh` to resume this checkpoint.

## Review and human dependencies

Fresh no-history Sol / High candidate reviewer independently verifies source,
artifact and evidence in `build/R5Review`; bounded backend/source/preliminary
artifact verdict is PASS. The exact 29 scripts/results and absence of skips were
independently reconciled, with parent-reported launch associations recorded. Prior source reviews R1–R4 are reused within their scopes. Parent
selection remains unverified under the standing user-declared override.

Independent exact-artifact Gatekeeper assessment exits 3: Unnotarized Developer
ID; stapler validation exits 65: no stapled ticket. These are known release
blockers, not failures to hide or bypass. Obtain the saved notarytool Keychain
profile name (no password), refresh bundled docs, notarize/staple/repackage and
verify the final download. Never promote or publish the preliminary ZIP.

The user owns manual UI, authenticated Claude/Codex and downloaded install/upgrade
acceptance. Use [the worktable checklist](WORKTABLE.md#user-manual-acceptance-checklist)
and the disposable source repo `build/R1ManualFixtures/atlas-cleanup-demo` for
read-only task/cleanup acceptance. Source README, original branches and history
must remain after cleanup. [User guide](RELEASE_USER_GUIDE.md) records retention,
privacy, installation and support expectations.

No app launch/UI automation/screenshots, paid provider invocation, real user data
change/deletion, production/Current launch/promotion, session interruption, push
or publication occurred. Once recorded passing results are available, continue
with the missing human/notarization gate, not another duplicate full test run.

## Documentation resource checkpoint

A resource-only refresh after this documentation commit uses
`build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`. Its exact source,
checksum, manifest and verification outcome are recorded externally in
`build/R4FinalEvidence/package-docs.json` and the independent artifact addendum
in `build/R5Review/review.md`; check that evidence before using it. The original
`f8cb02…908c740` ZIP remains preserved. Shipping code is unchanged from reviewed
`907484b`, so source-bound backend results remain reusable. Never infer
notarization or manual acceptance from a resource/signature refresh.
