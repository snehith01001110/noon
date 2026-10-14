# SM23 — Swift references inside a module, remote packages, and the compiler-evidence control

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM23 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM22. Model
check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh, a
match.

## The defect

pixel-pane, a one-target Xcode app, mapped to one card. Opening it gave its
folders with no arrows: inside one Swift module there are no imports between
files. Its four remote Swift packages weren't shown, because the Xcode adapter
drew local package products only. And the ⓘ popover's "Swift compiler
evidence" control fed only the legacy graph, which no view draws, so it
changed nothing visible.

## The change

**`swift_references` (full tier):**
- **The resolver:** `swift_index` gets an architecture mode
  (`Analyzer::for_architecture`):
  - safety time limits (60 s, 5 s) instead of 3 s and 100 ms;
  - resolution within the referencing file's own module only
    (`same_module`).

  References between modules stay the manifests' package-level `references`,
  in line with the user's October 13 decision that v1 has no file-level
  Rust/Swift links between packages. The legacy graph is unchanged.
- **Relations:** one `references` relation per owner pair. Its proof cites,
  for up to 16 references, the use ("uses type Store") and its declaration
  ("declares Store"). `evidence_count` counts every distinct site.
- **Notes:** shadowed, ambiguous, SDK and package types, unread files,
  conditional compilation, macros, member lookup and membership, each in plain
  words. Map coverage names the analyzer "Swift type references".

**Remote Swift packages** (`swiftpm` and `xcode` adapters):
- **The entities:** `.package(url:)` and `XCRemoteSwiftPackageReference`
  become `external_endpoint` entities:
  - named after the repository;
  - with the version requirement as the detail ("Swift package · up to next
    major from 2.6.0", "exactly 2.14.2", "from 1.2.0", "branch main");
  - with the URL as the reference.
- **The links:** a labelled `references` (the product) comes from each target
  that links one of the package's products. A SwiftPM package whose targets
  name no product links the package from itself.

**The compiler-evidence control:** removed from the ⓘ popover, with its view
and the client capability flag. The ticket allowed removal for v1. The runtime
still accepts the old `swift_semantic` edit, and stored exports are left
alone.

**Navigation:** opening a card whose inside is a single card that has an
inside of its own opens that one instead (`enterTarget`). This is the same
rule as SM19's opening view. pixel-pane's app now opens straight onto
`PixelPane/PixelPane`'s folders.

**Docs:** PROTOCOL (the `references` meaning, the adapter, remote packages,
the retired control), the support matrix, the map guide and the UI checklist.

## Results (read-only, private runtime)

| Repository | Overview | Inside |
| --- | --- | --- |
| pixel-pane | PixelPane plus SwiftSDK (TelemetryDeck), SwiftTerm, sentry-cocoa (Sentry), Sparkle, each with a "uses <product>" arrow | Opening PixelPane shows `PixelPane/PixelPane`: 11 folders and 10 "uses" arrows (`Panel → AgentRuntime`, `AgentRuntime → AgentKernel`, …) |
| Atlas | Unchanged, plus `indexstore-db` used by the `SwiftCompilerEvidence` tool package | No Swift type references (its modules' scopes are withheld: macros, conditional compilation, unread files); package references unchanged |

## Checks

Logs: `build/SM23/final.log` and `build/SM23/xcodebuild.log`.
- **Totals:** Rust 317 + 1, Clippy and fmt clean; the corpus oracles at SM23,
  25 pass and 1 skipped, citations checked; the Swift validator accepts all 50
  dumps; Core 234.
- **The Debug build** first failed on a second use of the control, in the
  legacy area inspector. That use was removed, and the rebuild succeeds.
- **Rust:** three new unit tests:
  - folders of one target, with their proofs, the ambiguous name and the
    site count;
  - references between modules are left out, while the legacy mode links
    them;
  - remote-package identity, names and requirement wording.
- **Oracle:** the new synthetic case `swift-references`. It is a
  synchronized-folder Xcode app plus a SwiftPM package with a `url:`
  dependency, with completeness on `references` and `external_endpoint`, and
  forbidden arrows through the ambiguous `Cache`. `verify.sh` checks facts
  through SM23.
- **Core:** the opening and entering descent, and the analyzer's name.
- **The rest:** the live suites, the legacy Swift graph suite, the projection
  and map checks, and the Debug build.

## Review

A light fresh review (`build/SM23/review.md`) found three majors and no
false claims in the type references. All three are repaired:
- **Credentials in remote-package IDs.** IDs were built from the raw URL, so
  `https://user:TOKEN@…` reached the identifier, base64-encoded. They are now
  built from the redacted URL (`remote_key`), with a test that the token never
  appears.
- **Xcode remote packages in every context's view.** They had no occurrence,
  so they showed, unconnected, in a Compose or Kubernetes default view. They
  now occur in each referencing project's Xcode context. The oracle case pins
  it (`occurs_in`).
- **The app's breadcrumb did nothing.** The one-card descent applied to every
  `enter`, so clicking the app's crumb redirected to the folder already open.
  It now applies only to opening a card (`ArchitectureMapController.open`:
  double-click, Return, the Open button, the outline). Breadcrumbs and
  `reveal` enter exactly.

Its minor notes, also applied:
- **A typical SwiftPM app was ignored whole.** The legacy manifest reader
  rejected a `Package.swift` whose targets link products (`.product(…)`).
  The map's same-module mode never uses dependencies, so it now reads those
  targets leniently, with a new unit test.
- **One URL in two manifests** keeps the first manifest's requirement as its
  detail, the one its proof cites.
- **The stale README** of `Tools/SwiftCompilerEvidence` now says the app
  control is retired.

The confirmation found one more major, now fixed:
- **The defect:** with more than 500 contexts, the cap refuses an Xcode
  project's context, but its remote packages still occurred in it. Validation
  then dropped every package declaration from the structure tier.
- **The repair:** `Xcode::references` now skips a project whose context
  wasn't declared, as `targets` does.
- **The test:** a regression test fills the cap and checks that no occurrence
  names an undeclared context.

**Final confirmation: PASS.** The reviewer reran the failing case (the oracle
app plus 520 npm workspace roots) on a fresh release runtime. Both tiers keep
their package declarations, and the capped project's remote package is left
out rather than drawn unhomed.

Checks after the repairs:
- Rust 318 + 1, Clippy and fmt clean;
- the corpus oracles at SM23, 25 pass and 1 skipped, citations checked;
- the legacy Swift graph suite;
- the worker and determinism suites;
- Core 234;
- the map harness;
- the Debug build.

## Not done

- **User acceptance:** the UI is the user's to accept (pending):
  - pixel-pane's overview and inside;
  - the ⓘ popover without the control.
