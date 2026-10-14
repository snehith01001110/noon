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
  - What the Map Understands opens the user-facing map guide
    (`docs/MAP_GUIDE.md`);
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

One light fresh review of `1e6b147` found the code and project file sound
(`plutil` OK; the shipped crate set matches `cargo tree -e normal` exactly)
and 3 majors, all repaired:

1. **Nested license texts were missing:**
   - tree-sitter's `src/unicode/LICENSE` (ICU, for UTF-8/16 macros compiled
     from `lib.c`);
   - regex-syntax's `src/unicode_tables/LICENSE-UNICODE`.

   - **Now:** both are included through an explicit `NESTED` map. `--check`
     fails on any shipped crate's nested license, copying or notice file that
     is neither included nor in `NOT_SHIPPED` (SQLCipher's, which is not
     built).
   - The MIT fallback asserts that MIT is offered.
2. **The provider paragraph overclaimed.**
   - **Now:** "checked" (installed versions plus fixtures; no authenticated
     task yet).
   - Any Claude Code version gets the same launch and observation, untested
     beyond 2.1.296.
   - Codex 0.160.0 uses hooks.
   - Plain terminal applies to other Codex versions, custom commands and
     other agents.
   - The setup sentence is out of the list.
3. **The bundled map document was the engineering report.**
   - **Now:** a new user-facing `docs/MAP_GUIDE.md` is bundled. It covers
     reading the map (cards, solid code-proven and dashed configured arrows,
     lenses, opening, Back, panning, outline, Find, inspector evidence,
     coverage), what it understands, its limits, speed in plain terms, and
     what each incomplete state means.
   - `MAP_SUPPORT_MATRIX.md` stays as the engineering record.

**Minor findings, also fixed:**
- `AtlasAbout` is `@MainActor`: there are no new warnings.
- The About text names Help → Third-Party Notices.
- The packaging guide requires a new, empty derived-data folder and an `ls`
  check of the resources.
- The dead view's "Open project documentation" label now says "Atlas Help".

**After:**
- A clean build into a new derived-data folder.
- Resources: exactly `AppIcon.icns`, `Assets.car`, `MAP_GUIDE.md`,
  `RELEASE_USER_GUIDE.md`, `THIRD_PARTY_NOTICES.md`, `elk/` and SwiftTerm's
  bundle.
- Codesign is OK, and `--check` passes.

**Confirmation:** **PASS**, with no new blockers or majors.

Its one small note, that the MIT check accepted `MIT-0`, was applied
afterwards: MIT is now matched as a whole word.

**Integrated:** merge `MERGE_UI5`.
