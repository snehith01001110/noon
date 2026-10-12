# R5 — final source-bound backend candidate checkpoint

Shipping source is reviewed/integrated `907484b`. This checkpoint does not claim
public readiness: notarization and user UI/provider/install acceptance remain.
The documentation resource refresh and its independent artifact review also
passed at frozen checkpoint `8944784`. Later backlog/checklist edits do not
change this candidate or require another backend gate or resource refresh.

## Candidate and actual checks

Developer ID Release app: `build/R4Release/Build/Products/Release/Atlas.app`.
Reviewed ZIP: `build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`.
SHA256: `4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`.
Build/signatures/86-entry extraction/arm64/min27.0/no-debugging-entitlement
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

Fresh no-history Sol / High candidate reviewer independently verified source,
artifact and evidence in `build/R5Review`; bounded backend/source/artifact
verdict is PASS, including the resource-refreshed candidate addendum. The exact
29 scripts/results and absence of skips were independently reconciled, with
parent-reported launch associations recorded. Prior source reviews R1–R4 are
reused within their scopes. Parent
selection remains unverified under the standing user-declared override.

Independent exact-artifact Gatekeeper assessment exits 3: Unnotarized Developer
ID; stapler validation exits 65: no stapled ticket. These are known release
blockers, not failures to hide or bypass. Obtain the saved notarytool Keychain
profile name (no password), notarize/staple/repackage the reviewed candidate and
verify the final download. Never promote or publish an unnotarized ZIP.

The user owns manual UI, authenticated Claude/Codex and downloaded install/upgrade
acceptance. Use [the worktable checklist](WORKTABLE.md#user-manual-acceptance-checklist)
and [morning release checks](MORNING_RELEASE_CHECKLIST.md), with prepared
disposable cleanup and separate Claude/Codex source repositories. Source README,
original branches and history must remain after cleanup. [User guide](RELEASE_USER_GUIDE.md) records retention,
privacy, installation and support expectations.

No app launch/UI automation/screenshots, paid provider invocation, real user data
change/deletion, production/Current launch/promotion, session interruption, push
or publication occurred. Once recorded passing results are available, continue
with the missing human/notarization gate, not another duplicate full test run.

## Documentation resource checkpoint

The resource-only refresh is complete at frozen checkpoint `8944784`. The
canonical ZIP and SHA256 above match `build/R4FinalEvidence/package-docs.json`
and the independent artifact addendum in `build/R5Review/review.md`: all 86
entries match bytes/modes/links, bundled docs match the frozen checkpoint and
the embedded runtime CDHash is unchanged. Exact-artifact Gatekeeper exits 3 and
stapler exits 65; notarization remains pending. The earlier `f8cb02…908c740` ZIP
is preserved as historical evidence. Shipping code remains reviewed `907484b`.
Later status/checklist changes are ledger updates, not a new shipping candidate.
