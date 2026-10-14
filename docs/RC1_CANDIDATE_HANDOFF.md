# Release candidate 1 — evidence (October 14)

This records the first release candidate after the systems-map Stage 8 work
(SM19–SM27). It is not a release-ready claim. Developer ID signing,
notarization and the user's acceptance are still to come (see "Not done").

## Identity

- **Source:** `f6f189f` (main). The app was built from this commit.
- **After it:** one commit, `Test harness: a Release app bundle's runtime
  counts as release`, changes only `scripts/test_architecture_worker.py`'s
  release detection. No shipped code.
- **Artifact:** `build/RC1/Release/Build/Products/Release/Atlas.app`, built
  into a new, empty derived-data folder:
  ```sh
  xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Release \
    -derivedDataPath build/RC1/Release -destination 'platform=macOS,arch=arm64' \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
  ```
- **Signing:** ad hoc (`-`). The Developer ID build is the same command with
  the identity and team from `docs/RELEASE_PACKAGING.md`. It is left for when
  the user is at the Mac, since it may ask for Keychain access.
- **ZIP:** `build/RC1/Atlas-0.1.0-arm64-adhoc.zip`, SHA-256
  `af4fc64ff2156913dee5f5b76c582ed4420368382daff7757756cacca313a997`. Its
  extraction is byte-identical, and its signature verifies.

## Backend regression

- **`scripts/verify.sh`** on the frozen candidate: `build/RC1/verify.log`,
  30 min.
  - **The one failure:** it stopped at `architecture_projection_fixtures.py
    --check`, because the FastAPI projection fixture had been stale since
    SM22's oracle facts.
  - **The fix:** the fixture was regenerated (one line, commit `1ebecf6`).
  - **The rest:** Core 234 and the steps after the check then passed
    (`build/RC1/verify-rest.log`).
  - **Before the stop, every suite passed:**
    - Rust 341, the vendored ISO crate 171, Clippy and fmt;
    - the 33 Python test suites, the SM27 oracles and the layout helper (18);
    - Core 234, the notices check, the vectors and the oracle shapes.
- **The layout helper's warning fix** (`f6f189f`, behavior-identical): the
  helper's 18 tests pass after it.

## Artifact checks (`build/RC1/inspect.txt`, `build/RC1/embedded.txt`)

- **`codesign --verify --deep --strict`:** ok.
- **Architectures:** `Atlas`, `atlas-runtime` and `atlas-layout` are arm64
  only.
- **Entitlements and flags:**
  - the app and the runtime have none;
  - the helper has exactly `com.apple.security.cs.allow-jit`;
  - all three have the hardened runtime flag;
  - no `get-task-allow`.
- **Info.plist:** minimum macOS 27.0, version 0.1.0 (1),
  `dev.thenoonlight.atlas`.
- **Resources:** exactly `ATLAS_HELP.md`, `AppIcon.icns`, `Assets.car`,
  `MAP_GUIDE.md`, `SwiftTerm_SwiftTerm.bundle`, `THIRD_PARTY_NOTICES.md` and
  `elk/`.
  - `elk/` holds `LICENSE.md`, `NOTICE.md` and `elk.bundled.js`, at the pinned
    SHA-256 `1222e44f…b3`.
- **Helper rpaths:** `/usr/lib/swift` and `@loader_path` only.
- **Build warnings:** none from Atlas's own code; only the vendored
  SwiftTerm's remain.
- **The embedded helper:** Core `LayoutHelperClientTests` (10) pass.
- **The embedded runtime, with disposable data:**
  - the runtime suite passes;
  - the architecture protocol, worker, refresh, determinism and task-context
    suites pass, with the debug-only failure-hook tests skipped.
- **The size:** 40 MB.

## Not done (gates)

- **Developer ID signing:** the user is at the Mac (Keychain).
- **Notarization and stapling:** the user's `notarytool` Keychain profile
  name is needed. Never ask for passwords.
- **The user's acceptance:** the UI checklist (including Stage 8's map
  items), real Claude Code and Codex tasks, and the downloaded install and
  upgrade.
- **The independent release review** of this candidate.
- **Publication:** only on the user's explicit instruction.
