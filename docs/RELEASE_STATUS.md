# Atlas release status

**Not release-ready yet.** The user-approved target is a public, limited-feature release: Apple Silicon, the macOS baseline running on the user's Mac (observed 27.0.1), Claude Code and Codex, safe confirmed permanent workspace cleanup, and a signed/notarized direct download. Maintain compatibility with future macOS versions as they become available; do not claim they have been tested already. [The worktable](WORKTABLE.md) is the authoritative backlog.

## Current candidate (October 14)

**RC1**, built from `f6f189f`. [Evidence](RC1_CANDIDATE_HANDOFF.md).
- **Checks:** the full backend regression passed, and the ad-hoc-signed
  Release artifact was checked.
- **Independent release review:** PASS within the backend, source and
  artifact scope.
- **Still needed:** a Developer ID build (with the user at the Mac),
  notarization (the user's `notarytool` profile name), the user's UI,
  provider and install acceptance, and an explicit publication instruction.
- **Since the October 12 review:**
  - **the launch timeout:** it is contained and no longer reproduces (UI1);
  - **missing tools:** they are detected, with Rescan (UI2);
  - **notices and the icon:** they ship (UI5);
  - **the map:** Stage 8 (SM19–SM27) is integrated.

## What exists today

| Area | Current evidence | Remaining release work |
| --- | --- | --- |
| Projects, sessions, ISO, terminals, diff/merge | Existing bounded lifecycle/identity/recovery/merge checks and independent reviews; reviewed C2 source `277949b` is on local main. | Matching backend/migration/retention gate passed. User workflow acceptance remains; fix any newly demonstrated blocker. |
| Chat/removal/map usability | C2 private Debug/signature, Core122 with no skips, five targeted runtime checks and fresh source review passed. Removed chats disappear; inactive history no longer blocks project removal; composer, click targets, dragging/pan/packing changes implemented. SM13 later removed group dragging and the area editor: the systems map is laid out automatically, and dragging pans. | User tests the actual UI. Removing a chat/project does not reclaim its workspace disk space. |
| Cleanup | R1 `907484b` reviewed/integrated: original confirmation, fixed-manifest removal, durable interruption status and File → Workspace Cleanup. Eight repaired embedded-runtime checks and Rust159 passed; required parent/admin evidence repairs independently reproduced passing. | User accepts usability on disposable fixtures. Boundary A requires external editors/processes closed until completion. Source/branches/history and locked Git/ISO registration stay retained; no automatic retry/GC or recovery copy. |
| Systems map support and limits | SM17 measured nine repositories. The map automatically uses the larger measured reading profile (512 MiB of text, 250,000 files, 8 MiB per file), with measured times and memory in the [support matrix](MAP_SUPPORT_MATRIX.md). All connections show across the whole repository; the header no longer asks users to configure filters or reading. Analyzer-specific parsing limits remain visible in coverage. Stage 8 added Python imports, Swift type references, remote Swift packages, lazy JavaScript imports, Cloudflare Workers, standalone Dockerfiles and Supabase. | Pan/zoom, keyboard, VoiceOver, the minimum window, the comprehension check and the Stage 8 items in the UI checklist are the user's. |
| Expired map relationship evidence | R2 `820d4d4`, integrated by `53e1b3a`, reuses repaired A22 source with current C2; recovery/race/cache/runtime controls, private build and fresh source review passed. | User-owned current UI acceptance; matching R5 backend checks passed. Old A22 branch/evidence retained; no Shell34 GUI pipeline restart. |
| Providers | Version checks are minimums (the user's October 14 decision): Codex 0.160.0 or later while its help keeps Atlas's options, with structured activity whenever its hooks are stable and trusted once; Claude Code has no launch gate. Installed and discovered: Claude Code 2.1.299, Codex 0.162.1. | The user performs authenticated tasks, approvals and changes with both on the final candidate. Other providers remain experimental. |
| Distribution | RC1 (`f6f189f`): an ad-hoc-signed arm64, macOS 27.0 Release app and ZIP. Its architectures, entitlements (only the helper's `allow-jit`), hardened runtime, curated resources and notices are checked, the embedded runtime and helper suites pass, and the independent review passed. The older R4 Developer ID candidate (`907484b`) is historical. | A Developer ID build, notarization and stapling, then the install, upgrade and UI acceptance on that exact artifact. |

## Release gates

October 12 release-focus continuation repaired the inspection timeout blocker at
`2d6b37a`, independently reviewed and integrated on local main. Full affected
Core build/tests passed **129 with no skips**; two real disposable Shell sessions
remain interactive through delayed inspection replies and retain identities/output
on restart. A matching private Debug app build and strict signature passed.
[Evidence and limits](R2_INSPECTION_TIMEOUT_HANDOFF.md). The original provider-launch
and slow Git/map causes still need diagnosis and acceptance; this is not a new
notarized Release artifact. The separate indexing agent owns systems-map work.

October 12 [public-release review](PUBLIC_RELEASE_REVIEW_OCT12.md) found a
historical source blocker: ordinary inspection timeouts closed the shared runtime
and stopped its owned sessions. That consequence is repaired as recorded above. The original real-provider/map failure causes remain
unresolved. Missing packaged dependency notices, clean-machine prerequisites,
current-provider acceptance and a newly frozen candidate also need completion.
Earlier source/artifact passes do not dispose of these new findings.

October 12 UI revision `b4e3b0e` is reviewed/integrated: native controls/typography,
map framing and deselection, Escape, Return/IME-safe task entry and explicit legacy
folder confirmation. Matching private build/signature, affected Core/model/identity/
PTY checks and bounded UI inspection pass; user aesthetic/provider acceptance remains.
[Evidence and limits](UI_REVISION_OCT12.md). This changes source/protocol relative to
the historical candidate below; freeze and verify a new matching Release candidate.


Reviewed mouse-wheel zoom `e0ff5c9` has a passing private Debug build/signature
and source review. Trackpad scroll still pans; physical wheel acceptance remains
pending. The signed Release ZIP below predates this UI fix and must be rebuilt
after the feedback batch before notarization. [Details](MOUSE_WHEEL_ZOOM_HANDOFF.md).

October 12 authorized agent UI pass: [results and handoff](R5_UI_ACCEPTANCE_HANDOFF.md).
Removal, full-row project clicks, map scroll/drag/zoom and incomplete-workspace
cleanup refusal were exercised in the private Debug app. A real Claude GUI launch
timed out and disconnected its runtime; restart recovered it. This needs user
reproduction/disposition before release. Synthetic backend checks do not accept
that provider flow. No full UI or authenticated-provider acceptance is claimed.

1. R1 permanent cleanup passes destructive-safety/restart tests and independent review. It refuses running, unmerged, unsaved or identity-changed workspaces, preserving sources and historical records.
2. Required outcome: R2/R3 repairs and supported-provider contracts are accepted with no open data-loss, wrong-repository, process-ownership or essential-workflow blocker. This gate is currently open because of the timeout/session-shutdown finding and pending real-provider acceptance.
3. R4 produces the exact signed/notarized installable artifact with support/retention/privacy/install documentation. Supported OS metadata and architecture match the release scope; older compilation targets are not tested support claims.
4. R5 passes one matching final automated backend/migration gate, embedded-runtime checks and independent review, plus user-owned manual UI/provider/install acceptance. Known failures and unperformed checks stay explicit.
5. Publish only after an explicit user instruction, using that accepted artifact. No release date or readiness percentage is established by this document.

## Source, artifacts and history

Xcode Play uses current `main` with project-local `build/XcodePlay` derived data. `build/Current` is older accepted A21 and is not the latest candidate. Latest private Debug app is `build/UIRevision/DerivedData/Build/Products/Debug/Atlas.app` (separate identity/data, closed after checks); previous private app is `build/R1Private/Build/Products/Debug/Atlas.app`; matching signed Release app is `build/R4Release/Build/Products/Release/Atlas.app`, packaged as `build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`. The new private UI build was launched only against disposable fixtures and closed; the signed Release app and Current were not launched or promoted. That historical package contains shipping code `907484b`, frozen package/documentation source `8944784`; ZIP SHA256 is `4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`. Later backlog/checklist changes do not change this artifact or invalidate its backend evidence. Historical R4 source `16dc6fb` ZIP stays in `build/R4Package`; its earlier Gatekeeper exit 3 did not establish readiness. The matching R5 backend gate and bounded fresh candidate review passed: Rust159, ISO249 with four inherited opt-in stress ignores, Core123 with no skips, Python616 across 29 scripts with no skips, four model scripts and one pure Terminal transport check. Twenty required archives were hash-verified. Earlier full gates and skipped migration tests do not substitute for completion of this candidate's gate.

R2 Core discovered 122 tests: 121 passed and one legacy-capability archive test was skipped. R3 records two migration archive skips. These do not replace R5's required hash-verified migration/full regression gate. Original failures, including the R4 signing-style failure and first package's debugging entitlement, are preserved in the respective handoffs/evidence.

The [historical release ledger](RELEASE_STATUS_CAMPAIGN_ARCHIVE.md) preserves detailed candidate-specific build/package/native records and limitations. [C2](L05C2_HANDOFF.md), [A22](L08A22_HANDOFF.md) and [cleanup](L07A2_HANDOFF.md) preserve historical evidence; current [R1 boundary](R11_CLEANUP_BOUNDARY.md), [R2](R2_EVIDENCE_RECOVERY_HANDOFF.md), [R3](R3_CODEX_TERMINAL_HANDOFF.md) and [R4](R4_RELEASE_HANDOFF.md) handoffs record the bounded new checks and fresh reviews. Historical Intel/minimum-macOS and GUI research requirements do not expand the new release scope. Existing safety findings are not erased by reprioritization.

Intel, older macOS versions, Mac App Store, additional official providers, recovery copies, automatic cleanup, further diagram features and additional redesign beyond the integrated October 12 revision are deferred. Backend correctness stays an agent responsibility; the user explicitly owns UI testing. Developer ID identity and notary-service metadata were checked without reading secrets. No publication, notarization upload or production launch occurred during this continuation.

The [morning acceptance checklist](MORNING_RELEASE_CHECKLIST.md) provides prepared disposable provider/map/cleanup repositories and exact prompts. The user has returned; manual acceptance and the notarization profile name remain pending. [Draft release notes](RELEASE_USER_GUIDE.md#010-release-notes--draft-for-publication) are prepared; final download/checksum/support details await the accepted artifact and publication instruction.
