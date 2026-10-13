# SM06.0 — source structure fallback and ownership — October 12, 2026

Result: every repository's structure publication now carries `source_group`
entities taken from the existing grouping discovery, each with its legacy area key.
Ownership reproduces that discovery's file membership exactly. A new oracle runner
checks real publications against the hand-reviewed oracles for each ticket. Ticket:
[execution plan §SM06.0](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: Claude Opus 5.5 / xhigh, Ultracode off. This matches the plan's Opus high+
tag.

## Source

**`Runtime/src/architecture/structure.rs`:**
- **Discovery:** calls `graph_config::discover` with an empty configuration and no
  effective deadline, so only `dir:` and `module-family:` groups exist. Discovery
  is deterministic and bounded by its input.
- **Entities:** each group becomes a `source_group`:
  - `structure:<kind>:<suffix>`;
  - its name sanitized and redacted;
  - `legacy_area_key` `<kind>:<suffix>`, without the project segment.
- **Ownership:**
  - A directory group owns its directory as a prefix.
  - The root group (`Project files`), Python module families and any group
    whose prefix would capture a file placed elsewhere own their member files.
  - A loop checks that the publication's owner rule (longest path, then
    smallest ID) yields the discovered group for **every** file, and switches
    capturing groups to file lists until it does.
  - Over 256 owned paths, the list is truncated, with an
    `owned_paths_truncated` note naming the group.
- **Containment:** a group sits under the nearest ancestor directory group whose
  paths cover its own, otherwise under the repository.
- **No analyzable language:** a repository with no file Atlas analyzes gets an
  `unsupported_construct` note.

**`worker.rs`:** merges the groups, relations and notes into the structure
publication, with canonical entity, relation and note order. Notes are capped at
64, with `omitted_notes`, and coverage counts are set.

**`scripts/run_architecture_oracles.py`** (new):
- Materializes each oracle case in a temporary repository named after its
  repository entity:
  - a corpus case is cloned at its pinned commit;
  - a synthetic case is built from `files.json`, including symlinks and
    gitlinks.
- Publishes it through a private runtime.
- Checks every expected fact tagged with `--ticket` or an earlier ticket, every
  forbidden entity, relation and text value, and completeness once the case's
  highest-tagged ticket has landed.
- `verify.sh` runs the synthetic cases. Corpus cases need `--corpus <dir>`.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 191 passed |
| `cargo clippy -D warnings`, `cargo fmt --check` | Clean |
| New `structure.rs` unit tests | Pass: ownership parity with discovery for every file, nesting, reversed-input identity, project-ID independence, truncation note, unsupported-language note |
| Oracle runner, `--ticket SM06.0 --corpus …/repos` | 17 passed, 0 failed, 1 skipped (`raw-paths`, which cannot be written to APFS) |
| Oracle runner, synthetic cases only | All pass |
| `test_architecture_worker.py`, `test_architecture_protocol.py` | OK; shape assertions now expect the fallback source group |
| Swift architecture suite with the live bridge | 13 passed; the live bridge now also checks that `README.md` is owned by `Project files` |

The corpus runs cover Atlas, ripgrep, FastAPI (default and deploy), taxonomy,
node-express-realworld and excalidraw. Each publishes a non-empty structure tier
that satisfies its SM06.0 facts and forbidden facts. A `database` directory is a
source group and nothing more.

## Review

REVIEW_PENDING

## Limits

- The ownership parity check runs inside the worker for every publication. It
  costs one pass over the files per correction round; rounds only switch prefix
  owners to file lists, so they end.
- No imports edges belong to this tier; they arrive in SM14/SM15.
- No app launch, push or publication.
