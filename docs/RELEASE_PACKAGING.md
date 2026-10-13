# Direct-download Release packaging

This is a build procedure, not a release-readiness claim. Cleanup implementation
and the historical candidate backend/migration gate and review passed within
their recorded scope. Current-source fixes and matching final checks, notarization
and user-owned install/UI/provider acceptance remain required by
[the worktable](WORKTABLE.md). Do not publish a preliminary ZIP.

The signed candidate recorded in [the R4 handoff](R4_RELEASE_HANDOFF.md) is
historical: it predates the October 12 wheel/UI/protocol changes. Preserve its
evidence, but freeze and verify a new matching Release candidate after the
[public-release review findings](PUBLIC_RELEASE_REVIEW_OCT12.md) are addressed.
Include dependency notices and curated user documentation before signing; the
existing bundles omit notices and copy internal development handoffs. Do not
notarize the old ZIP as though it contains the current source.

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
Check all three Mach-O executables (`Atlas`, `atlas-runtime` and `atlas-layout` in
`Contents/MacOS`) with `lipo -archs`. Check the bundle minimum OS/version, and run
the embedded runtime with disposable fixture data.

The layout helper `atlas-layout` (systems map, [SM02 handoff](SM02_LAYOUT_HELPER_HANDOFF.md))
is built by the second Run Script phase (`scripts/build-layout-helper.sh`). That phase
strips build-machine rpaths and signs the helper with the selected identity, the
hardened runtime and **only** `com.apple.security.cs.allow-jit`, from
`Helpers/AtlasLayout/atlas-layout.entitlements` (see
[the engine decision](LAYOUT_ENGINE_DECISION.md)). Verify the following:

- `codesign -dvv Contents/MacOS/atlas-layout` shows the Developer ID Application
  authority and the same team as the app, plus `flags=…runtime` and a secure
  `Timestamp=` (notarization requires all three on every nested executable).
- `codesign -d --entitlements - --xml Contents/MacOS/atlas-layout` lists exactly
  `com.apple.security.cs.allow-jit` = true. The app and `atlas-runtime` must still
  show no entitlements.
- `otool -l Contents/MacOS/atlas-layout` lists only the `/usr/lib/swift` and
  `@loader_path` rpaths.
- `Contents/Resources/elk/` contains `elk.bundled.js` with SHA-256
  `1222e44f953ce7746af23801e723708f8e6f436b8b377a6a5fc7552f34a307b3` (the helper
  refuses any other file), plus `LICENSE.md` (EPL-2.0) and `NOTICE.md`.
  `NOTICE.md` records the bundle's copyright lines, the source and the
  secondary-license statement.
- With fixture input only, run
  `ATLAS_LAYOUT_HELPER=<app>/Contents/MacOS/atlas-layout
  ATLAS_LAYOUT_ELK=<app>/Contents/Resources/elk/elk.bundled.js swift test --package-path Core
  --filter LayoutHelperClientTests` against the extracted app. It must pass.

Runtime crate notices (SM10.1 added the first deployment-file parser). The
release's dependency notices must carry these, with their license texts:

| Crate | Version | License | Why |
| --- | --- | --- | --- |
| `yaml-rust2` | 0.13.0 (pinned `=`, default features off) | MIT OR Apache-2.0 | Compose YAML events for the bounded tree in `Runtime/src/architecture/yaml.rs` |
| `arraydeque` | 0.5.1 | MIT/Apache-2.0 | `yaml-rust2` dependency |
| `hashlink` | 0.12.2 | MIT OR Apache-2.0 | `yaml-rust2` dependency |
| `hashbrown` | 0.17.1 | MIT OR Apache-2.0 | `hashlink` dependency |
| `foldhash` | 0.2.0 | Zlib | `hashbrown` dependency |

The technology catalog (`Runtime/src/architecture/catalog.rs`, catalog version 1)
is Atlas's own data: image repository names and product labels, no third-party
content.

Compilation/signature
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
