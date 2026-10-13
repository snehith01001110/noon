# synthetic/database-folder

- **Corpus:** none. A synthetic repository in `files.json`, written for this
  fixture. It contains no third-party code.
- **Pinned commit:** none. Tests materialize `files.json` and commit it.
- **License:** the Atlas repository's own.
- **Scope:** `full`. Its subject is SM06.0's "a `database` directory is a source
  group, nothing more".

## Repository

| File | Content |
| --- | --- |
| `README.md` | Prose only. |
| `db.go` | `package ledger` with a map variable `db`, plus `Save` and `Load`. There is no `go.mod`. |
| `database/models.py` | A dataclass `Note` and a class `Database` that wraps a Python list. |
| `database/schema.sql` | A `CREATE TABLE notes` that nothing executes. |

Nothing declares a datastore: there is no Compose file, no image, no manifest,
no connection string and no driver.

## Expected

| Ticket | Facts |
| --- | --- |
| SM06.0 | `repository` `database-folder`. |
| SM06.0 | `source_group` `database`, contained by the repository. `graph_config::discover` gives it the directory fallback area key `database`, because the folder holds source files (`.py`, `.sql`). |

- **Contexts:** none. The list is complete.
- **Relations:** none apart from `contains`. Every other family except `imports`
  is in `complete.families`.
- **Complete kinds:** `application`, `library`, `datastore`, `channel`,
  `external_endpoint`, `ingress`, `build_step` and `setting`, none of them
  expected.

## Forbidden

- **Datastores:**
  - `database`, named after the folder;
  - `Database`, named after the class;
  - `db`, named after the Go variable or file;
  - `notes`, named after the SQL table.
- **An application named `database`:** a source group must not be promoted to a
  system because of its name.
- **`reads`/`writes`:** forbidden for the list append, the map assignment and
  the list comprehension in `select`.

## Judgment calls

1. **`datastore` is complete with none expected,** not just forbidden by name.
   A datastore could be invented under any name, so only completeness rules it
   out.
2. **An unexecuted `.sql` file declares no datastore.** A schema file names
   tables, but declares no engine, deployment or connection. It stays a source
   file of the `database` group.
3. **No Go module.** `db.go` uses a non-`main` package and there is no `go.mod`.
   This way, no SM16 Go adapter can claim a module or binary entity, and
   `application` and `library` can be complete.
4. **Repository name.** Synthetic cases name the repository after the case, as
   the materialized directory. If tests materialize under another directory
   name, they should match the single `repository` entity by kind alone.

## Not enumerated

- **The root-files source group.** `README.md` and `db.go` sit at the root, so
  `discover` makes the area `.` ("Project files"). The naming convention says
  "named by their directory", which does not fix a name for the root. The group
  is therefore not listed, and `source_group` is not in `complete.kinds`.
- **`legacy_area_key` values,** which are not part of oracle matching.
- **`imports` and code-level `component` entities.** `models.py` imports only
  `dataclasses`, and `db.go` imports nothing. They are not this case's subject.
