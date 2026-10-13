# infrastructure-only

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `full`, tickets SM06.0 and SM10.1.

## What it covers

A repository whose only file is `compose.yml`. It declares two services with
public images: `db` (`postgres:16`, port `5432:5432`, inline environment) and
`cache` (`redis:7-alpine`). There is no source code.

## Expected

- The repository entity (SM06.0), and its only `source_group`, the root group
  `Project files`, which holds `compose.yml` (SM06.0).
- The default Compose context, with inputs `["compose.yml"]` and no profiles
  (SM10.1). There is no override file. `complete.contexts` is true.
- Two `datastore` services homed in that context:
  - `db`, with technology `postgresql` (basis `image_repository` `postgres`);
  - `cache`, with technology `redis` (basis `image_repository` `redis`).
- The `ingress` `5432:5432`, parented under `db`.
- Exhaustive kinds: every kind except `repository`. Only the group, the two
  datastores and the ingress exist. No application, library, `setting`,
  endpoint or build step exists.
- Exhaustive families: every family except `contains`. None appears.

## Forbidden

- A `datastore` named `PostgreSQL`. The catalog label is technology, not the name.
- An actor named `User` in front of the port.
- An entity of any kind named `app`, taken from `POSTGRES_DB`.
- Any relation between `db` and `cache`.
- The text `fixture-inline-secret`, an inline value under `POSTGRES_PASSWORD`.

## Judgment calls

- **The catalog IDs are proposed.** SM10.1 has not written the catalog yet. The
  IDs follow the shared vector `technology.id: "postgresql"`, and `redis` is the
  obvious ID. SM10.1 should keep these IDs or update this oracle in the same
  change. `fastapi-default` currently records `postgres` for the same image, so
  one of the two must change.
- **The secret is fake and inline.** It is in `compose.yml`, not `.env`. SM10.1's
  pass criteria require redaction of inline credentials too.
- **The context name is informational.** `default` is not a match key.
- **The repository entity is named after the case.**

## Not enumerated

- The `contains` relations, beyond the group's `parent`.

## Review (fresh)

A fresh review re-derived every fact from `files.json` against the settled
conventions.

- **Confirmed (minor):** the root group was left out as "unsettled". The fixture
  README now names it `Project files`. It is expected, and `source_group` is
  complete, because `compose.yml` is the only file and sits at the root.
- **Confirmed (minor):** settings were "not enumerated". Under the settled
  convention, Compose `environment` entries are never `setting` entities, so
  `setting` is now complete with none. With no code, `binds` cannot appear
  either.
- **Confirmed (minor):** completeness covered only some kinds and families. In a
  Compose-only repository with no code, nothing else can be proven, so every
  kind but `repository` and every family but `contains` is complete.
- **Confirmed (minor):** only an `application` named `app` was forbidden. A
  `datastore` named `app` (the database inside postgres) is the more tempting
  error, so the kind restriction is dropped.
- **Unresolved, reported:** the `postgresql` technology ID matches the shared
  vector but not `fastapi-default` (`postgres`).
- **Checked and kept:**
  - The default context inputs are `["compose.yml"]`.
  - `db` and `cache` are datastores by exact image repository.
  - The ingress `5432:5432` sits under `db`.
  - No `db` ↔ `cache` relation exists.
  - The inline secret is forbidden text.

## Review (consistency)

- **Resolved:** the `postgresql` versus `postgres` question below. The fixture
  conventions adopt `postgresql` (the shared vector), and `fastapi-default` now
  uses it, so this case needed no change.
