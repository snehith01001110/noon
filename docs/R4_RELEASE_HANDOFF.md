# R4 — Developer ID Release preparation

Post-checkpoint UI change: reviewed mouse-wheel zoom `e0ff5c9` is on local main.
The frozen Release artifact below predates that fix. Rebuild the signed candidate
after the UI feedback batch before notarization; [handoff](MOUSE_WHEEL_ZOOM_HANDOFF.md).

Public release is still blocked by notarization and user-owned acceptance.
The final backend/migration gate and independent candidate review passed.
This checkpoint prepares a package; it does not complete R4/R5 or authorize publication.

## Source and artifact

Current reviewed candidate: shipping source `907484b`, frozen documentation
checkpoint `8944784`, Developer ID Release app
`build/R4Release/Build/Products/Release/Atlas.app`, ZIP
`build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`, SHA256
`4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`.
Evidence is `build/R4FinalEvidence/package-docs.json`: strict app/extracted
signature verification, all 86 entries' bytes/modes/links equality, frozen bundled
docs, Developer ID team/hardened runtime/timestamps, arm64/min27.0 and no enabled
debugging entitlement passed. Independent candidate review and artifact addendum
passed under `build/R5Review`. The runtime CDHash is unchanged by the resource
refresh. [R5 handoff](R5_CANDIDATE_HANDOFF.md) records source-bound backend checks,
exact launch paths and exclusions. No notarization upload/receipt/staple exists;
saved profile name is pending. Exact-artifact Gatekeeper exits 3 (Unnotarized
Developer ID), stapler exits 65 (no ticket). Later backlog/checklist ledger edits
do not require another build or gate for this frozen candidate.

The earlier `f8cb02…908c740` 84-entry ZIP remains historical evidence.

The older `16dc6fb` ZIP/evidence below are preserved historical preparation.

Shipping source/settings are reviewed and integrated main `16dc6fb`, based on
R3 `41809ce`. This R4 change sets Release
to arm64/macOS 27.0 and disables injected base debugging entitlements; Debug is
unchanged. The supported/tested host is 27.0.1. Signing identity/team stay local
command-line settings. [The packaging procedure](RELEASE_PACKAGING.md) records
reproducible build/inspection/notarization steps without storing credentials.

Prepared artifact: `build/R4Package/Atlas-0.1.0-arm64-unnotarized.zip`.
Bundle: `build/R4Release/Build/Products/Release/Atlas.app`.
ZIP SHA256: `b056a91bcfc4e13e56a021ae59e04e860bb53ec1fcf8174f8082089fe71969b4`.
Evidence: `build/R4Evidence/`.

## Actual results and failure disposition

- Valid Developer ID Application identity was found locally. No secret was read
  or printed; a metadata-only notary-service Keychain lookup found no item in
  the default search. This does not prove no other profile exists; its name is
  still needed before notarization.
- First Developer ID build failed with a SwiftTerm resource-bundle automatic/
  manual signing conflict (exit 65). Explicit global `CODE_SIGN_STYLE=Manual`
  corrected it; `release-build-manual.log` ended BUILD SUCCEEDED, exit 0.
- That first package retained `get-task-allow=true`. The initial reader also
  mistakenly treated codesign's text entitlement display as XML and failed.
  Inspecting the actual output identified the debugging entitlement. Original
  package, extracted app and logs remain under `prior-debug-*`; they are not the
  current prepared package. The project fix disables injection for Release.
- Corrected source/settings build ended BUILD SUCCEEDED, exit 0. XML entitlement
  inspection shows no entitlements for the app/runtime (no enabled debugging
  entitlement). App and runtime are arm64, Developer ID signed with hardened
  runtime and secure timestamps; bundle minimum OS is 27.0.
- Strict/deep/all-architecture signature verification passed. ZIP extraction
  matches all 80 relative entries, file bytes, modes and links; extracted
  signature verification passed. Package report is `package.json`.
- Corrected extracted runtime passed the literal Codex terminal/scope/input/
  stop/restart fixture and inactive project removal with live-task refusal,
  source/history/output/workspace retention (two checks, exits 0). Prior package
  independently passed the same two checks; those did not waive its entitlement
  defect.
- Gatekeeper assessment of the corrected extracted app exits 3, explicitly
  **Unnotarized Developer ID**. The earlier stapler check exited 65 because no
  ticket exists. No notarization upload, Accepted receipt or staple is claimed.

## Review and remaining work

Standing user-declared GPT-6.1 Sol / High campaign override applies; parent model/
effort selection is unverified. Fresh no-history Sol / High source/artifact review
passed for frozen `16dc6fb`, with no findings; report: `build/R4Review/review.md`.
The reviewer independently checked a new extraction, all 80 entries, signatures,
architecture/minimum OS and absent debugging entitlements. Integrated locally into
main. This does not complete R4/R5. No full suite
or UI test was added for a two-setting release configuration change; the build,
metadata/signature/entitlement and extracted-runtime checks directly exercise it.

Obtain the existing notarization Keychain
profile name when needed, then notarize/staple/repackage the final candidate.
Preserve current private artifacts and historical evidence. R1 boundary A and
cleanup are reviewed/integrated; matching R5 backend/migration regression passed.
R3 authenticated provider checks and R5 UI/install acceptance remain pending.
No production launch/session interruption, push or publication occurred.

## Documentation resource checkpoint

The resource-only refresh is complete and independently reviewed; use the
canonical 86-entry artifact above for notarization. Preserve prior artifacts and
source-bound evidence. Never infer notarization or manual acceptance from a
resource/signature refresh. [Morning release checks](MORNING_RELEASE_CHECKLIST.md)
list the prepared disposable fixtures and remaining user actions.
