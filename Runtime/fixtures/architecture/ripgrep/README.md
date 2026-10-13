# ripgrep — Cargo declarations

- **Corpus:** `ripgrep` (BurntSushi/ripgrep)
- **Pinned commit:** `3fce3b5bb0236da2df6d99672afb8a719642eca7`
- **License:** Unlicense OR MIT (`Cargo.toml:15`, `COPYING`, `UNLICENSE`,
  `LICENSE-MIT`). `crates/index/Cargo.toml:14` writes `Unlicense/MIT`.
- **Scope:** `full` since SM15 (it was `declarations`). Every fact is ticket
  SM06.2, except the repository entity (SM06.0). The full tier adds no records
  here, and the completeness below holds for it too: ripgrep gets no web,
  Compose, Dockerfile or code-level records.

Written from a reading of the twelve `Cargo.toml` files at the pinned commit
(`git ls-tree` lists no other manifest: no `package.json`, `pyproject.toml`,
Compose, Dockerfile, SwiftPM or Xcode file).

## Expected

**Contexts (complete):**
- `ws-root`: cargo, inputs `["Cargo.toml"]`, `is_default: false`. Its `[workspace]` is at
  `Cargo.toml:39-51`.
- `ws-fuzz`: cargo, inputs `["fuzz/Cargo.toml"]`, not default. It is declared by
  `[workspace] members = ["."]` at `fuzz/Cargo.toml:15-16`.

**Entities (complete for `application` and `library`):**
- `ripgrep` is an application. It is the root package and also the `ws-root`
  workspace root.
- `rg` is an application, parented under `ripgrep`. It is a `[[bin]]` with the
  custom path `crates/core/main.rs`.
- Ten library members, all occurring in `ws-root`: `globset`, `grep`,
  `grep-cli`, `grep-index`, `grep-matcher`, `grep-pcre2`, `grep-printer`,
  `grep-regex`, `grep-searcher` and `ignore`.
- `fuzz` is an application. It is a package and the `ws-fuzz` root.
- `fuzz_glob` is an application, parented under `fuzz`.

**Relations: 19 `references` (complete):**

| Condition | References |
| --- | --- |
| Unconditional | `ripgrep` → `grep`, `ignore`<br>`grep-cli` → `globset`<br>`grep` → `grep-cli`, `grep-matcher`, `grep-printer`, `grep-regex`, `grep-searcher`<br>`ignore` → `globset`<br>`grep-pcre2` → `grep-matcher`<br>`grep-printer` → `grep-matcher`, `grep-searcher`<br>`grep-regex` → `grep-matcher`<br>`grep-searcher` → `grep-matcher`<br>`fuzz` → `globset` |
| `feature_enabled` | `ripgrep` → `grep-index` with `ripgrep/unstable-index`<br>`grep` → `grep-pcre2` with `grep/grep-pcre2` |
| `build_scope dev` | `grep-printer` → `grep-regex`<br>`grep-searcher` → `grep-regex` |

**No web tiers, no imports.**
- `complete.families` lists `imports`, `routes`, `serves`,
  `configured_endpoint`, `calls`, `registers`, `reads`, `writes`, `publishes`,
  `receives` and `starts_after`, none of which has an expected relation.
- `complete.kinds` also lists `datastore`, `ingress`, `channel`, `setting`,
  `interface` and `external_endpoint`, none of which is expected. `setting` is
  there because settings come only from code-declared configuration (SM11), so
  a structure publication has none: a Cargo feature, profile or environment
  variable read is never a `setting` here.
- This case is checked against the **structure** tier only. There, every
  family above except `imports` and `starts_after` is already a
  `tier_violation`, so for those families the listing documents intent rather
  than adding a check. `imports` is the real check: SM06.0 puts no imports edges
  in the structure tier (they belong to the SM14/SM15 dependency lens), and
  ripgrep's `use grep::…` statements must not leak into it.
- The full-tier requirement "ripgrep without web tiers" (SM15) is **not**
  enforced by this case; see the open questions.

## Judgment calls

1. **The root package is both an entity and a context.** `Cargo.toml` has
   `[package]` and `[workspace]`, so `ripgrep` is an entity and `ws-root` is a
   context.
   - Members, the root package included, get an occurrence in `ws-root` with no
     parent.
   - The root package does not `contains` its members. Cargo treats the root
     package as one peer member of the workspace. Containment would also make
     `ripgrep` the only system and hide nine independent libraries.
   - This rule is forbidden explicitly for `ripgrep` → `grep`. Every member's
     absent `parent` enforces it for all of them, through `contains`.
   - The **occurrence** parent of an unhomed entity is not checked by the
     oracle schema, so an occurrence of `grep` in `ws-root` under `ripgrep` would
     pass even though SM07 ancestry follows it (see the open questions).
2. **The `ripgrep` package and the `rg` binary are two entities.** The naming
   conventions name a package by `package.name` and a binary by its `[[bin]]`
   name, so they differ here.
   - `ripgrep` is an application because it declares a `[[bin]]`.
   - `rg` is contained by `ripgrep`, so `ripgrep` is the system, and `rg` is its
     child.
   - The package has no lib target: there is no `src/lib.rs`.
   - `rg` should own `crates/core` (from the `path` at `Cargo.toml:32`). The
     oracle schema has no owned-path field, so this is recorded as a note only.
3. **`fuzz` is in scope.** It is a Cargo package in the repository with its own
   one-member workspace, which the comment at `fuzz/Cargo.toml:14` says is there
   to avoid interfering with the root workspace.
   - It is therefore a second cargo context and a separate application with the
     `fuzz_glob` binary.
   - It is not a member of `ws-root`.
   - Its path dependency on `globset` crosses contexts. `references` carries no
     context.
4. **Optional dependency conditions:**
   - `grep-index` uses `dep:` syntax (`Cargo.toml:81`). No implicit feature
     exists, so `ripgrep/unstable-index` is the exact condition.
   - `grep-pcre2` in `grep` is optional with no `dep:` anywhere. Cargo therefore
     creates the implicit feature `grep-pcre2`, which `pcre2 = ["grep-pcre2"]`
     (`crates/grep/Cargo.toml:30`) enables.
   - Conditions are a conjunction and cannot express "pcre2 OR grep-pcre2", so
     the oracle uses the implicit feature `grep/grep-pcre2`. It is necessary and
     sufficient, while `grep/pcre2` is only sufficient.
   - A producer that emits `grep/pcre2` instead fails this case. That outcome is
     deliberate.
5. **Dev-dependencies** are `references` with
   `{kind: build_scope, subject: dev, negated: false}`. There are two local ones,
   both on `grep-regex`.
   - An unconditioned copy would be an extra `references` relation, which
     `complete.families` rejects. Forbidden relations cannot name conditions, so
     completeness is the mechanism here.
   - Registry dev-dependencies produce nothing.
6. **No `target_matches` relation exists in this corpus.** Every target-specific
   dependency is a registry crate:
   - `tikv-jemallocator` under
     `cfg(all(target_env = "musl", target_pointer_width = "64"))`;
   - `winapi-util` under `cfg(windows)`, in `grep-cli` and `ignore`;
   - `libc` under `cfg(unix)`.

   Only local path dependencies become `references`, and registry crates are not
   entities. The protocol gives an external package a place only as an entity's
   `technology` (basis kind `package`) or `reference`, and an external crate owns
   no repository path. These crates are listed as forbidden entities, and the
   `target_matches` representation must be proven by a synthetic case instead
   (see the open question).
7. **Feature forwarding is not a dependency.**
   - Root `pcre2 = ["grep/pcre2"]` (`Cargo.toml:78`) enables a feature of an
     unconditional dependency. It adds no condition to `ripgrep` → `grep` and no
     `ripgrep` → `grep-pcre2` reference (forbidden).
   - Likewise, `features = ["arbitrary"]` on `fuzz` → `globset` is not a
     condition.
8. **Contexts:**
   - **`is_default`:** `false` for both workspaces. Under the shared fixture
     convention only a Compose default context is the default. This field is
     informational: contexts match by `(kind, inputs, profiles)`.
   - **Inputs:** each context's input is its declaring manifest only. Member
     manifests are not inputs, because they are not merged into the workspace
     manifest.
   - **Profiles:** Cargo `[profile.*]` tables (`release`, `release-lto`, `deb`)
     are build settings, not context profiles, so `profiles` is empty. The name
     `release-lto` is forbidden as an entity.
9. **Not entities:**
   - examples (`simplegrep`, `walk`, `search-stdin`), the `[[test]]` targets
     (`integration` in the root package and in `grep-matcher`), the
     auto-discovered `ignore` integration tests
     (`gitignore_matched_path_or_any_parents_tests`, `gitignore_skip_bom`) and
     the auto-discovered bench `bench` (`crates/globset/benches/bench.rs`).
     They are not deployable or runnable systems, and the packages that hold
     them stay libraries. `complete.kinds` rejects any of them as an
     `application` or `library`; the named forbidden entries only document this;
   - `[lib]` targets: a library package is one entity. The naming conventions
     name only binaries separately, so a child `library` per `[lib]` (for example
     `globset` under `globset`) is an extra `library` that `complete.kinds`
     rejects;
   - whether any of these targets may appear as a `component` is **not**
     settled (see the open questions), so `component` is not in
     `complete.kinds`;
   - `crates/core` and its module directories (`flags`, `index`): a directory is
     never a package or service;
   - `redb` is not a datastore, and `crossbeam-channel` is not a channel.

## Deliberately not enumerated

- Source groups, `contains` from the repository and file ownership (SM06.0). The
  repository entity is listed only as an anchor.
- `builds`/`packages` relations, `build_step` entities and coverage notes.
  - The naming conventions give no `build_step` rule for a Cargo build script,
    so `build.rs` (`Cargo.toml:25`) is neither required nor forbidden.
  - `[package.metadata.deb]` lists `target/release/rg` as a package asset
    (`Cargo.toml:105`). That is cargo-deb tool metadata; no convention makes it
    a `packages` relation, so none is required or forbidden.
- `launches`/`binds`: `grep-cli` spawns decompression commands
  (`crates/cli/src/decompress.rs:182`). The `rg` code spawns preprocessor
  commands (`crates/core/search.rs:303`) and a `--hostname-bin` command
  (`crates/core/flags/hiargs.rs:1373`), and reads `RIPGREP_CONFIG_PATH`
  (`crates/core/flags/config.rs:17`). These are SM15/SM11-shaped facts
  outside a declarations case, so those families are not marked complete.
- `.cargo/config.toml` per-target `rustflags`: these are compiler flags, not
  dependencies or conditions.

## Open questions

- **A `target_matches` proof** needs a local target-specific path dependency,
  which ripgrep does not have. A synthetic Cargo case should cover it. The plan
  says "optional/target predicates kept" for ripgrep (SM03 oracle list,
  SM06.2), but at this commit every target predicate sits on a registry crate,
  so only the optional (`feature_enabled`) and dev (`build_scope`) predicates
  can be proven here.
- **Full-tier "no web tiers" (SM15).** This is a `declarations` case, checked
  against the structure tier only, so the SM15 pass condition "ripgrep without
  web tiers" in the full tier has no oracle. It needs either a separate `full`
  ripgrep case or a decision that the full tier inherits these completeness
  claims.
- **Forbidden occurrences.** The schema can require an occurrence
  (`occurs_in`) but not forbid one. Two wrong placements are therefore
  unchecked: `globset` occurring in `ws-fuzz` (a path dependency outside
  `fuzz/` is not an automatic member), and `fuzz` occurring in `ws-root`.
- **Cargo targets as components.** The Cargo convention names only packages
  and binaries, but the SwiftPM convention makes every target (test targets
  included, as in the atlas case) a `component`. Whether a Cargo `[lib]`,
  `[[test]]`, example or bench target becomes a `component` under its package
  is unsettled, so this case neither requires nor rejects it. If the
  convention says "never", add `component` to `complete.kinds`.
- **Occurrence parents of unhomed entities.** Entity `parent` checks
  `contains` only for unhomed entities, and the schema cannot state an
  occurrence's parent. The `ws-root` occurrences of the ten libraries must
  have no parent (judgment call 1), but a producer that parents them under
  `ripgrep` in `ws-root` would pass while SM07 ancestry would hide them. The
  schema needs an occurrence-parent field (or a forbidden-occurrence form).
- **Root package ownership.** `""` is reserved for the repository, so the
  `ripgrep` package, rooted at the repository root, must own specific paths
  (`Cargo.toml`, `build.rs`, `tests`, …) while `rg` owns `crates/core`. The
  oracle schema has no owned-path field, so SM06.2 must settle this without an
  oracle check.
- ~~**The checker** raises a `TypeError` on a `{kind?, name}` pattern endpoint
  in `forbidden.relations`.~~ Resolved: the checker now tests the pattern form
  before `value in entities`. This case still does not need the pattern form.

## Review (fresh)

### First pass

A fresh no-context review re-derived every fact from the twelve manifests at
`3fce3b5`. All 14 non-repository entities, the 19 `references` (endpoints,
direction, both `feature_enabled` subjects and both `build_scope dev`
conditions), both contexts and every forbidden fact were confirmed. Changes:

1. **`imports` added to `complete.families` (minor).** SM06.0 says the
   structure tier has no imports edges, and `imports` is a structure-tier
   family, so without this an SM06 producer reusing Rust `use` resolution
   would pass.
2. **`interface` and `external_endpoint` added to `complete.kinds` (minor).**
   ripgrep has no HTTP surface or network endpoint; this makes "no web tiers"
   cover entity kinds as well as families.
3. **"No web tiers" wording corrected (minor).** Most listed families are
   already a `tier_violation` in a structure publication, so the old claim
   that they "fail the case" overstated what this case checks; the full-tier
   gap is now an open question.
4. **Registry-crate and `redb` reasons corrected (minor).** "A `library` needs
   owned paths" and "datastores come only from catalog image repositories" are
   not protocol rules (the protocol only lists the kinds whose `owned_paths`
   may be empty, and SM15 may prove storage construction from code). The
   reasons now rest on the protocol's `technology`/`reference` fields and on
   the structure tier holding no code-proven storage.
5. **Wrong citation fixed (minor).** `hiargs.rs:1373` is the `--hostname-bin`
   spawn; the preprocessor spawn is `crates/core/search.rs:303`.
6. **`build.rs` no longer called "not an entity" (minor).** No convention
   settles a Cargo build script, and `build_step` is not complete, so it is
   now listed as unsettled rather than excluded. The bench path was corrected
   to `crates/globset/benches/bench.rs`, and the `[lib]`-target rule was
   stated explicitly.
7. **Stale checker open question closed.**

Rejected suspicions:
- *`grep/pcre2` should be the condition.* No: with no `dep:grep-pcre2`, Cargo
  creates the implicit feature `grep-pcre2`, which is enabled whenever the
  dependency is, so `grep/grep-pcre2` is the exact condition.
- *`fuzz` should be a member of `ws-root`.* No: its own `[workspace]` makes it
  a workspace root. The root `exclude = ["/crates/fuzz"]` is a `[package]`
  publish filter (and names a path that does not exist), not a workspace
  `exclude`.
- *`fuzz_glob` should be a test-like target, not an application.* It is a
  declared `[[bin]]`, and the naming convention names `[[bin]]` entities.
- *Member manifests or `Cargo.lock` belong in context inputs.* The context
  inputs are the declaring manifest only, like the npm convention.
- *The dev references need explicit forbidding of an unconditioned copy.*
  `complete.families` already rejects any extra `references` relation.

### Second pass

A second fresh review re-derived every fact from the twelve manifests at
`3fce3b5` and cross-checked them with `cargo metadata --no-deps --offline`
(cargo 1.94.1) on a `git archive` copy of the pin, for both the root and the
`fuzz` workspace. The metadata confirms the eleven root members (fuzz
excluded), the one-member fuzz workspace (globset not a member), every path
dependency and its kind/optional/target flags, the `rg`, `fuzz_glob`,
`integration`, example, bench and `ignore` test targets, and the implicit
feature `grep-pcre2 = ["dep:grep-pcre2"]` in edition 2024. Every expected
entity, context and all 19 `references` were confirmed; no expected fact was
wrong. Changes:

1. **`setting` added to `complete.kinds` (minor).** The settings convention
   puts `setting` entities only in code-declared configuration (SM11), which
   the structure tier never holds; without it a producer turning
   `RIPGREP_CONFIG_PATH`, a feature or a profile into a `setting` would pass.
2. **Forbidden `references` from the binaries (minor).** `rg → *` and
   `fuzz_glob → *` document that the declaring manifest owner is the package.
   `complete.families` already rejects such edges; the entries make the
   direction rule explicit.
3. **`integration` forbidden entry cites both `[[test]]` targets (minor).** The
   reason named only the root; `crates/matcher/Cargo.toml:24` declares the
   second.
4. **README corrections (minor).** The first-pass count "15 non-repository
   entities" is 14. Judgment call 9 now lists the auto-discovered `ignore`
   tests and the bench's target name and says that `component` is unsettled;
   judgment call 1 says the occurrence parent is unchecked. Two open
   questions were added.

Rejected suspicions:
- *Edition 2024 removed implicit optional-dependency features, so the condition
  should be `grep/pcre2`.* No: cargo 1.94.1 reports
  `grep-pcre2: ["dep:grep-pcre2"]` for `grep` at this pin, so
  `grep/grep-pcre2` remains the exact condition.
- *`imports` completeness will break once SM15's dependency lens lands.* No:
  the fixture conventions say the structure tier holds SM06 facts only, so a
  code-level imports lens belongs to the full tier.
- *`component` should be complete to enforce "[lib] is not an entity".* Not
  settled by any convention (see the open question), so left out.
- *Packages should be homed in their cargo context.* No: the protocol says
  entities declared by packages have no `context_id`; membership is an
  occurrence.
- *`is_default` should be `false` as in the atlas case.* The field is not
  matched and both values are valid under "at most one default per
  `(kind, parent_id)`"; the existing open question stands. (Superseded by the
  consistency review below.)

## Review (consistency)

- **Confirmed:** `ws-root` recorded `is_default: true`, while `atlas` records
  `false` for its cargo context and the open question asked the conventions to
  pick one. The fixture conventions now say `true` only for a Compose default
  context, so `ws-root` is `false` and the open question is closed.
- **Checked and kept:** `build_step`, `builds` and `packages` stay open because
  no convention settles Cargo `build.rs`. The Cargo-targets-as-components
  question remains open, as does the occurrence-parent question; both are
  cross-case conventions that need a decision, not an oracle edit.
