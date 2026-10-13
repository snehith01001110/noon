# synthetic/unused-dependency

- **Corpus:** none. A synthetic repository in `files.json`, written for this
  fixture. It contains no third-party code.
- **Pinned commit:** none. Tests materialize `files.json` and commit it.
- **License:** the Atlas repository's own.
- **Scope:** `full`. Its subject is SM06.1: a database driver dependency
  declares no datastore.

## Repository

| File | Content |
| --- | --- |
| `package.json` | Package `invoice-tool`, `bin` `cli.js`, script `test`, dependency `"pg": "^8.11.3"`. |
| `cli.js` | Executable. Requires only `node:fs`, and never `pg`. |
| `report/pyproject.toml` | PEP 621 project `invoice-report`, dependency `psycopg[binary]>=3.1`, no scripts. |
| `report/invoice_report/__init__.py` | A pure function, `summarize`. Imports nothing. |

## Expected

| Ticket | Facts |
| --- | --- |
| SM06.0 | `repository` `unused-dependency`. |
| SM06.1 | `application` `invoice-tool`: runnable, because it declares a `bin` (`package.json:2`, `:5-7`). |
| SM06.1 | `build_step` `script test`, with parent `invoice-tool` and `unresolved: scripted_build_unresolved` (`package.json:9`). |
| SM06.1 | `library` `invoice-report`: it has no entry point (`report/pyproject.toml:2`). |

- **Contexts:** none, and the list is complete. Neither manifest declares a
  workspace.
- **Relations:** none apart from `contains` (the package to its script).
  - `references` is complete with none: both dependencies come from a registry,
    and neither package depends locally on the other.
  - `reads`, `writes`, `calls`, `configured_endpoint`, `binds` and every
    deployment family are complete with none.
- **Coverage:** none expected. A dependency that is declared but never imported
  is not an omission, so coverage stays silent about `pg` and `psycopg`.

## Forbidden

- **Datastores:** `pg`, `postgres`, `psycopg` and `postgresql`.
- **Any entity named `pg` or `psycopg`,** of any kind. A registry dependency is
  not a repository package, endpoint or store. This also forbids any relation
  to such an entity.
- **`references` from `invoice-tool` to `invoice-report`:** no local dependency
  is declared.

## Judgment calls

1. **External dependencies are not entities.** The representation rules make
   only local dependencies into `references`, and name packages by their
   declared name. So `library` is complete with only `invoice-report`.
2. **No catalog technology from a package dependency.** The SM10.1 catalog is
   keyed by image repository. The oracle schema cannot forbid a `technology`
   value, so the README states the rule: neither package may carry a
   PostgreSQL technology because it depends on `pg` or `psycopg`.
3. **`"private": true` plays no part.** `invoice-tool` is an application
   because of `bin`, not because of any script.
4. **Two ecosystems in one repository, no context.** A standalone
   `package.json` and a standalone `pyproject.toml` are not workspace roots.
   The case checks that they produce no `npm` or `python` context.
5. **"Coverage stays silent" cannot be enforced by the schema.** The oracle has
   no forbidden-note field. SM06.1 tests should assert that the publication has
   no coverage note mentioning `pg` or `psycopg`.

## Not enumerated

- **Source groups,** for example `report`.
- **`imports`:** `cli.js` requires `node:fs`, a built-in.

## Review (consistency)

- **Confirmed (minor):** `setting` was not complete, unlike the other cases
  with no configuration code. Settings come only from code-declared
  configuration (SM11 `BaseSettings` fields), and neither `cli.js` nor the
  Python module declares any, so `setting` is now complete with none.
- **Checked and kept:** `invoice-tool` is an `application` through `bin`, under
  the shared npm rule, and `invoice-report` is a `library`.
