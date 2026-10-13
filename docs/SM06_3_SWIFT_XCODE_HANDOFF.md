# SM06.3 — SwiftPM and Xcode declarations — October 13, 2026

Result: the structure tier now declares SwiftPM packages and their targets, and
Xcode projects with their targets, script phases and local package references.
Every corpus and synthetic oracle case that this volume can hold passes at SM06.3.
The Swift validator accepts every published corpus document.
Ticket: [execution plan §SM06.3](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

Branch `sm06-3-swift`, in the worktree `build/sm06-3-worktree`, is rebased onto
main after the SM06.2 merge (`f613a25`). After the rebase:
- `cargo test`: 207 passed; clippy clean.
- Oracles: 17 pass, 1 skipped.
- The live suites pass.

## Source

**`Runtime/src/architecture/swift.rs`:** two adapters. Nothing is executed or
built.

- **`swiftpm` reads `Package.swift` as a literal subset with the existing Swift
  grammar** (a 1 s budget per file and 10 s in total).
  - **The manifest:** `let package = Package(name:, products:, dependencies:,
    targets:)`.
  - **The package:** an unhomed entity that owns its directory.
    - Kind: an `application` when all declared products are executables. With no
      products, it is an application when every non-test target is executable.
      Otherwise it is a `library`.
  - **Targets:**
    - Each target (`.target`, `.executableTarget`, `.testTarget`, `.systemLibrary`,
      `.binaryTarget`, `.plugin` or `.macro`) is a `component` under its package.
    - A target owns its literal `path` or SwiftPM's default
      (`Sources|Tests|Plugins/<name>`) inside the package.
    - Its citation is the target call.
  - **References:** `.package(path:)` to a manifest in the repository.
  - **Withheld parts:** anything outside the literal subset is withheld. The
    package then gets a `manifest_unresolved` note on it that lists why. That
    covers other top-level code, computed names, products, dependencies or
    targets, invalid UTF-8 and parse errors. A computed name declares the
    package by its directory.
- **`xcode` reads `project.pbxproj` with the existing bounded OpenStep parser.**
  - **The project:** an `xcode` context, named by the `.xcodeproj`.
  - **Targets:** unhomed entities that occur in the project context.
    - Kind, from the product type: application, tool, extension or XPC service →
      `application`; unit or UI test bundle → `component`; otherwise `library`.
    - Aggregate and legacy targets are `build_step` with
      `scripted_build_unresolved`.
    - A target owns its synchronized root folders, using the existing group walk.
  - **Script phases:** each shell script phase is a `build_step` under its target
    with `scripted_build_unresolved`. Its declared outputs are in `detail`, and
    its citation is the phase object. Script text is never published.
  - **References:**
    - Local Swift package products. Xcode omits `package` for local products, so
      the product name selects the one local package that declares it.
    - `PBXTargetDependency` between targets.
    - Each cites the object that declares it.

**`swift_modules.rs`:**
- `pbxproj()` parses a whole project and records the byte span of each object
  for citations. The node limit is 400k and the token limit 1 MiB; a script
  phase can exceed the graph parser's 4 KiB token limit.
- `locations()` exposes the existing group walk.
- The graph indexer's own limits and behavior are unchanged.

**`swift_index.rs`:** the grammar helpers (`text`, `children`, `string`, `args`)
are now `pub(crate)`.

**`packages.rs`:**
- Adds `note_about`, a note with `subject_id`, and `detail`.
- Phase order: all packages and targets, then Cargo binaries and SwiftPM targets,
  then every adapter's references, then npm scripts and Xcode script phases.

**`worker.rs`:** `swiftpm` and `xcode` coverage records and adapter versions.

**Fixture README:** the Xcode project, target and phase conventions, and the
SwiftPM rule for unresolved manifests.

**`scripts/run_architecture_oracles.py`:** `--dump DIR` writes each published
document, for example for the Swift validator.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 204 passed (207 after the review repairs) |
| `cargo clippy -D warnings`, `cargo fmt --check` | Clean |
| New tests | `swift_and_xcode_declarations_follow_the_oracle_conventions`, `hostile_swift_and_xcode_inputs_stay_fast_and_valid` (2.2 s debug) |
| Oracle runner, `--ticket SM06.3 --corpus …` | 17 passed, 0 failed, 1 skipped (`raw-paths`: APFS) |
| Oracle runner, synthetic only (`verify.sh` now runs `--ticket SM06.3`) | 10 passed, 8 skipped (corpus) |
| Swift validator on all 17 published corpus documents (`--dump`, then `ATLAS_ARCH_DIFF_DIR=… swift test --filter architectureDifferentialCodesWhenRequested`) | All `valid` |
| Live suites, `test_architecture_worker.py` and `test_architecture_protocol.py` | OK |

**Conventions test.** It publishes and validates a fixture made from Atlas's own
project and packages, plus a synthetic project and two extra manifests. It covers:
- **Atlas's project:**
  - both script phases, "Build and embed Atlas runtime" and the post-SM02
    "Build and embed layout helper", as opaque steps under `atlas` with declared
    outputs;
  - `atlas` → AtlasCore and AtlasTerminal through product names;
  - Terminal → Core and SwiftTerm.
- **SwiftPM:** target ownership (`Core/Sources/AtlasCore`) and a byte-exact
  target citation.
- **Manifests:** a computed manifest (declared by its directory, with a note) and
  an executable-only package.
- **Synthetic project:** a test target as a `component` with a target
  dependency, an explicit `package` field, synchronized-folder ownership and an
  unnamed `Run Script` phase.

**Hostile test.** It covers:
- an invalid project (a note);
- a cyclic group with a 600 KB script and a nameless target;
- 5,000 targets;
- a 5,000-deep parenthesized name;
- an invalid UTF-8 manifest.

## Review

One light fresh review of `9f46bee` found two majors, both repaired. It checked
the following and found them sound:
- panics, recursion and tree-sitter budgets;
- `detail` byte accounting;
- the `xcode()` graph parser, which is unchanged;
- a realistic Xcode 16 project.

1. **A target listed twice wiped every adapter's declarations.**
   - Cause: the second listing added a duplicate occurrence. Validation then
     failed, and the publication fell back to no declarations.
   - Merged projects can leave duplicated list entries like this.
   - Repairs:
     - target, phase, product-dependency and target-dependency lists are
       deduplicated (`Project::unique`);
     - `Builder::occurrence` adds each occurrence once (in the SM06.2 repair).
2. **Matching local products by name was quadratic.**
   - Probe: three crafted 1 MiB projects timed the tier out at 120 s.
   - Repair:
     - a product → directory map is built once per project, from the distinct
       local package directories;
     - two references to the same directory are no longer ambiguous.
   - The `detail` for declared outputs now reads only the outputs that fit,
     about 256 bytes, cut at a character boundary.

New test: `xcode_duplicates_and_product_scans_stay_valid_and_fast`. It covers:
- a duplicated target, phase and product next to npm and SwiftPM packages;
- a 1 MiB project with 9,000 references and about 140,000 product uses, which
  publishes in about 0.3 s in debug.

**Confirmation** (the same reviewer, short, release build of `5da4811`): **PASS,
no majors.**

| Probe | Before | After |
| --- | --- | --- |
| `dup_target` | All declarations dropped | Valid, one occurrence |
| `product_scan_1` | 42.9 s | 0.3 s |
| `product_scan_3` | Timed out at 120 s | 0.4 s, valid |
| `shared_phase_1` | 14.6 s | 1.6 s, valid |
| `shared_phase_3` | Not run | 3.3 s, valid; entity budget noted |

The realistic Xcode 16 probe gives the same facts as before.

After the repairs:
- `cargo test`: 207 passed; clippy and fmt clean.
- The live suites pass.
- Corpus oracles at SM06.3: 17 pass, 1 skipped. The Swift validator accepts all
  17 published documents.

## Limits

- **SwiftPM:**
  - `Package@swift-*.swift` variants are not read; only `Package.swift` is.
  - Target-to-target dependencies inside a package are not relations (SM15
    depth).
- **Xcode:**
  - Targets without synchronized folders own no paths. Classic per-file source
    phases are not turned into ownership.
  - A project that sets `projectDirPath` owns nothing and resolves no local
    packages.
  - Remote package references are not relations.
- **Script phases:** they never publish their script text. Their output
  bindings stay unresolved for SM15.
