# synthetic/unrelated-get

- **Corpus:** none. A synthetic repository in `files.json`, written for this
  fixture. It contains no third-party code.
- **Pinned commit:** none. Tests materialize `files.json` and commit it.
- **License:** the Atlas repository's own.
- **Scope:** `full`. Its subject is call recognition: a name is never a role,
  and an HTTP client call with an unknown URL is unresolved, not invented.

## Repository

| File | Content |
| --- | --- |
| `pyproject.toml` | Project `inventory-sync`, dependency `requests`, and `[project.scripts] inventory-sync = "inventory_sync.cli:main"`. |
| `inventory_sync/store.py` | Local functions `get` (`dict.get`), `fetch` (list index), `request` (`list.pop`), and `lookup(requests, sku)`. In `lookup`, the parameter `requests` shadows the HTTP library, and `requests.get(sku)` is `dict.get`. |
| `inventory_sync/cli.py` | `import requests` at module level. `main` calls the four store helpers, then calls `requests.get(snapshot_url, timeout=10)`, where `snapshot_url = args[0]` comes from argv. |

## Expected

| Ticket | Facts |
| --- | --- |
| SM06.0 | `repository` `unrelated-get`. |
| SM06.1 | `application` `inventory-sync`: runnable, because `[project.scripts]` declares an entry point (`pyproject.toml:2`, `:9-10`). |
| (deferred) | Coverage note `unresolved_destination` on `inventory-sync` for `cli.py:14`. It is not in the oracle; see "Deferred expectation". |

- **Relations:** none apart from `contains`. `calls`, `configured_endpoint`,
  `reads`, `writes`, `binds` and every deployment family are complete with
  none.
- **Contexts:** none, and the list is complete.
- **Complete kinds:** `application`, `library`, `interface`, `setting`,
  `datastore`, `channel`, `ingress` and `build_step`.

## Forbidden

- **Interfaces** `get`, `fetch` and `request`.
- **An `external_endpoint` named `snapshot_url`,** after the variable.
- **A datastore named `pending`,** after the dict literal.
- **`calls`** at each local helper call. This includes `store.lookup`, whose
  `requests.get` is a shadowed parameter.
- **Any `calls` or `configured_endpoint` edge** from the real `requests.get`.

## Judgment calls

1. **Only the real HTTP call gets the note.**
   - In `cli.py:14`, `requests` resolves to the module imported at `cli.py:3`,
     and is not rebound in `main`. It is therefore the HTTP client, and its
     destination comes from argv, which is unresolved.
   - In `store.py:18`, `requests` is the parameter of `lookup`. It is not a
     client call, so it must not produce a call or a note.
2. **Ticket SM14.**
   - `calls` and client-call recognition first arrive in Stage 6. SM14 is the
     first ticket that resolves client destinations and withholds dynamic ones.
     It builds on SM11's bounded Python binding (imports, shadowing), which is
     what tells the two `requests.get` calls apart.
   - SM11 makes no call claims, so no earlier ticket may emit this note.
3. **Note, not entity.** The unresolved destination is a coverage note on the
   package that owns `cli.py`. The protocol would also allow an
   `external_endpoint` with `unresolved: unresolved_destination`, but no edge
   can join it (`calls` is complete with none). So `external_endpoint` is
   deliberately left out of `complete.kinds`; only the variable-named endpoint
   is forbidden.
4. **The entry point is not a build step.** `[project.scripts]` declares a
   console entry point. It is none of the three build-step sources: a
   `package.json` script, an Xcode run-script phase or a Dockerfile `RUN`.

## Not enumerated

- **Source groups.**
- **`imports`:** for example `cli.py` imports `inventory_sync.store`.
- **Any `component` entities** for modules.

The schema cannot forbid a second `unresolved_destination` note on the same
subject for `store.py:18`. SM14 tests should assert that the note's evidence is
only `cli.py`.

## Deferred expectation

SM14 covers TypeScript and JavaScript only, and no planned ticket adds Python
HTTP-client calls. So the `unresolved_destination` note for `cli.py:14` is kept
here, not in `expected.json`. Python client-call recognition is on the
post-release backlog. A future ticket in the oracle would switch off this case's
completeness checks, and `calls` being complete with none is the guard that
matters most here.

The forbidden facts hold either way.
