# synthetic/ambiguous-hosts

- **Corpus:** none. A synthetic repository in `files.json` with one file,
  `compose.yml`, written for this fixture.
- **Pinned commit:** none. Tests materialize `files.json` and commit it.
- **License:** the Atlas repository's own.
- **Scope:** `full`. Its subject is SM10.1's configured-endpoint resolution when
  a host name is ambiguous.

## Repository

`compose.yml` declares four services on one network, `backend`:

| Service | Image | Notes |
| --- | --- | --- |
| `web` | `example/web:1.4` | Port `"8080:8080"`. Environment `CACHE_HOST: cache` and `SEARCH_URL: http://search:9200`. |
| `cache-a` | `redis:7` | Network alias `cache`. |
| `cache-b` | `redis:7` | The same network alias, `cache`. |
| `search` | `example/search:2` | |

## Expected (all SM10.1 except the repository, SM06.0)

- **Context:** the default Compose context, inputs `["compose.yml"]`, no
  profiles. There is no override file. The context list is complete.
- **Services:** `web` and `search` are applications with `technology: null`,
  because `example/*` is not in the catalog. `cache-a` and `cache-b` are datastores with
  technology `redis` (image repository exactly `redis`).
- **Ingress:** `8080:8080`, under `web`.
- **`configured_endpoint` `web → search`:** label `SEARCH_URL`, in the default
  context. The URL host `search` names exactly one same-context service on a
  shared network.
- **Coverage note `ambiguous_host` on `web`,** citing `CACHE_HOST: cache` and
  both alias declarations.
- **Complete families:** `configured_endpoint` (exactly the one edge),
  `starts_after` (none, since there is no `depends_on`), `routes` and every
  code-level family.
- **Complete kinds:** `application`, `library`, `datastore`, `ingress`,
  `channel`, `external_endpoint`, `build_step`, `setting` and `component`.

## Forbidden

- **`configured_endpoint` `web → cache-a` and `web → cache-b`:** either one
  would be a guess.
- **Any entity named `cache`:** an alias is a host name, not a service. This
  also rules out a placeholder destination for the ambiguous value.
- **`search` or `web` as a datastore:** neither the name nor port 9200 makes
  `search` a store.

## Judgment calls

1. **Network aliases count as host names.** A Compose network alias is a DNS
   name on that network, just like the service name. A host is resolved when
   exactly one same-context service answers to it on a network shared with the
   consumer. When two services answer, it is `ambiguous_host`. When none
   answers, there is no edge.
2. **The note's subject is the consumer, `web`.** The ambiguous value is
   declared there. The cited lines are the env entry and both aliases.
3. **No `profile_active` or other conditions on the edge.** There are no
   profiles in this file.
4. **Context name.** The context is named after its first input,
   `compose.yml`. Contexts match by `(kind, inputs, profiles)`, so the name is
   not compared.
5. **No technology for `example/*` images,** and no `reference` is asserted.
   The oracle schema does not carry the `reference` field.

## Not enumerated

- **Networks,** which are not entities.

## Review (consistency)

- **Confirmed (minor):** `web` and `search` carried no `technology` field ("no
  claim"), while `compose-without-override` and `fastapi-deploy` record `null`
  for uncataloged images. They are now `null`.
- **Confirmed (minor):** `setting` was left open as unsettled, but the fixture
  conventions settle it: Compose `environment` entries are never `setting`
  entities. `setting` is complete with none, as in the other Compose cases.
  `component` is complete too: there is no `build:` or Dockerfile.
- **Checked and kept:** "when none answers, there is no edge" agrees with the
  shared convention for unresolvable addresses, now applied in
  `compose-without-override` as well. The context name `compose.yml` is
  informational.
