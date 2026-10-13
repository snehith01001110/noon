# SM06.1 — JavaScript/TypeScript and Python package declarations — October 12, 2026

Result: the structure tier now declares npm and Python packages, workspaces,
scripts and local dependencies, following the conventions the oracles settled.
Every corpus and synthetic oracle case that can be written to this volume passes
at SM06.1. Ticket: [execution plan §SM06.1](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off; matches the plan's Opus high+ tag.

## Source

**`Runtime/src/architecture/packages.rs`** (adapters `npm` and `python`; reads
only kept manifests, never runs a package manager):

- **Packages.** A `package.json` (outside `node_modules`) or a `pyproject.toml`
  with `[project]` is an unhomed entity:
  - **Name:** `name`, else the directory.
  - **Ownership:** it owns its directory. A root package owns `""`.
  - **Kinds:**
    - npm: `application` for a `bin`, or for a `start`/`dev` script plus a known
      app framework in `dependencies` with no main/module/exports. Otherwise
      `library`.
    - Python: `application` for `[project.scripts]`/`gui-scripts` or a
      `[tool.fastapi] entrypoint`.
  - **Proof:** each package cites its `"name"` member, or its `name =` line.
- **Workspaces.**
  - **npm:** `workspaces` (array or `{packages}`), or `[tool.uv.workspace]`
    members and excludes for Python. Either makes an `npm`/`python` context whose
    input is the root manifest.
  - **Globs:** `*` matches within a segment, `**` across segments, and `!`
    negates. They are expanded against real package directories.
  - **Members:** each member occurs in the context.
  - **Unmatched patterns:** produce a `workspace_glob_unmatched` note.
  - **Aggregating roots:** a root that only aggregates (no
    main/module/exports/bin/files and no runtime `dependencies`) is the context
    only.
- **Scripts.** Each `package.json` script is a `build_step` named
  `script <name>`, `scripted_build_unresolved`, and cites its member.
  - It sits under its package (`contains`).
  - For an aggregating root, it is homed in the context.
  - It carries no `detail`: command text is withheld until redaction covers
    command-line forms (see Limits).
- **Local dependencies** (`references`, citing the dependency member):
  - **npm sources:** `workspace:`, `file:` and `link:` specifiers to a package
    directory, or a same-workspace member whose version satisfies the range
    (`*`, exact, `^`, `~`, `x`, `>=`). `devDependencies` carry a
    `build_scope dev` condition. Peer dependencies do not count.
  - **Python sources:** `[tool.uv.sources]` entries with `workspace = true` or a
    `path`.
- **Coverage:** an `unsupported_construct` note for unparseable manifests and for
  pnpm workspace YAML, which has no YAML reader until SM10.1.

**Worker:**
- Merges the declarations, with a coverage record and an adapter version per
  adapter that produced anything.
- Moves each top-level source group under the deepest package that covers it.

**Contract:** the root `""` may be owned by a root `application`/`library`
package as well as by the repository, which still owns it too. Rust, Swift, the
vector set (130 vectors, including `valid-root-package`) and `PROTOCOL.md` were
updated.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 199 passed (after both repair rounds) |
| `cargo clippy -D warnings`, `cargo fmt` | Clean |
| New unit tests | Pass: globs and ranges, JSON member spans, an end-to-end workspace fixture, byte-exact citations, determinism |
| Oracle runner, `--ticket SM06.1 --corpus …` | 17 passed, 0 failed, 1 skipped (`raw-paths`: APFS) |
| Live suites, `test_architecture_worker.py` and `test_architecture_protocol.py` | OK |
| Swift architecture suite with the live bridge | 13 passed |

The end-to-end workspace fixture covers:
- an aggregating root, with root scripts homed in the context;
- library and application kinds by `bin` and by framework;
- `workspace:`, version-range and `file:` references, and dev conditions;
- a non-member, `node_modules` exclusion, a uv member and an unmatched-glob note.

At SM06.1 the corpus cases with completeness enforced (excalidraw, taxonomy,
node-express-realworld and the declaration synthetics) pass completeness for
kinds, families and contexts.

## Review

One light fresh review of `7a2d071`. It confirmed:
- no command-text leaks;
- name sanitization;
- dropped `file:` escapes;
- malformed manifests become notes;
- valid containment after re-parenting;
- determinism.

It found four majors, all repaired:
1. **A tiny hostile manifest failed the whole tier.** Three causes:
   - a script name past the 4 KiB identifier limit;
   - more than 1,000 workspace contexts;
   - an exponential workspace glob, which timed out at 120 s.

   Repairs:
   - IDs fall back to a hashed local part (`<adapter>:h.<sha256>`).
   - The adapters stop at 40,000 entities, 80,000 relations and 500 contexts,
     with an `analysis_budget` note. A reference needs both of its endpoints.
   - The glob matcher is polynomial (two-pointer segments plus a memoized walk),
     with at most 256 patterns of at most 1 KiB each.
   - The worker rebuilds without declarations, with a reason note, if a
     publication would fail validation, exceed a decode count
     (`validate::exceeds_limits`) or pass 48 MiB.
   - Source groups whose key is past the 4,000-byte legacy-key grammar are left
     out.
2. **Byte-prefix membership.** `apps-legacy` joined the `apps` workspace.
   Membership now compares whole path segments (`inside`).
3. **Quadratic work.** 4,000 packages took 121 s. The fixes are a path→digest
   index, evidence and relation ID sets, an index of member spans, and a
   directory→package map.
4. **A tooling-only root `package.json` took over Python repositories.** A root
   package now owns `""` and gathers source groups only with runtime facts:
   - npm: runnable, main/module/exports/bin, or runtime dependencies;
   - Python: any `[project]`.

   Otherwise it owns only its manifest. The rule is in the fixture README
   conventions.

Also fixed:
- uv source names are matched with PEP 503 normalization;
- `[project]` must be a table.

New tests replay the reviewer's repros. The hostile manifests publish in 0.75 s.

**Confirmation round 1** found two more majors, now repaired:
1. **Hostile inputs could still time out the tier, and a timeout has no
   fallback.** Two causes:
   - line numbers rescanned the manifest for every evidence record;
   - TOML key lookups rescanned the file;
   - total glob work was unbounded.

   Repairs:
   - A cached newline index (binary search) and a one-pass TOML key index.
   - Glob runs of `**` collapse to one, patterns are capped at 64 segments, and a
     global glob-work budget stops with an `analysis_budget` note.
   - The reviewer's 1 MiB manifest (25,000 scripts and 40,000 `file:`
     dependencies) and the 256 deep-pattern case together take 1.9 s in debug.
     Before, each timed out at 120 s.
2. **The 48 MiB fallback dropped every package from a large monorepo.**
   - Declarations now get a budget of entities, relations and canonical bytes:
     what the source groups leave of the decode limits and the 48 MiB budget.
   - Records go in by value: every package (npm, then Python), then
     references, then scripts.
   - Evidence is created only when its record is accepted, and a relation needs
     both endpoints.
   - A tight budget therefore trims scripts and keeps every package (unit test).
     The all-or-nothing fallback remains only as a last resort.

Also fixed: the fallback note passes the same text check as every other note.

**Confirmation round 2** (the same reviewer, short): **PASS, no majors.** It reran
every probe against a debug build of `0e25439`:

| Probe | Result |
| --- | --- |
| 1 MiB manifest (25k scripts, 40k `file:` deps) | 12.6 s, valid |
| 256 deep `**` patterns | 13.8 s; refused by the segment cap, with a note |
| 63-segment alternating patterns (new) | 4.8 s; the glob-work budget fires, with a note |
| 4000 packages, 45k files | 39.0 s; every package kept, scripts trimmed, note |
| 60k scripts | 23.7 s, trimmed to the budget |

The earlier repros (cases1, cases2 and cases4) still pass.

One non-blocking gap was noted: there is no separate evidence-count budget. Only
an extreme input could push evidence past 100k and trigger the last-resort
fallback, because the byte budget keeps records well below that.

## Limits

- **Script commands are withheld.** The SM03 limit still applies: the redaction
  scanner does not cover `--password <value>`, `Authorization: Bearer …` or
  `Pwd=…`. Scripts therefore publish their names only.
- **pnpm workspaces** wait for the SM10.1 YAML reader.
- **Version ranges** outside the supported forms are treated as not local.
