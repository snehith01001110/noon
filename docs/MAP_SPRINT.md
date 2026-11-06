# The map sprint: maps of other people's repositories (MS0–MS11)

Written November 6, 2026 by Fable 5.1 from the user's answers, for an
executor that is Opus 5.5 at medium effort (the user's decision; it also
reviews). The worktable's Next points here; this file is removed when the
sprint closes, and its result goes to HISTORY.md.

## What the user decided (November 6)

1. **Scope:** both the data and the picture, data first.
2. **Likely connections are allowed:** a connection from name or module
   matching is drawn dashed and counted apart, never passed off as exact;
   ambiguous names are counted, not guessed.
3. **Languages:** Swift, Rust, Python scripts, TypeScript monorepos, Go.
   Java and Kotlin stay on the roadmap after the sprint.
4. **The whole map becomes the default view;** the card overview stays as
   the Structure lens (what the manifests declare) and the inspector's
   detail. CG5 (the cards' connections from the code graph) is out.
5. **Executor and reviewer:** Opus 5.5, medium effort, for every MS ticket.
   This is the user's explicit override of the "[Opus 5.5 or Fable 5.1,
   high+]" tags for the sprint (AGENTS.md, Model check, rule 5).
6. **Done:** each engine ticket meets a measured bar on the corpus
   (below), and the sprint ends with the user's hands-on in Play on two
   repositories: this one and `build/SM17/repos/excalidraw`.
7. **SK2a is finished first,** in the background (MS0).
8. **Communities are required** (MS10).
9. **One hands-on, at the end.** The executor runs ticket after ticket and
   contacts the user only when blocked.

## The measurements this sprint is judged by

`scripts/measure_codegraph_density.py` (EM0) maps a repository through a
private runtime and reads its code graph: files by language, resolved
file-to-file edges by resolver and confidence, unresolved imports by reason,
files with at least one resolved edge, connected owner (system) pairs. It
writes `build/Density/<out>/<repo>.json` and prints one row per repository.

The baseline, November 6 (`build/Density/`, Debug runtime at `1d86f9d`):

| repository | files | edges | unresolved | pairs | files with an edge, by language |
| --- | --- | --- | --- | --- | --- |
| atlas (this repository) | 841 | 3 | 663 | 0 | Swift 3/274 · Rust 0/114 · Python 0/78 |
| excalidraw | 1,315 | 3,120 | 1,369 | 291 | TypeScript 460/684 |
| calcom | 7,702 | 369 | 24,084 | 86 | TypeScript 261/5,026 |
| full-stack-fastapi-template | 252 | 371 | 313 | 66 | TypeScript 84/109 · Python 23/43 |
| microservices-demo | 364 | 0 | 91 | 0 | Go 0/29 · Python 0/13 · C# 0/9 |
| ripgrep | 237 | 0 | 0 | 0 | Rust 0/110 |

The corpus command (run before and after each engine ticket; kubernetes is
added from MS5 on, it takes minutes):

```
python3 scripts/measure_codegraph_density.py --out build/Density/<ticket> \
  /Users/nayak/Documents/atlas build/SM17/repos/ripgrep build/SM17/repos/calcom \
  build/SM17/repos/excalidraw build/SM17/repos/full-stack-fastapi-template \
  build/SM17/repos/microservices-demo
```

A bar is met when the numbers reach it; when they don't, the ticket's result
says which unresolved reasons hold the rest, by count, and the reviewer
judges whether the gap is a limit to document or a defect to repair. No
ticket may lower another language's numbers, or any `exact` count.

## Rules for every ticket

- **Branch and worktree:** `ms<N>-<slug>` in `~/Developer/atlas-ms<N>`
  (`git worktree add -b ms<N>-<slug> ~/Developer/atlas-ms<N> main`). One
  ticket in flight, the next may start while one is in review (AGENTS.md).
- **Before changing anything:** run the ticket's "Measure first" step and
  keep its output under `build/<ticket>/`.
- **Checks, all exit 0,** logs under `build/<ticket>/`:
  - Rust: `cd Runtime && cargo fmt --all --check && cargo clippy --locked
    --workspace --all-targets -- -D warnings && cargo test --locked
    --workspace`;
  - the Python suites the ticket names, run as `env -u GIT_TRACE2_EVENT -u
    GIT_TRACE2_ENV_VARS -u GIT_TRACE2_PARENT_SID -u ATLAS_SESSION_ID
    PATH="/opt/homebrew/bin:$PATH" python3 scripts/<suite>.py` with
    `ATLAS_TEST_TMPDIR=$PWD/build/test-fixtures`;
  - Core: `swift test --package-path Core` for app tickets;
  - the Debug build: `xcodebuild -project atlas.xcodeproj -scheme atlas
    -configuration Debug -destination 'platform=macOS,arch=arm64'
    -derivedDataPath build build`;
  - `scripts/verify.sh fast` before merging; `scripts/verify.sh app` for
    MS6–MS10.
- **Publication parity (engine tickets):** the map's own adapters
  (`swiftrefs`, `pyimports`, `webimports`, the Go notes of the structure
  tier) share the analyzers. The permissive rules run only in the code
  graph's mode (a flag the analyzers take, set by `codegraph/extract.rs`),
  so publications stay byte-identical. Prove it: `python3
  scripts/run_architecture_oracles.py --ticket SM27 --corpus
  build/SM17/repos --dump build/<ticket>/dumps-after` on the branch and
  `--dump build/<ticket>/dumps-before` on `main`; `diff -r` the two dump
  folders: empty. If a ticket must change a publication, it bumps that
  adapter's `VERSION`, updates the oracle expectations with the ticket tag,
  and says so in its result.
- **Re-extraction:** the code graph's parse cache key includes the runtime
  build (`extract.rs` `Language::key`), so a new build re-parses; keep it so.
  The analyzer `SETTINGS` strings name the rule set and must change when
  the rules do (`PREVIOUS_SETTINGS` kept as the Rust and Go analyzers do).
- **Confidence:** `js_index::Evidence` gets `confidence: Option<String>`
  (serde default, absent for exact). `codegraph/extract.rs`
  `Collect::add_analysis` stores `Confidence::Likely` when it says
  `likely`. The map's adapters ignore evidence with a confidence (they never
  see it in architecture mode anyway).
- **Unresolved imports** keep their reasons; a ticket that resolves some of
  them never deletes a reason code: the count just falls.
- **Review:** one fresh Opus 5.5 subagent with no inherited context, given
  the commit, the result, the checks and AGENTS.md; blockers and majors
  only; repairs confirmed by the same reviewer before the merge. Record
  "Model: Opus 5.5 medium (the sprint's override)" in the commit message.
- **Merge:** fast-forward into `main`, `git ls-files | grep -c
  noon-sparkle-key` is 0, push `origin main`, then `git -C
  ~/Developer/atlas-play checkout --detach main` (only when that folder is
  clean), remove the worktree. One line in the worktable's State per ticket:
  the result, the numbers, the review outcome.
- **Never:** release, touch the user's real app data (`~/Library/Application
  Support/dev.thenoonlight.atlas`), run anything in a real user repository
  beyond reading, take screenshots or automate the app, or stop a user
  session. Corpus repositories are read; the Density runs use private data.
- **Documentation each ticket touches:** `docs/PROTOCOL.md` (new methods
  and fields), `docs/ARCHITECTURE.md` (the systems map section),
  `docs/MAP_SUPPORT_MATRIX.md` (what each language maps now),
  `docs/NOON_HELP.md` and `docs/MAP_GUIDE.md` (what the user sees: dashed
  connections, the counts), `docs/UI_ACCEPTANCE_CHECKLIST.md` (a row per
  visible change; the user ticks them at the end).

## The tickets, in order

### MS0: finish SK2a

The worktable's Paused item says exactly what is left: rerun the gate on
the repair in `~/Developer/atlas-sk2a`, commit with the drafted message
(`scratchpad/sk2a-repair-msg.txt`, or rewrite from the worktable's
description), send the repair to a fresh reviewer for confirmation, build
the release runtime (`cargo build --release` in that worktree) and run both
soaks with `ATLAS_RUNTIME` set to it (`scripts/verify.sh soak`, then
`python3 scripts/soak.py --profile stress --out build/Soak/sk2a-stress`),
compare with `build/Soak/sk1-realistic/` and `build/Soak/sk1-stress/`,
merge, push, Play. The soaks run in the background while MS1 starts. Its
model tag is overridden by the sprint's decision 5.

### MS1: Swift references on the whole map (SW1)

**Result.** On this repository, most Swift files are connected: the
density row reads at least **150 of 274 Swift files with an edge and at
least 400 resolved Swift edges**, exact edges never fewer than today's 3,
and the unresolved Swift reasons counted (`swift_ambiguous_types`,
`swift_unresolved_types`, and the new ones below). Publications unchanged.

**Why.** The analyzer (`Runtime/syntax/src/swift_index.rs`) withholds
nearly everything here. Its notes on this repository (the publication's
`swift_references` coverage, November 6): 3,102 × "files use conditional
compilation or macros" (`swift_conditional_or_macro_scope`: a `#if` makes
the file's whole module unsafe), 9,347 × type references inside extension
or inherited-type bodies (`swift_member_lookup_unsupported`, dropped at the
`p.references.retain(|r| !r.in_member_scope)` line and by
`member_scope`'s `needs_inherited_lookup`), 951 × declarations with
attributes (`swift_attached_attribute_unknown`), 216 ×
`swift_incomplete_module_scope`. Only explicit `user_type` nodes
(annotations, inheritance, extensions) are references at all; a call
`Foo(...)` or a member access `Foo.bar` is not.

**Where.** `Runtime/syntax/src/swift_index.rs`: `Parsed`, `parse_any` (the
node match around `"user_type"`, `"directive" | "macro_invocation"`,
`"attribute"`), `member_scope`, the resolution loop (`for r in
&p.references` … `found.len() != 1`), `SETTINGS`/`SCOPE`;
`Runtime/src/codegraph/extract.rs` (`Resolving` for Swift, `Collect`);
`Runtime/syntax/src/js_index.rs` (`Evidence`).

**Change.**
1. A `permissive: bool` on the Swift analyzer (`Analyzer::start` keeps the
   old behaviour; `codegraph/extract.rs` sets it for the code graph only).
2. In permissive mode:
   - a `#if … #endif` directive, a macro invocation or an unknown attribute
     never sets `unsafe_scope` for the file or its module; declarations
     under every branch of a `#if` are kept (two declarations of one name
     under two branches are one, not ambiguous);
   - references in member scope (inside class, struct, enum, extension and
     protocol bodies) are kept, and `needs_inherited_lookup` no longer
     drops them;
   - new reference sites, each a `Reference` with `likely: true`: the
     callee of a `call_expression` when it is a `simple_identifier` or
     `user_type` starting with an uppercase letter (`Foo(…)`,
     `Foo<T>(…)`); the first `simple_identifier` of a
     `navigation_expression` when uppercase (`Foo.bar`); type arguments
     of generic types (`[Foo]`, `Dictionary<Foo, Bar>`, `Optional<Foo>`);
   - resolution as today (a unique visible top-level declaration in the
     same module, or in a local module the file imports), but a reference
     from a `likely` site, or from a file or module that was unsafe under
     the old rules, resolves with `confidence: likely`; an explicit
     annotation in a clean scope stays `exact`;
   - what doesn't resolve is counted: `swift_ambiguous_types` (several
     declarations), `swift_unresolved_types` (none in the repository, as
     `Foundation`'s types), and a new `swift_lowercase_or_local` is not
     needed (lowercase identifiers are never references).
3. Membership: a file whose module is unknown
   (`swift_unknown_target_membership`) resolves within its own folder's
   files and their descendants, `likely`, instead of being skipped; the
   count stays as a note.
4. `SETTINGS` becomes `swift-grammar-0.7.3/explicit-type-v4+permissive-v1/…`
   (keep the old string as `PREVIOUS_SETTINGS` for the architecture mode,
   which is unchanged); `SCOPE` says what permissive mode adds.
5. The extractor threads `likely` into `Confidence::Likely`.

**Measure first.** The baseline row for this repository, and the Swift
notes' counts (the publication's coverage for `swift_references`: read
`build/Density/MS1/atlas.runtime.log` or dump the publication as
`scripts/run_architecture_oracles.py --dump` does), kept under
`build/MS1/before/`.

**Checks.** The Rust gate; new unit tests in `swift_index.rs` `mod tests`:
(a) a `#if DEBUG` file still yields its declarations and references, and
the module isn't unsafe, in permissive mode only; (b) `let x = Foo()` and
`Foo.make()` resolve to `Foo`'s file as `likely`, an annotation `let x:
Foo` as `exact`; (c) two declarations of `Foo` in two files give
`swift_ambiguous_types`, no edge; (d) architecture mode's output on the
same fixtures is byte-identical to before (snapshot the `Analysis` JSON).
`python3 scripts/test_codegraph_job.py` with a new case in
`test_imports_become_file_edges_and_follow_their_targets`'s style: a Swift
package of three files where `A.swift` calls `B()` and annotates `: C`
gives edges `A → B likely` and `A → C exact`. The oracle dump diff
(parity). The density run after: the bar above, and no other row lower.

**Docs.** MAP_SUPPORT_MATRIX (Swift row: file-level references, likely),
NOON_HELP and MAP_GUIDE (dashed connections and what "likely" means),
ARCHITECTURE (the code graph's edges paragraph), a checklist row.

**Review must probe:** parity of the architecture mode; that no `exact`
edge became `likely`; ambiguity really counted, not resolved to the first;
the cost on this repository (the code graph build's time before and after
from the density JSON's `codegraph_seconds`; at most 2× before).

### MS2: Rust modules and crate paths (RS1)

**Result.** This repository: at least **80 of 114 Rust files with an edge
and 250 resolved Rust edges**; ripgrep: at least **70 of 110 files and 90
edges**. `mod x;` edges are `exact`; `use crate::…`/`super::`/`self::`
and qualified paths to an existing file are `exact` when the crate's
`Cargo.toml` is read, `likely` when the crate was withheld under the old
rules (a `[workspace]` of the kind below, a `build.rs`, attributes).

**Why.** `Runtime/syntax/src/rust_index.rs` accepts a `Cargo.toml` only
with `[package]`, `[dependencies]` and `[workspace]` tables and
`package.{name,version,edition,build}` keys (the closure around
`table.keys().any(|k| !matches!(k.as_str(), "package" | "dependencies" |
"workspace"))`), withholds a crate with a `build.rs`
(`rust_build_configuration_unsupported`), any `.cargo/config`
(`rust_custom_configuration_unsupported`), and a file with any attribute,
macro invocation or `extern crate` (`rust_attributes_macros_unsupported`
sets `excluded`). Real crates have `[dev-dependencies]`, `[features]`,
`[profile.*]`, `[lib]`, `[[bin]]`, `[[test]]`, `[target.'cfg(…)'.…]`,
`[workspace.package]`, `[lints]` (this repository and ripgrep: 13 manifests,
all rejected), and every file has attributes. Result: 0 edges on both.

**Where.** `rust_index.rs`: the manifest closure (`Configuration`), the
walk in `parse_any` (`attribute_item`, `mod_item`, `use_declaration`,
`scoped_identifier`), the resolution (`resolve`: the `configs`/`proofs`
loop, `rust_build_configuration_unsupported`,
`rust_custom_configuration_unsupported`, `rust_workspace_*`), `SETTINGS`;
`codegraph/extract.rs`.

**Change** (permissive mode, as MS1; architecture mode unchanged):
1. The manifest reader ignores tables and keys it doesn't use: it needs
   `package.name` (and `edition` when present, any value), `dependencies`
   (`path` entries only matter), `workspace.members` (globs `crates/*`
   expanded against the inventory), and accepts everything else silently.
   `workspace.package` inheritance (`version.workspace = true`) is fine:
   `version` isn't needed.
2. A `build.rs`, a `.cargo/config(.toml)`, attributes, `cfg` and macros
   don't withhold: the file is read, every `mod` and `use` kept; items
   under `#[cfg(…)]` are kept too (a `mod x;` under two `cfg`s that
   resolves to `x.rs` and `x/mod.rs` keeps both as `likely`). The file's
   edges are `likely` when any of these applied, `exact` otherwise.
3. `use` forms: grouped (`use a::{b, c::d}`) and glob (`use a::*`) are
   expanded to the module paths they name (the glob names its module);
   `use` inside functions and blocks counts (`likely`); `pub use` the same.
4. Qualified paths in bodies (`crate::a::b::f()`, `super::x::Y`) are
   references to the module file they name, `likely`, deduplicated per
   file (one edge per target file, `count` the number of sites).
5. Resolution of a path: `crate` is the nearest ancestor `src/lib.rs` or
   `src/main.rs` (or the file named by `[lib] path`/`[[bin]] path` when
   present), `super` the parent module, `self` the current; a path
   `a::b::c` resolves to the longest prefix that is a file (`a/b/c.rs`,
   `a/b/c/mod.rs`, `a/b.rs`…); an external crate name (not a module of this
   crate, not a `path` dependency) is unresolved `rust_external_crate`.
   `path` dependencies resolve into the other crate's `src/lib.rs`.
6. `SETTINGS` gains `+permissive-v1`; `PREVIOUS_SETTINGS` is the old.

**Measure first.** The baseline rows for this repository and ripgrep; the
counts of `rust_*` diagnostics (`build/MS2/before/`).

**Checks.** The Rust gate; unit tests in `rust_index.rs`: (a) a workspace
manifest with `[profile.release]`, `[workspace.package]` and `[[bin]]` is
read; (b) `#[cfg(test)] mod tests;` and `#[derive(Debug)]` don't withhold
the file; (c) `use crate::{a, b::c}` gives two edges; (d) `crate::x::f()`
in a body gives a `likely` edge; (e) architecture mode byte-identical.
`test_codegraph_job.py`: a Rust crate fixture with a `[workspace]`,
`src/main.rs` (`mod util; use crate::util::helper;`) gives `main.rs →
util.rs exact` (the fixture at `("rs/src/util.rs", …)` in `extract.rs`'s
tests already exists; extend it). Parity dump diff. Density after: the
bars; ripgrep's `codegraph_seconds` at most 2× before.

**Docs.** MAP_SUPPORT_MATRIX (Swift / Rust row), ARCHITECTURE, a checklist
row ("Rust files connected on the whole map: Runtime/src").

**Review must probe:** `crate` root detection on this repository's two
crates (`Runtime` and `Runtime/syntax`); no edge into `target/`; parity.

### MS3: Python scripts beside each other (PY1)

**Result.** This repository: at least **50 of 78 Python files with an
edge and 100 resolved Python edges**; the FastAPI template's Python numbers
unchanged or higher.

**Why.** `python_index.rs` resolves only inside a regular package found
from configuration (`resolve`, ending in `results.pop().ok_or(
"python_unresolved_imports")`). `scripts/` is no package: `import
test_runtime` from `scripts/soak.py` fails (539 such on this repository),
though Python itself puts a script's own folder first on `sys.path`.

**Where.** `python_index.rs` `resolve` and the caller that records the
edge or the `Unresolved`; the notes `python_custom_paths_unsupported` (10
files use `sys.path`: they are still read; their imports resolve by the
rule below) and `python_nested_imports_unsupported` (20: imports inside
functions or `try` count in permissive mode, `likely`).

**Change** (permissive mode only): when no package root resolves a bare
`import x` / `from x import y`, try the importing file's own folder:
`<folder>/x.py`, then `<folder>/x/__init__.py`; the edge is `likely` with
resolver `python_sibling_module`. Dotted names (`x.y`) try
`<folder>/x/y.py`. Nothing outside the repository, nothing through links.
`SETTINGS` gains `+sibling-v1`.

**Measure first / Checks.** Baseline row; unit tests (a sibling import
resolves `likely`; a package import stays `exact`; a name that is both a
sibling and a package module is `python_ambiguous_imports`);
`test_codegraph_job.py` case: `tools/a.py` imports `b` → `tools/b.py`
`likely`; parity dump diff; density after.

**Docs.** MAP_SUPPORT_MATRIX (Python row), checklist row.

### MS4: TypeScript workspace packages (TS1)

**Result.** cal.com: at least **1,500 of 5,026 TypeScript files with an
edge** (261 today), `web_workspace_dependency_unsupported` and
`web_package_exports_unsupported` each below a tenth of today's counts;
excalidraw's numbers unchanged or higher.

**Why.** `Runtime/syntax/src/web_resolve.rs` (`resolve`, the workspace
branch after `let (root, workspaces) = workspace.ok_or(…)`) requires the
importer's `package.json` to declare the dependency as `workspace:*|^|~`,
the exact version, or `file:`; cal.com declares `"*"` and imports
subpaths (`@calcom/lib/constants`) of packages with no `exports`, `main`
or `types`, which the `exports` branch refuses
(`web_package_exports_unsupported` when `subpath` isn't empty).

**Change** (permissive mode only, a flag on the web resolver set by the
code graph's path in `extract.rs`'s `Language::Web` branch):
1. A bare import whose first segment(s) name exactly one workspace member
   (`name` in its `package.json`) resolves to it whatever the importer's
   declared range, or with no declaration at all; `likely` unless the old
   rule's conditions held (then `exact`).
2. Without `exports`: the package root import resolves to `main`/`module`
   /`types` when present, else `index.{ts,tsx,js,mjs}` or
   `src/index.{…}`; a subpath import `@scope/pkg/a/b` resolves to
   `<pkg>/a/b.{ts,tsx,js,mjs}`, `<pkg>/a/b/index.{…}`, or `<pkg>/src/a/b…`;
   `likely`.
3. With `exports`: patterns (`"./*": "./src/*.ts"`) and conditions
   (`import`, `default`, `types`, `require`; the first that is a string)
   are followed, `likely`; a `browser` field no longer refuses.
4. `web_workspace_ambiguous` (two members with one name) stays unresolved.
5. The `SETTINGS`-equivalent for the web analyzer (its settings string in
   `js_index.rs`) gains `+workspace-permissive-v1`.

**Measure first / Checks.** Baseline rows (calcom, excalidraw); unit tests
in `web_resolve.rs` (`"*"` dependency resolves `likely`; subpath without
`exports`; an `exports` pattern); `test_codegraph_job.py` case: a
two-package workspace, `apps/web/a.ts` imports `@acme/lib/util` →
`packages/lib/util.ts` `likely`; parity dump diff (the map's `webimports`
is unchanged); density after; cal.com's `codegraph_seconds` at most 2×.

**Docs.** MAP_SUPPORT_MATRIX (TypeScript row), checklist row.

### MS5: Go on real repositories (GO1)

**Result.** kubernetes (`build/SM17/repos/kubernetes`, 17,904 Go files):
at least **half its Go files with an edge**, the code graph built within
the child's 512 MiB limit; Online Boutique: at least **20 of 29 Go files**.
Publications byte-identical (the Go analyzer also serves the structure
tier's notes) or its adapter version bumped.

**Why.** `go_index.rs`'s `go.mod` reader (`valid = match (directive,
args)`) accepts only `module`, `go`, `toolchain`, `require`, `use`: the
`godebug default=go1.27` line makes the whole module invalid
(`go_configuration_unsupported`), so every import fails; 34 `replace
k8s.io/x => ./staging/src/k8s.io/x` lines are withheld though they name
in-repository modules; `vendor/` (61 MB) consumes the 32 MiB scan budget
(`go_scan_budget`) though vendored inputs are withheld anyway.

**Change** (both modes, since the structure tier's notes come from the same
reader: bump `go_index::SETTINGS` and the structure adapter's version if any
oracle dump changes):
1. Directives that don't affect resolution are accepted and ignored:
   `godebug`, `retract`, `tool`, `ignore`, `exclude`; `toolchain` as now.
2. `replace <module> => <local path>` where the path starts with `./` or
   `../` and stays inside the repository: imports of `<module>/…` resolve
   under that path (the replaced module's own `go.mod` is read there);
   other replacements stay withheld.
3. Files under any `vendor/` folder are neither counted against the scan
   budget nor read; the note counts them.
4. The scan budget scales with the repository: 32 MiB or 2 KiB per listed
   Go file, whichever is larger, capped at 256 MiB; the pair budget
   (`PAIR_BUDGET` 250,000) stays and its cut is said.

**Measure first.** The density run on kubernetes and Online Boutique (add
kubernetes to the command from here on), with the child's peak memory
(`activity.read`'s `codegraph` status has no memory; read it from the
runtime log's `recycle` lines or `ps` during the build), under
`build/MS5/before/`.

**Checks.** The Rust gate; unit tests (a `go.mod` with `godebug` is valid;
a local `replace` resolves; `vendor/` skipped); `test_codegraph_job.py`
case: a module with `replace example.com/lib => ./lib`; parity dump diff
(or the version bump with updated oracles); density after on kubernetes,
Online Boutique and the five others; the kubernetes base build's time and
peak memory in the result.

**Docs.** MAP_SUPPORT_MATRIX (Go row), ARCHITECTURE, checklist row.

### MS6: connections at every zoom of the whole map (MAP1)

**Result.** On the whole map at fit, bundled connections are drawn
between frames (and so between systems): one line per connected pair of
frames, width by the pair's edge count (log scale), solid when its edges
are mostly `exact`, dashed when mostly `likely`; the hovered or selected
frame's bundles are brighter. From 10 pt the file-to-file lines take over
as today (LM8d). A legend (bottom-left of the map) says "N connections ·
M likely · K imports unresolved (Swift 12, Rust 3)" and, when the fit view
caps the bundles, "+P weaker connections hidden". On excalidraw at fit the
291 pairs show; on this repository after MS1–MS3 the new pairs show.

**Runtime.** A new method `project.map.edge_summary` (`id`, `revision`;
capability `whole_map_edge_summary_v1`, inspection lane), served from a new
table the indexer child fills at the end of each base build (schema 8):
`owner_pairs(source_owner TEXT, target_owner TEXT, exact INTEGER, likely
INTEGER, PRIMARY KEY (source_owner, target_owner))`, from `SELECT a.owner,
b.owner, e.confidence, sum(e.count) FROM file_edges e JOIN files a ON a.id
= e.source JOIN files b ON b.path = e.target WHERE e.target IS NOT NULL
GROUP BY 1, 2, 3` (owner NULL as the empty string; pairs within one owner
kept, the app decides). Also `unresolved_by_language(language TEXT PRIMARY
KEY, count INTEGER)` from `file_edges` where `target IS NULL`, joined to
`files.language`. Reply: `{revision, owners: [ids], pairs: [[sourceIndex,
targetIndex, exact, likely]], unresolved: {"Swift": 12, …}, truncated}`,
pairs by `exact + likely` descending, at most 50,000 pairs and 6 MiB (then
`truncated: true`). `invalid_cursor` when the base moved past `revision`,
as `project.map.edges`. Base only: overlays don't change it (say so in
PROTOCOL). Where: `codegraph/store.rs` (schema 8: the two tables, the
migration from 7 adds them empty; `finish_base` fills them),
`codegraph/query.rs` (next to `edges_among`), `server.rs` (the method
dispatch next to `"project.map.edges"`, and the capability string in the
`hello` literal), `index_main.rs` (`base_done` after the fill).

**Core.** `WholeMapEdgeSummary` in `Core/Sources/AtlasCore/WholeMap.swift`
(decoder as `WholeMapEdges`'s), `RuntimeClient.wholeMapEdgeSummary(projectID:revision:)`,
and `wholeMapEdgeSummaryAvailable` from the capability (next to
`wholeMapAvailable` in `RuntimeClient.swift`).

**App.** `ArchitectureMapController`: read the summary after each file set
(`tileFiles[projectID]` at its revision; the same trigger that reads
`project.map.files`, with its backoff), keep it per project; a failure
backs off like the files. `WorkspaceCanvasView`: a new
`drawFrameBundles(_:tiles:block:viewport:…)` called from `drawBlock` for
whole scenes when the frame pitch is under 10 pt (where `drawFileEdges`
isn't drawn): for each pair whose both frames are drawn (`frameByOwner`),
a line between frame centres (a quadratic curve bowed 10 % toward the
scene's centre so overlapping pairs separate), width `1 + log2(count)`
points capped at 6 at scale 1, opacity 0.25–0.6 by count, dashed `[4,
3]` when `likely > exact`, `AtlasTheme.accent` for the hovered/selected
frame's pairs; at most the 400 heaviest pairs at fit (the rest counted in
the legend). Pairs within one frame aren't drawn. The legend is a small
overlay view in `ArchitectureMapViews.swift` next to the Whole map toggle's
row, reading the summary's totals and `unresolved`.

**Checks.** The Rust gate; `test_whole_map_protocol.py`: a new test
`test_edge_summary_counts_pairs_by_confidence` (a repository with two
owners and three edges, one `likely`, gives one pair `[a, b, 2, 1]`, the
`unresolved` counts, `invalid_cursor` after a new base); the schema 7→8
migration test next to the existing ones in `store.rs`; Core tests for the
decoder (malformed replies refused) and for the pair selection (top 400,
the hovered frame's kept); the render probe `scripts/measure_tile_render.sh`
extended with a fit case drawing 400 bundles on the 100,000-file corpus
scene, p95 still under 8 ms on an idle Mac (the LM11 budget); the Debug
build; `verify.sh app`.

**Docs.** PROTOCOL (the method row), ARCHITECTURE (the whole map section:
bundles, the legend), MAP_GUIDE and NOON_HELP (what a bundle and a dashed
line mean), checklist rows ("Bundled connections at fit", "The legend's
counts match the ⓘ coverage").

**Review must probe:** the fill's cost at `base_done` on kubernetes (at
most 5 s; else index `file_edges(target)` is already there, use it);
`invalid_cursor` handling; nothing drawn for pairs whose frame isn't on
screen; the probe's numbers.

### MS7: a stable, connectivity-aware layout (MAP2)

**Result.** On the whole map, connected systems sit near each other: the
groups (and the frames inside each group) are packed in an order that
keeps heavy pairs adjacent, the same for the same input, and the order
doesn't change between two maps of a repository unless the new order is
clearly better, so nothing jumps when a map is re-run. On excalidraw the
`packages/excalidraw` group's neighbours are the groups it imports most.

**Where.** `Core/Sources/AtlasCore/WholeSceneLayout.swift` (`pack`,
`layout`), `ArchitectureWholeScene.swift` (the `SceneLayoutInput` built
with `edges: []`), `SceneLayout.swift` (`SceneEdge`, `SceneLayoutOptions`),
`ArchitectureMap.swift` (the geometry cache `architecture-geometry-v1`),
`ArchitectureMapController` (where the whole scene is laid out and the
summary from MS6 is held).

**Change.**
1. `SceneEdge` gets an optional `weight: Int` (default 0, in the
   canonical form and the digest only when non-zero; schema stays 1).
   The whole scene's input carries one edge per frame pair of the MS6
   summary (`exact + likely` as weight, both directions summed), source
   and target the frame node ids; `WholeSceneLayout` accepts edges now
   (it threw on them).
2. `WholeSceneLayout` version 2: `pack` takes an order instead of
   "tallest first". The order of a set of rectangles with weights: start
   from the heaviest-degree rectangle, then repeatedly append the
   unplaced rectangle with the largest total weight to those placed (ties
   by height desc, then id); rectangles with no edges follow by height.
   Groups are ordered by their summed inter-group weights; frames inside a
   group by their weights within it.
3. Stability: `SceneLayoutOptions` gets `anchorOrder: [String]?` (the
   previous geometry's order of root nodes and, per group, of its
   children, read from the project's cached whole geometry by the
   controller when the group set is the same). The engine keeps the anchor
   order when its adjacency score (the sum of weights of pairs placed in
   the same row and adjacent, or in vertically adjacent rows) is at least
   0.9 × the new order's score; otherwise the new order is used and
   becomes the anchor. The anchor is not part of the view key's digest
   (the cache is keyed on input; the controller passes the anchor
   separately and the result is cached under the input as today).
4. The render probe and `scripts/measure_architecture_layout.swift` run
   the whole layout with weights: 10,000 groups × frames within 1 s.

**Checks.** Core tests (`GraphLayoutTests`/`ArchitectureMapTests`): (a)
three groups with weights A–B 10, B–C 1: A and B adjacent; (b) the same
input twice gives identical geometry; (c) an anchor order within 0.9 of
the best is kept, a worse one replaced; (d) scenes with no edges pack as
before (byte-identical geometry to version 1 for the corpus fixture,
except the engine version in the key). `verify.sh app`; the Debug build;
`measure_tile_render.sh` unchanged numbers.

**Docs.** ARCHITECTURE (the whole map's layout paragraph), SCENE.md if the
input schema's canonical form changed (it does: `weight`), MAP_GUIDE.

**Review must probe:** determinism (no `Dictionary` iteration order in
the ordering), the anchor rule's proof, and the cached geometry's
invalidation (engine version 2 must not reuse version 1 entries).

### MS8: the whole map is the map (MAP3)

**Result.** A project opens on the whole map at fit when its code graph
has files (otherwise on the card overview until it does, then switches
once, unless the user chose). The toggle reads "Structure" ↔ "Whole map";
the user's choice per project is remembered across launches. Find, the
outline, Open, Return, drills, agents' tokens, lit files, conflict links
and the Coordination popover work on it as before. Nothing else changes
on the card overview.

**Where.** `ArchitectureMapController.swift` line ~216
(`ArchitectureMapNavigation(overview: .initialOverview(publication))`),
`setLevel`; `ArchitectureMapViews.swift` `wholeMapToggle` (and its help
text); `WorkspaceLayoutStorage` (`Document`) for the remembered level;
`ArchitectureMapTests.swift` `theWholeMapNavigatesByFramesAndKeepsItsLevel`.

**Change.** On a project's first navigation, when
`wholeMapAvailable` and the project's `tileFiles` (or the publication's
folder counts) hold at least one file, start at `.whole` with a fit;
`WorkspaceLayoutStorage.Document` gains `levels: [String: String]` (project
id → "standard"/"whole") written when the user toggles and read at start;
the toggle's labels; the whole map's loading state ("Reading N files…",
from the controller's file read status) shown where the tiles will be, so
the map never opens blank; the first Fit happens once the tiles exist.

**Checks.** Core tests: the initial level is `.whole` with files and
`.standard` without; the stored level wins; `verify.sh app`; the Debug
build. Checklist rows: "A project opens on the whole map", "Structure
toggle remembered", and the existing whole-map rows (LM7b–LM9b, CO4b).

**Docs.** MAP_GUIDE (the map's first screen), NOON_HELP, ARCHITECTURE
(navigation), the checklist.

### MS9: hub files and the counts in the inspector (small)

**Result.** Selecting a frame or a file on the whole map shows, in the
inspector, its connections: for a frame, the pairs it is in (from the MS6
summary, "imports 120 files in 4 systems · imported by 36"), for a file
its in- and out-edges with confidence (from `project.map.edges` with the
file's owner on both sides, as LM8d reads them), each row opening the
other file. The 10 most imported files of the project ("hubs") are listed
on the repository's inspector page.

**Where.** `Atlas/Views/ArchitectureFileViews.swift` (the file card),
`ProjectInspector.swift`, the controller's summary and edge listings.

**Checks.** Core tests for the counts; `verify.sh app`; the Debug build.
Checklist rows.

### MS10: communities (MAP4)

**Result.** A "Colour by" control next to the Whole map toggle: Structure
(today's colours) or Communities. With Communities, each frame is tinted
by the community its owner belongs to (a palette of 12 distinct hues,
deterministic by community rank), a legend lists the communities named by
their largest owner's title with their file counts, and the inspector
names a community's hub files. Communities come from the runtime, so
every client sees the same ones.

**Runtime.** At `base_done`, after MS6's fill: Louvain over the
`owner_pairs` graph (undirected, weight `exact + likely`), implemented in
`codegraph/communities.rs` with no new crate: nodes visited in sorted
owner order, local moves until no gain or 20 passes, then aggregation,
repeated until stable (at most 10 levels); resolution 1.0; a fixed
tie-break by owner id, so the result is a function of the input. Table
`owner_communities(owner TEXT PRIMARY KEY, community INTEGER, rank
INTEGER)` (schema 9; `rank` orders communities by files held). Hubs: the
10 files with the most in-edges per community (`community_hubs(community,
path, in_edges)`). Method `project.map.communities` (`id`, `revision`;
capability `map_communities_v1`): `{revision, communities: [{rank, owners:
[ids], files, hubs: [[path, in_edges]]}]}`. `invalid_cursor` as the
others. Bound: 10,000 owners, 1,000,000 pairs, 5 s; past them
`{status: "limited", reason}` and no communities.

**Core and app.** `WholeMapCommunities` decoder; `RuntimeClient`; the
controller reads it with the summary; `WorkspaceCanvasView` tints frames
(fill colour mixed 35 % with the community hue) when the lens is on; the
control and legend in `ArchitectureMapViews.swift`; the lens choice
remembered with MS8's `levels` (a `lenses` map).

**Checks.** The Rust gate; unit tests for Louvain (two triangles joined
by one edge give two communities; a deterministic result over shuffled
input order; the empty graph); `test_whole_map_protocol.py`: communities
of a three-owner fixture; Core decoder tests; `verify.sh app`; the Debug
build; the kubernetes `base_done` time with communities (at most 10 s more
than MS6's).

**Docs.** PROTOCOL, ARCHITECTURE, MAP_GUIDE (what a community is and isn't:
"files that import each other more than the rest; not a system"),
NOON_HELP, checklist rows.

### MS11: close the sprint

1. The density table after everything, in the worktable's State, beside
   the baseline above (`build/Density/final/`).
2. Every checklist row the sprint added, listed under "Waiting on the user"
   as the final hands-on: this repository and excalidraw, opened in Play,
   the whole map at fit with bundles, zoomed to files, Structure toggle,
   communities, a task running (its token on a tile).
3. `docs/HISTORY.md` gets the sprint's summary; this file is removed; the
   worktable's Next returns to the roadmap (JV1, KT1, SK2c, FOLLOW_UPS.md).
4. A short written report for the user: what each repository's map shows
   now, the numbers, what stayed unresolved and why.

## What the executor must not do

- Change the card overview's connections (CG5 is out) or the map
  publications' meaning without a version bump.
- Resolve an ambiguous name to one of its candidates.
- Skip a review or merge with an open major.
- Start the hands-on early: the user looks once, at MS11.
