# Atlas release status

**Not release-ready yet.** The user-approved target is a public, limited-feature release: Apple Silicon, the macOS baseline running on the user's Mac (observed 27.0.1), Claude Code and Codex, safe confirmed permanent workspace cleanup, and a signed/notarized direct download. Maintain compatibility with future macOS versions as they become available; do not claim they have been tested already. [The worktable](WORKTABLE.md) is the authoritative backlog.

## What exists today

| Area | Current evidence | Remaining release work |
| --- | --- | --- |
| Projects, sessions, ISO, terminals, diff/merge | Existing bounded lifecycle/identity/recovery/merge checks and independent reviews; reviewed C2 source `277949b` is on local main. | Resolve any candidate-specific failures; final integration/migration/retention pass and user workflow acceptance. |
| Chat/removal/map usability | C2 private Debug/signature, Core122 with no skips, five targeted runtime checks and fresh source review passed. Removed chats disappear; inactive history no longer blocks project removal; composer, click targets, dragging/pan/packing changes implemented. | User tests the actual UI. Removing a chat/project does not reclaim its workspace disk space. |
| Cleanup | Read-only preview and internal no-effect journal/ownership slices are accepted. | Actual permanent deletion, interruption recovery and minimal usable cleanup control are unfinished. Old A2.2 destructive design had real safety findings; user policy selection does not clear them. This is the largest new implementation blocker (R1). |
| Expired map relationship evidence | A22 `dd981744` has extensive passing source/model/backend and historical native evidence on its retained branch. | Integrate with current main/C2 and get source review of the combined change (R2). User handles current UI acceptance; no old Shell34 GUI pipeline restart. |
| Providers | Installed-provider/terminal infrastructure and conservative activity adapters exist. | Official Claude/Codex support requires exact tested-version contracts and actual authenticated user checks on the candidate (R3/R5). Other providers remain experimental. |
| Distribution | Prior development/universal package preparations apply to their original commits; user says Developer ID signing/notarization already works on this Mac. | Final Apple Silicon Release package, signing/notarization receipts, install/upgrade preservation and downloaded-app acceptance (R4/R5). The project still uses ad-hoc signing by default; membership alone is not final-artifact acceptance. |

## Release gates

1. R1 permanent cleanup passes destructive-safety/restart tests and independent review. It refuses running, unmerged, unsaved or identity-changed workspaces, preserving sources and historical records.
2. R2/R3 backend repairs and supported-provider contracts are complete; no known release-blocking data-loss, wrong-repository, process-ownership or essential-workflow defect remains.
3. R4 produces the exact signed/notarized installable artifact with support/retention/privacy/install documentation. Supported OS metadata and architecture match the release scope; older compilation targets are not tested support claims.
4. R5 passes one matching final automated backend/migration gate, embedded-runtime checks and independent review, plus user-owned manual UI/provider/install acceptance. Known failures and unperformed checks stay explicit.
5. Publish only after an explicit user instruction, using that accepted artifact. No release date or readiness percentage is established by this document.

## Source, artifacts and history

Xcode Play uses current `main` with project-local `build/XcodePlay` derived data. `build/Current` is the older accepted A21 development artifact and must not be presented as the latest public candidate. The C2 private app is under `build/L05C1Private`; none was launched for the latest usability work. The old C1 full gate passed at its earlier source; it is not a full C2/candidate pass.

The [historical release ledger](RELEASE_STATUS_CAMPAIGN_ARCHIVE.md) preserves detailed candidate-specific build/package/native records and limitations. [C2](L05C2_HANDOFF.md), [A22](L08A22_HANDOFF.md) and [cleanup](L07A2_HANDOFF.md) preserve the implementation evidence. Historical Intel/minimum-macOS and GUI research requirements do not expand the new release scope. Existing safety findings are not erased by reprioritization.

Intel, older macOS versions, Mac App Store, additional official providers, recovery copies, automatic cleanup, further diagram features and broad UI redesign are deferred. Backend correctness stays an agent responsibility; the user explicitly owns UI testing. No publication, credential inspection or production launch occurred during backlog revision.
