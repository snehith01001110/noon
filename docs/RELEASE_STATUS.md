# Atlas release status — October 10, 2026

The launch campaign is in progress. The current local build is a reviewed development checkpoint, not a public release. [The worktable](WORKTABLE.md) records the active source, artifact, review and next action; historical acceptance reports apply to their named candidates.

## Available behavior and its limits

| Area | Reviewed behavior | Remaining limits |
| --- | --- | --- |
| Projects and sessions | Committed local Git projects, isolated locked workspaces, retained session identities, exact creation baselines and terminal history; explicit session controls own process lifetime. | No automatic conversation attachment/resumption or execution after full Atlas termination. Navigation, pane controls and inspectors do not stop sessions. |
| Source diagram | Inspectable source groups and editable areas, grouping provenance, directed static relationships and located evidence. | Connections do not establish runtime calls, deployment architecture or successful builds. Unsupported inputs retain bounded inventory and explicit limits. See [language coverage](REPOSITORY_INDEXING_COVERAGE.md). |
| Workspace UI | Resizable, hideable and restorable panes, focus controls, search, selected details and saved layout. Bounded native acceptance and independent reviews passed. | Final candidate keyboard/accessibility and measured native interaction checks remain separate. Screenshots do not replace spoken VoiceOver acceptance. |
| Changes and merge | Diffs against the creation commit and explicit reviewed merge/recovery controls preserve workspace/session ownership. | A completed turn is not proof of passing tests or task completion. Broader provider/version/policy coverage is not inferred from fixture tests. |
| Finished workspaces | Reviewed lifecycle controls and read-only cleanup preview; immutable internal cleanup intent/journal validation is accepted for its bounded no-effect contract. | Actual filesystem removal/recoverable archival, interrupted-operation recovery and native cleanup confirmation remain unfinished. The archive-versus-permanent-deletion product question is pending. |
| Providers | Installed terminal providers and conservative version-scoped activity adapters; normal user permissions are retained. | Installed Codex 0.162.0 currently uses terminal-only fallback; observed activity is pinned to the tested contract. New authenticated provider runs are not established by demos or installation discovery. |

## Build and distribution evidence

| Check | Actual evidence | Acceptance boundary |
| --- | --- | --- |
| Current development checkpoint | Accepted atomic presentation persistence `431d60c`, including private launch configuration `3d80484` and journal `84be0b3`, integrated locally at `cf10885`; default Debug build in `build/Current`, runtime `fcbe0f23…`; all four binary hashes and deep strict signature verified. The prior checkpoint is preserved. | Current was not executable-launched during this delivery. The separately recorded historical Current CLI boundary event remains in the worktable. No public distribution claim. |
| Combined private launch configuration | Accepted `3d80484`, 345 source files/modes; parent and fresh reviewer original full 1,207, signed runtime 367 and signed Core 113 checks each passed. Independent optimized QA 20 and strict checks passed; FINAL review has no required findings. | Integrated into Current after fresh acceptance. Private data selection alone does not establish complete native isolation. |
| Matching atomic presentation persistence | Accepted `431d60c`, source/modes350; parent and fresh reviewer original full1,210/signed367/Core116 each passed. Independent optimized ordinary/guarded persistence, atomic visibility and failed-commit preservation passed; no required findings. | Integrated into Current. Same-directory replacement, private600 mode and failure preservation accepted; full power-loss/directory-fsync durability and killed-writer stale-stage scavenging not claimed. |
| Matching B1 universal Release preparation | Exact `431d60c` Atlas/runtime arm64+x86_64, minimum14.0/SDK27, ad-hoc hardened signatures. Actual embedded Release CLI59 and optimized Core116 passed; extracted ZIP65 bytes/modes/symlinks and signature verified. | Preparation only: native GUI/install-upgrade, Intel/minimum-OS execution and distribution signing remain pending. Older packages are separate source checkpoints. |
| Matching private Release compilation | Frozen `3d80484`, ARM64, declared minimum macOS 14.0, SDK 27, ad-hoc hardened signature; independent read-only artifact inspection passed. Actual private embedded Release protocol/shutdown checks passed 59 tests. | Release app GUI not launched; Release cleanup suite not rerun or claimed here. Compiler settings do not establish minimum-OS or Intel execution. |
| Matching universal Release preparation | Accepted source `3d80484`, actual Atlas/runtime each arm64+x86_64, minimum 14.0/SDK 27; fresh artifact review passed. Parent and reviewer each passed 59 native ARM64 runtime checks; parent optimized Swift Release transport passed 113. ZIP preserved 62 entries; installed-runtime/C2 history roundtrip passed three phases. | No Intel or minimum-OS execution, native Release GUI, final install/upgrade or notarization acceptance. Previous source checkpoint; no whole-app substitution for B1. See [L10.C handoff](L10C_HANDOFF.md). |
| Local Release package | Private ARM64 ZIP extraction preserved all 62 bundle entries, contents, modes and symlinks; extracted signature verified. | Local unregistered installation only. Not a final public package, notarization result, native install/upgrade acceptance or LaunchServices test. |
| Native isolation prerequisites | Private data configuration avoids the support-directory lookup and legacy defaults. Host probes verified a contained file-write boundary, symlink/child denial and blocked preferences-service lookups. | Owned atomic JSON persistence and finite offline URLCache fresh-process positive/negative controls passed. Standard preferences remain memory-only under service denial; hidden-window frame controls are bounded probes. Actual guarded Atlas GUI/cache/restoration and independent guard-entry method review remain pending. |

Matching B1 evidence is in `build/L10B1Evidence/` and `build/L10B1ReviewEvidence/`; earlier evidence is in `build/L10A2Evidence/`, `build/L10A2ReviewEvidence/`, `build/L10CEvidence/` and `build/L10CReviewEvidence/`; the [L10.A handoff](L10A_HANDOFF.md) distinguishes original runs, source-level controls and preparations. Earlier universal Release evidence applies to an older source and is not substituted for the current candidate. This host could not execute a known-empty Intel fixture; Intel and minimum macOS execution remain unverified. Signing/notarization credentials and external release authorization have not been supplied or exercised.

## Remaining launch work

- Settle and implement the finished-workspace cleanup contract, then verify recovery and native confirmation independently.
- Prove private native preferences/cache/restoration isolation; bounded launch-configuration review is complete.
- Run final native flows with live-session continuity, keyboard/accessibility and measured interaction/performance evidence.
- Complete applicable authenticated provider checks and human spoken VoiceOver acceptance.
- Verify the final Release candidate's architectures, supported operating systems, installation/upgrade/recovery and distribution signing/notarization.
- Run the final candidate regression/review and keep support documentation aligned with final acceptance. The README now describes the accepted grouping, source connections, merge and layout behavior conservatively.

Nothing has been pushed, published or authorized for production launch by this record.
