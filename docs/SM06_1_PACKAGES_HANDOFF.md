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
| `cargo test` | 195 passed |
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

REVIEW_PENDING

## Limits

- **Script commands are withheld.** The SM03 limit still applies: the redaction
  scanner does not cover `--password <value>`, `Authorization: Bearer …` or
  `Pwd=…`. Scripts therefore publish their names only.
- **pnpm workspaces** wait for the SM10.1 YAML reader.
- **Version ranges** outside the supported forms are treated as not local.
