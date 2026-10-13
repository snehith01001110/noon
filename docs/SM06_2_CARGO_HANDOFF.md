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
| `cargo test` | 202 passed |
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

## Limits

- `[patch]`, `[replace]`, `package.workspace` pointers and `default-members` are
  not read. Registry and git dependencies are not references.
- Features are not evaluated. A feature that enables another feature which uses
  `dep:` is not followed; the condition names the direct feature only.
- Binaries declared as inline arrays (`bin = [{ … }]`) cite the package name
  line, because only `[[bin]]` headers are located.
