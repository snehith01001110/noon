# Atlas release status

**Not release-ready yet.** The user-approved target is a public, limited-feature release: Apple Silicon, the macOS baseline running on the user's Mac (observed 27.0.1), Claude Code and Codex, safe confirmed permanent workspace cleanup, and a signed/notarized direct download. Maintain compatibility with future macOS versions as they become available; do not claim they have been tested already. [The worktable](WORKTABLE.md) is the authoritative backlog.

## What exists today

| Area | Current evidence | Remaining release work |
| --- | --- | --- |
| Projects, sessions, ISO, terminals, diff/merge | Existing bounded lifecycle/identity/recovery/merge checks and independent reviews; reviewed C2 source `277949b` is on local main. | Resolve any candidate-specific failures; final integration/migration/retention pass and user workflow acceptance. |
| Chat/removal/map usability | C2 private Debug/signature, Core122 with no skips, five targeted runtime checks and fresh source review passed. Removed chats disappear; inactive history no longer blocks project removal; composer, click targets, dragging/pan/packing changes implemented. | User tests the actual UI. Removing a chat/project does not reclaim its workspace disk space. |
| Cleanup | Read-only preview/no-effect journal accepted; R1.1 `3579d6c` adds four passing, independently reviewed boundary counterexamples, without a deletion API. | External-editor/process A/B decision pending: open handles can write after the final clean check. Actual deletion, interruption recovery and usable control remain R1. Old A2.2 findings remain unwaived. |
| Expired map relationship evidence | R2 `820d4d4`, integrated by `53e1b3a`, reuses repaired A22 source with current C2; recovery/race/cache/runtime controls, private build and fresh source review passed. | User-owned current UI acceptance and final R5 checks. Old A22 branch/evidence retained; no Shell34 GUI pipeline restart. |
| Providers | R3 `41809ce` reviewed/integrated: Claude Code 2.1.296 and Codex 0.162.0 metadata checked; supported Codex terminal mode delivers literal prompt with managed ownership and truthful process-only status. Affected adapter/scope/lifecycle fixtures and private build passed. | User performs authenticated tasks, approvals and changes on the final candidate; R5 requires matching migration/regression checks. Other providers remain experimental. |
| Distribution | R4 `16dc6fb` reviewed/integrated: arm64/macOS 27.0 Release settings, debugging entitlement removed; actual Developer ID signed package passes extraction, signatures and two embedded-runtime fixtures. Host observed 27.0.1. | Saved notary Keychain profile name, final-source rebuild/notarization/staple and install/upgrade acceptance (R4/R5). Prepared ZIP is explicitly unnotarized; Gatekeeper exit 3 is a release blocker. |

## Release gates

1. R1 permanent cleanup passes destructive-safety/restart tests and independent review. It refuses running, unmerged, unsaved or identity-changed workspaces, preserving sources and historical records.
2. R2/R3 backend repairs and supported-provider contracts are complete; no known release-blocking data-loss, wrong-repository, process-ownership or essential-workflow defect remains.
3. R4 produces the exact signed/notarized installable artifact with support/retention/privacy/install documentation. Supported OS metadata and architecture match the release scope; older compilation targets are not tested support claims.
4. R5 passes one matching final automated backend/migration gate, embedded-runtime checks and independent review, plus user-owned manual UI/provider/install acceptance. Known failures and unperformed checks stay explicit.
5. Publish only after an explicit user instruction, using that accepted artifact. No release date or readiness percentage is established by this document.

## Source, artifacts and history

Xcode Play uses current `main` with project-local `build/XcodePlay` derived data. `build/Current` is the older accepted A21 development artifact and must not be presented as the latest public candidate. Latest private Debug app is `build/R3Private/Build/Products/Debug/Atlas.app`; preparatory signed Release app is `build/R4Release/Build/Products/Release/Atlas.app`, packaged as `build/R4Package/Atlas-0.1.0-arm64-unnotarized.zip`. Neither was launched or promoted. Release source/settings are `16dc6fb`; ZIP SHA256 is `b056a91bcfc4e13e56a021ae59e04e860bb53ec1fcf8174f8082089fe71969b4`. R1 changes will require a new final candidate. The old C1 full gate passed at its earlier source; it is not a current candidate pass.

R2 Core discovered 122 tests: 121 passed and one legacy-capability archive test was skipped. R3 records two migration archive skips. These do not replace R5's required hash-verified migration/full regression gate. Original failures, including the R4 signing-style failure and first package's debugging entitlement, are preserved in the respective handoffs/evidence.

The [historical release ledger](RELEASE_STATUS_CAMPAIGN_ARCHIVE.md) preserves detailed candidate-specific build/package/native records and limitations. [C2](L05C2_HANDOFF.md), [A22](L08A22_HANDOFF.md) and [cleanup](L07A2_HANDOFF.md) preserve historical evidence; current [R1 boundary](R11_CLEANUP_BOUNDARY.md), [R2](R2_EVIDENCE_RECOVERY_HANDOFF.md), [R3](R3_CODEX_TERMINAL_HANDOFF.md) and [R4](R4_RELEASE_HANDOFF.md) handoffs record the bounded new checks and fresh reviews. Historical Intel/minimum-macOS and GUI research requirements do not expand the new release scope. Existing safety findings are not erased by reprioritization.

Intel, older macOS versions, Mac App Store, additional official providers, recovery copies, automatic cleanup, further diagram features and broad UI redesign are deferred. Backend correctness stays an agent responsibility; the user explicitly owns UI testing. Developer ID identity and notary-service metadata were checked without reading secrets. No publication, notarization upload or production launch occurred during this continuation.
