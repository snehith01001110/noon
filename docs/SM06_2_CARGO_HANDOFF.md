# SM06.2 — Cargo workspace and binary declarations — October 13, 2026

Result: the structure tier now declares Cargo packages, their binaries,
workspaces and local path dependencies, with their predicates kept as conditions.
Every corpus and synthetic oracle case that this volume can hold passes at SM06.2.
Ticket: [execution plan §SM06.2](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**`Runtime/src/architecture/cargo.rs`** (adapter `cargo`): it reads only kept
`Cargo.toml` files and never runs Cargo.

- **Packages:**
  - A manifest with `[package]` is an unhomed entity that owns its directory. A
    root package owns `""`.
  - Kind: `application` when it has a binary, otherwise `library`.
- **Binaries:**
  - Each binary is an `application` under its package (`contains`) that owns its
    main file.
  - **Explicit:** each `[[bin]]`, honoring a custom `path`. The citation is the
    whole `[[bin]]` table.
  - **Implicit:** `src/main.rs` (named after the package), `src/bin/*.rs` and
    `src/bin/*/main.rs`, unless `autobins = false`. The citation is the main file.
  - A path that leaves the repository owns nothing and cites the manifest.
- **Workspaces:** each `[workspace]` is a `cargo` context whose input is that
  manifest. It is named by its directory, or by the root package at the
  repository root.
  - **Members:** the root package, `members` globs minus `exclude`, and path
    dependencies inside the workspace directory, found transitively.
  - A nested `[workspace]` is its own root, and a package belongs to one
    workspace.
  - A virtual manifest is only a context.
- **References:** path dependencies, including `workspace = true` inherited from
  `[workspace.dependencies]`. Each cites its dependency line, and target tables
  match without quotes. Conditions:
  - **Optional:** `feature_enabled <pkg>/<feature>`, from the single feature that
    uses `dep:<name>`, otherwise the implicit feature. Several enabling features
    give an `expression`.
  - **`[target.<spec>.*]`:** `target_matches <spec>`.
  - **Dev and build dependencies:** `build_scope dev` or `build_scope build`.
  - A subject the text grammar refuses is dropped, never the relation.

**`packages.rs`, shared builder:**
- **Phases:** Cargo joins the phased budget: npm, Python and Cargo packages, then
  Cargo binaries, then all references, then scripts.
- **Matching budget:**
  - Every membership candidate and every exclusion check is now charged to the
    matching budget, and the loops stop once it is spent.
  - Before, only glob calls were charged. Roots × patterns × directories could
    reach billions of uncharged checks, a latent SM06.1 cost.
  - An exclusion check that runs out of budget counts as excluded.

**`worker.rs`:** a `cargo` coverage record and adapter version.

**Fixture README:** the Cargo root-ownership, binary and workspace conventions.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 202 passed (204 after the review repairs) |
| `cargo clippy -D warnings`, `cargo fmt --check` | Clean |
| New tests | `cargo_declarations_follow_the_oracle_conventions`, `hostile_cargo_manifests_stay_fast_and_valid` (4.5 s debug), `membership_work_is_bounded_across_roots_patterns_and_directories` (3.6 s debug) |
| Oracle runner, `--ticket SM06.2 --corpus …` | 17 passed, 0 failed, 1 skipped (`raw-paths`: APFS) |
| Oracle runner, synthetic only (`verify.sh` now runs `--ticket SM06.2`) | 10 passed, 8 skipped (corpus) |
| `check_architecture_oracles.py` | 18 cases OK |
| Live suites, `test_architecture_worker.py` and `test_architecture_protocol.py` | OK |

The conventions test validates a whole publication and covers:
- **Binaries:** a custom-path `[[bin]]`, the implicit `src/main.rs`,
  `src/bin/x.rs` and `src/bin/x/main.rs`, and `autobins = false`.
- **Workspaces:**
  - listed members, an `exclude`, and a dev-dependency auto member;
  - a nested workspace and a virtual workspace;
  - workspace inheritance.
- **Conditions:** feature, expression, target and scope.
- **Citations:** a byte-exact dependency line under a quoted `cfg` table, a
  byte-exact `[[bin]]` table, and an escaping path that is skipped.
- **Notes:** an invalid-TOML note.

The ripgrep case, whose kinds, families and contexts are complete, covers:
- `rg` with `path = "crates/core/main.rs"`;
- the nested `fuzz` workspace;
- the `unstable-index` (`dep:`) and implicit `grep-pcre2` features;
- dev scopes.

The Atlas snapshot case covers the implicit `atlas-runtime` binary and the
`vendor/iso-code` member.

## Review

One light fresh review of `4ccd3ee` found two majors, both repaired. It
confirmed that Cargo semantics, the panic paths, the matching budget and npm and
Python behavior were sound.

1. **Hostile `Cargo.toml` files could time out or exhaust memory, and the
   structure tier has no fallback.** Release probes:
   - 24 manifests each repeating one optional dependency in 10,000 target tables
     with about 27,800 enabling features took 235 s, past the 120 s deadline;
   - a long package name with many features reached 870 MB at 128 KB;
   - a long target spec with many dependencies reached 1.09 GB at 132 KB.

   The cause was per-dependency rebuilding of the feature condition and
   per-entry copies of long table headers. Repairs:
   - The enabling features are read once per manifest (`Enabling`), and each
     optional key's condition is built once, bounded by length while it is
     written.
   - Dependency tables are listed once (`Section`, with name, interned table,
     target condition and scope), and entries hold an index into them.
   - The shared `TomlIndex` (`packages.rs`, also used by Python) interns table
     names, so a long header costs its length once.
   - A new test publishes three manifests just under 1 MiB, one of each shape. It
     finishes inside a 30 s debug bound; all four Cargo tests take about 6 s.
2. **One malformed manifest dropped every declaration in the repository.**
   - Cause: `feature_enabled` needs exactly `package/feature`. A slash in a key
     or feature, or an empty package name, failed validation of the whole
     declaration set, so the publication fell back to no declarations at all.
   - Repair:
     - Conditions now pass the validator's own `condition_grammar` (now
       `pub(super)`).
     - A subject it would refuse becomes an honest `expression`: "optional
       dependency", "any of N features" or "target-specific dependency". It is
       never dropped, so an optional dependency never looks unconditional.

Minor findings also fixed:
- `exclude` entries are path prefixes, as in Cargo.
- Edition 2015 (the default) turns implicit binaries off once any `[[bin]]` is
  declared, as Cargo does. The conventions fixture now declares
  `edition = "2021"`.
- With `dep:` in use, features listing `<dep>/<feature>` (not `<dep>?/…`) also
  enable the dependency.

**Confirmation round 1** (release build of `d40e497`):
- **Fixed:** every original probe. One expression-blowup manifest went from
  10.5 s to 0.13 s; 24 manifests from 235 s to 3.5 s. The memory peaks of
  870 MB and 1.09 GB are now about 20 MB.
- **One major remained:** the `[table.key]` citation fallback still formatted the
  whole table name for every key the index missed. A 512 KiB target header with
  single-quoted keys took 9.5 s per manifest, and 24 manifests took 199 s.
- **Repairs:**
  - The index strips `'` as well as `"` from keys.
  - The fallback is skipped for table or key names over 1 KiB, which then cite
    the whole file.
  - The hostile test gains that shape, plus an inline table under a long
    header.

**Confirmation round 2** (release build of `e305c7d`): **PASS, nothing new.**

| Shape (24 manifests of 1 MiB) | Before | Now |
| --- | --- | --- |
| Single-quoted keys under a 512 KiB header | 199 s | 2.3 s |
| Inline table under a 512 KiB header | Not run | 2.2 s |
| Long name with many features | 11.4 s | 10.6 s |
| Expression blowup | 235 s | 3.5 s |

The malformed-subject repro still publishes valid declarations.

`Builder::occurrence` also adds each occurrence once. That fixes a major the
SM06.3 review found, in the shared builder.

New test: `cargo_conditions_stay_valid_and_follow_cargo_rules`.

After the repairs:
- `cargo test`: 204 passed; clippy and fmt clean.
- The live suites pass.
- Corpus oracles at SM06.2: 17 pass, 1 skipped.

## Limits

- `[patch]`, `[replace]`, `package.workspace` pointers and `default-members` are
  not read. Registry and git dependencies are not references.
- Features are not evaluated transitively: a feature that enables another
  enabling feature is not followed.
- Binaries declared as inline arrays (`bin = [{ … }]`) cite the package name
  line, because only `[[bin]]` headers are located.
