# compose-without-override

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `full`, ticket SM10.1.

## What it covers

Two Compose files and no override file:
- `compose.yml` has three services:
  - `proxy` (`nginx:1.27`, port `8080:80`, `depends_on: [api]`);
  - `api` (`ghcr.io/example/api:1.0`, `DATABASE_URL: postgresql://db:5432/app`,
    `depends_on: db` with `service_healthy`);
  - `db` (`postgres:16`).
- `docker-compose.prod.yml` has one service, `api` (`DB_HOST: db`, port
  `${API_PORT:-8000}:8000`).

## Expected (SM10.1)

- Exactly two contexts (`complete.contexts` is true):
  - **default**, with inputs exactly `["compose.yml"]`. No `*.override.*` file
    exists, so nothing is merged.
  - **prod**, a standalone context with inputs `["docker-compose.prod.yml"]`. It
    is not default and not merged.
- These entities:
  - default: `proxy` (application), `api` (application), `db` (datastore,
    `postgresql`), and the ingress `8080:80` under `proxy`;
  - prod: `api` (application, a separate entity), and the ingress
    `${API_PORT:-8000}:8000` under it.
- These relations:
  - `starts_after` proxy → api (default, label not pinned);
  - `starts_after` api → db (default, label `service_healthy`);
  - `configured_endpoint` api → db (default, label `DATABASE_URL`).
- `proxy` and both `api` entities have technology `null`. Their images (`nginx`,
  `ghcr.io/example/api`) are not in the SM10.1 catalog list.
- Exhaustive kinds: `application`, `library`, `component`, `setting`,
  `datastore`, `channel`, `ingress`, `build_step` and `external_endpoint`.
  `interface` stays open for an unresolved prod `DB_HOST`.
- Exhaustive families: every family except `contains`.

## Forbidden

- In the prod context, an `application` or `datastore` named `db`, or any
  entity named `proxy`.
- An ingress named `8000:8000`, which would be a substituted default.
- Any relation from prod `api` to default `db`.
- Any `configured_endpoint` from prod `api` in the prod context (`DB_HOST: db`
  names no prod service).
- These relations:
  - `routes`, `configured_endpoint` or `calls` proxy → api;
  - `routes`, `calls`, `reads` or `writes` api → db, which leaves the
    `configured_endpoint` and the `starts_after`;
  - any relation between the two `api` entities, in either direction.

## Judgment calls

- **nginx is not in the catalog.** The SM10.1 list omits nginx, so `proxy` is an
  `application` with no technology. Its name and image never make it a router.
- **`api` has an image.** It has an image rather than `build:`, so no Dockerfile
  context (SM10.2) appears and `complete.contexts` stays exact.
- **`configured_endpoint` is exhaustive.** Prod `DB_HOST: db` names no
  service in its own context, so it yields no edge (fixture convention, as in
  `exclusive-profiles` and `fastapi-deploy`). A producer may record it as an
  unresolved `interface` or a coverage note, never as an `external_endpoint`.
- **The short-form `depends_on` label is not pinned.** It may be absent or
  `service_started`.
- **The prod context is named after its file.** The context name is
  informational, not a match key.
- **The repository entity is named after the case.**

## Not enumerated

- Source groups.
- `contains`.
- Any unresolved `interface` or coverage note for prod `DB_HOST`.

## Review (fresh)

A fresh review re-derived every fact from `files.json` against the settled
conventions and the PROTOCOL.md home-context rules.

- **Confirmed (major):** the forbidden "traffic" relation api → db in the
  default context listed `configured_endpoint`. Forbidden relations do not match
  on label, so it forbade the expected `configured_endpoint` api → db
  (`DATABASE_URL`). No producer could satisfy both.
  `configured_endpoint` is removed from that list.
- **Confirmed (minor):** "any relation between the two `api` entities" was
  forbidden in one direction only. prod `api` → default `api` is now forbidden
  too.
- **Confirmed (minor):** the forbidden prod `db` had no kind. It would also have
  matched an unresolved destination named `db` homed in prod, which the README
  allows for `DB_HOST`. It is now split into `application` and `datastore`.
- **Confirmed (minor):** settings were "not enumerated". Under the settled
  convention, Compose `environment` entries are never `setting` entities, so
  `setting` is complete with none.
- **Confirmed (minor):** completeness was narrower than the case supports. There
  is no code, no `build:` and no Dockerfile. So `component`, `channel` and
  `build_step` are complete, and so is every family except `contains` and
  `configured_endpoint` (including `binds`, `builds`, `packages` and `calls`).
- **Confirmed (minor):** technology was absent ("no claim") although the
  judgment call says none. It is now `null` on `proxy` and both `api` entities.
- **Checked and kept:**
  - Default inputs are exactly `["compose.yml"]`.
  - `docker-compose.prod.yml` is not an `*.override.*` file, so it is a
    separate, non-default context.
  - The prod ingress is symbolic.
  - `starts_after` points dependent → prerequisite, with `service_healthy` as
    the label.
  - The `DATABASE_URL` host `db` is a same-context service.
  - Every relation's homed endpoints and context name one context.
- **Unresolved, reported:** `postgresql` (shared vector) versus `postgres`
  (`fastapi-default`) as the catalog ID.

## Review (consistency)

- **Confirmed:** the case allowed a `configured_endpoint` from prod `api` to an
  unresolved destination, while `exclusive-profiles` forbids every
  `configured_endpoint` from a consumer whose address names an inactive
  service, and `fastapi-deploy` forbids them from `backend`. Plan §3.1 defines
  the family as an address resolving to a declared destination and keeps
  unresolved destinations as interfaces or coverage items. The fixture
  conventions now say so. A forbidden `configured_endpoint` `api` (prod) → `*`
  in `prod` is added, `configured_endpoint` is complete (the one default edge),
  and `external_endpoint` is complete with none: `db` is a bare service name.
- **Resolved:** the `postgresql` versus `postgres` question. `fastapi-default`
  now uses `postgresql`, as the shared vector and this case do.
