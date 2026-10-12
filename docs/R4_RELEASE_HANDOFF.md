# R4 — Developer ID Release preparation

Public release is still blocked by cleanup, notarization, the final backend/
migration gate and user-owned acceptance. This checkpoint prepares a package;
it does not complete R4/R5 or authorize publication.

## Source and artifact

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
Preserve current private artifacts and historical evidence. R1's external-writer
answer is still pending; R3 authenticated provider checks and R5 UI/install/
migration/final regression remain pending. No production launch/session
interruption, push or publication occurred.
