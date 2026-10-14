# UI5 — identity, help and notices: handoff

**Result:** Atlas has an app icon, an About panel with credits, a Help menu,
and the third-party license notices. It ships only user documentation instead
of the repository's internal handoffs.

## What changed

- **App icon:**
  - `Atlas/Assets.xcassets/AppIcon.appiconset`: a dark squircle with a small
    systems map (four nodes and their links) in the theme's blue, green and
    purple, all 10 macOS sizes;
  - rendered by `scripts/render-app-icon.swift`;
  - `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` on both app configurations.
- **About Atlas** (`AtlasAbout`): the standard panel with a one-line
  description and credits (SwiftTerm, ELK, the Rust crates), pointing to the
  notices.
- **Help menu:**
  - Atlas Help (⌘?) opens the bundled user guide;
  - What the Map Understands opens the support matrix;
  - Third-Party Notices.

  The toolbar's "Open documentation" is now "Atlas Help".
- **Notices:**
  - `THIRD_PARTY_NOTICES.md`, from `scripts/generate-notices.py`: 111
    components, namely every crate the runtime links for Apple Silicon
    (normal dependencies from the locked graph), SwiftTerm and elkjs;
  - each component's own license and notice files, with identical texts
    printed once;
  - five crates publish no license file; they get the MIT text with their
    manifest's authors;
  - `verify.sh` runs `--check`.
- **Bundled documents:** `RELEASE_USER_GUIDE.md`, `MAP_SUPPORT_MATRIX.md` and
  `THIRD_PARTY_NOTICES.md` are individual resources, replacing the README and
  the whole `docs` folder.
  - The guide's links to internal documents were replaced with the facts
    (tested provider versions and behavior, and where Help describes the map
    and notices).
  - `RELEASE_PACKAGING.md` is updated.

## Checks

- The private Debug build succeeds. The bundle holds `AppIcon.icns`,
  `Assets.car`, the three documents, `elk/` and SwiftTerm's bundle.
  `CFBundleIconName` and `CFBundleIconFile` are `AppIcon`.
- `generate-notices.py --check` passes.
- No Swift logic changed beyond menu commands and the document opener.

## User checks (pending)

- The icon in the Dock and Finder.
- About Atlas.
- Each Help item opens its document.

## Review

REVIEW_PENDING
