# Direct-download Release packaging

This is a build procedure, not a release-readiness claim. Cleanup implementation,
the final backend/migration gate and independent candidate review have passed.
Notarization and user-owned install/UI/provider acceptance remain required by
[the worktable](WORKTABLE.md). Do not publish a preliminary ZIP.

The current signed candidate is already built and independently reviewed; use
the exact frozen ZIP recorded in [the R4 handoff](R4_RELEASE_HANDOFF.md) for
notarization. The build instructions below are for a source change or an identified
packaging defect, not a reason to rebuild an unchanged candidate.

The public Release settings select arm64 and macOS 27.0 minimum; the current
tested host is 27.0.1. They disable injected base debugging entitlements while
keeping hardened runtime enabled. This does not pre-verify future OS versions.
Debug remains a local development build. Signing credentials are local, not
committed; an ad-hoc default identity is not suitable for public distribution.

## Build and inspect

Set `ATLAS_SIGNING_IDENTITY` to the available Developer ID Application identity
and `ATLAS_DEVELOPER_TEAM` to its team. Build into a separate directory:

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Release \
  -derivedDataPath build/ReleaseCandidate -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$ATLAS_SIGNING_IDENTITY" \
  DEVELOPMENT_TEAM="$ATLAS_DEVELOPER_TEAM" OTHER_CODE_SIGN_FLAGS=--timestamp build
```

The global manual style avoids SwiftTerm's resource-bundle automatic-signing
conflict with a Developer ID override. The embedded runtime inherits the selected
identity through the existing build phase. Keep all failures and their corrected
commands in the candidate evidence.

Verify the whole app with `codesign --verify --deep --strict --all-architectures`.
Inspect the app and runtime signatures for Developer ID authority, matching team,
hardened runtime and secure timestamps. Inspect entitlements in XML using
`codesign -d --entitlements - --xml <app>`: `get-task-allow` must not be true.
Check both Mach-O executables with `lipo -archs`, the bundle minimum OS/version,
and the embedded runtime with disposable fixture data. Compilation/signature
verification does not establish notarization or app UI acceptance.

Use `ditto -c -k --sequesterRsrc --keepParent <app> <zip>` to package. Extract to a
separate directory with `ditto -x -k`; compare file bytes, modes and links, verify
the extracted signature, and run focused embedded-runtime checks. Keep the ZIP
hash/source commit and actual results in the handoff. These CLI checks do not
open the app or change a user's existing installation.

## Notarize the final candidate

Use the user's existing `notarytool` Keychain profile name; do not request
passwords in chat or guess a profile. With `ATLAS_NOTARY_PROFILE` set locally:

```sh
xcrun notarytool submit <zip> --keychain-profile "$ATLAS_NOTARY_PROFILE" --wait
xcrun stapler staple <app>
xcrun stapler validate <app>
spctl --assess --type execute --verbose=2 <app>
```

Require an **Accepted** submission and retain its receipt/log. If rejected,
inspect the notary log and repair the identified issue. Package the stapled app
again, recheck extraction/signatures and record the final ZIP hash. Do not label
an unnotarized ZIP as install-ready or bypass Gatekeeper to claim acceptance.
Apple's [notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
requires hardened runtime, a secure signing timestamp and no enabled debugging
entitlement; notarization and stapling are distinct from signing.

The user checks downloaded installation, prior-data upgrade, app/provider/UI
behavior and core controls on the final matching candidate. Publication needs
their explicit instruction after the release gates pass.
