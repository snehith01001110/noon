# synthetic/exclusive-profiles

- **Corpus:** none. A synthetic repository in `files.json` with one file,
  `compose.yml`, written for this fixture.
- **Pinned commit:** none. Tests materialize `files.json` and commit it.
- **License:** the Atlas repository's own.
- **Scope:** `full`. Its subject is SM10.1's Compose profiles: which context a
  profiled service lives in, and that exclusive profiles never connect.

## Repository

`compose.yml` declares five services:

| Service | Profiles | Image | Declares |
| --- | --- | --- | --- |
| `api` | none | `example/api:3` | Port `"8000:8000"`. `MAIL_HOST: mailer-dev`, `RELAY_URL: smtp://mailer-prod:25`. |
| `mailer-dev` | `dev` | `axllent/mailpit:v1.20` | Port `"8025:8025"`. |
| `debug-shell` | `dev` | `example/toolbox:1` | `RELAY_HOST: mailer-prod`. |
| `mailer-prod` | `prod` | `example/smtp-relay:1` | |
| `worker` | `prod` | `example/worker:2` | `MAIL_HOST: mailer-dev`. `depends_on` `mailer-prod` with `condition: service_started`. |

## Contexts (complete)

| Key | Inputs | Profiles | `is_default` | Active services |
| --- | --- | --- | --- | --- |
| `default` | `compose.yml` | none | true | `api` |
| `dev` | `compose.yml` | `dev` | false | `api`, `mailer-dev`, `debug-shell` |
| `prod` | `compose.yml` | `prod` | false | `api`, `mailer-prod`, `worker` |

## Expected (all SM10.1 except the repository, SM06.0)

- **Services:**
  - `api` is homed separately in each of the three contexts, each with its own
    ingress `8000:8000`.
  - `mailer-dev` (technology `mailpit`, an application), its ingress
    `8025:8025` and `debug-shell` are homed in `dev`.
  - `mailer-prod` and `worker` are homed in `prod`.
  - Every service is an `application`. No image is a catalog database, so
    `datastore` is complete with none. Every service except `mailer-dev` has
    `technology: null` (its `example/*` image is not in the catalog).
- **Relations:**
  - `configured_endpoint` `api@dev → mailer-dev@dev`, label `MAIL_HOST`, in
    context `dev`.
  - `configured_endpoint` `api@prod → mailer-prod@prod`, label `RELAY_URL`, in
    context `prod`.
  - `starts_after` `worker@prod → mailer-prod@prod`, label `service_started`,
    in context `prod`.
- **Complete families:** `configured_endpoint` and `starts_after` (exactly
  these), `routes` and every code-level family.

## Forbidden

- **Inactive services in a context:**
  - in `default`: every profiled service;
  - in `dev`: the prod-only services;
  - in `prod`: the dev-only services.
- **`configured_endpoint` from the default `api`:** neither mailer is active in
  the default context.
- **`configured_endpoint` from `debug-shell` or `worker`:** their values name a
  service of the exclusive profile.
- **Cross-context relations:** `api@dev → mailer-prod@prod`,
  `api@prod → mailer-dev@dev`, and any relation of any family between
  `debug-shell@dev` and `mailer-prod@prod`, or between `worker@prod` and
  `mailer-dev@dev`.
- **Traffic from `depends_on`:** `configured_endpoint`, `calls` or `routes` from
  `worker` to `mailer-prod`. It is ordering only.

## Judgment calls

1. **One context per declared profile name, not per combination.**
   - Contexts are the default (no profiles) plus one context per distinct
     profile name, with `profiles: [name]`, the same inputs and
     `is_default: false`.
   - Combinations such as `["dev", "prod"]` are not enumerated. They grow
     exponentially and are never declared. A combined context would be the only
     place where a dev-only service could reach a prod-only one, so leaving it
     out is what keeps this case's forbidden edges forbidden.
2. **Profile contexts have no `parent`.** They are sibling Compose contexts.
   `parent_id` is reserved for evaluation chains such as Skaffold → Kustomize.
   Contexts match by `(kind, inputs, profiles)`, so `parent` is not compared.
3. **Unprofiled services are homed once per context.** A homed entity occurs
   only in its home context, so `api` is three entities. This keeps each
   context's edges among its own entities and makes `context_mismatch` catch
   mixing.
4. **No `profile_active` condition on the edges.** The context already carries
   the profile, so a condition would repeat it, and aggregation would treat
   identical edges as distinct.
5. **No coverage note for addresses of inactive services.** In the default
   context, `api`'s `mailer-dev` names no active service there, so the value is
   plain text. The schema cannot forbid a note. A note that says "names a
   service under profile dev" would be acceptable, but none is required.
6. **`mailpit` is catalog technology, not a datastore.** `axllent/mailpit` is in
   the SM10.1 catalog list. The datastore list (`postgres`, `mysql`, `mongo`,
   `redis`) does not include it.
7. **Context names** are informational: `compose.yml`, `compose.yml profile dev`
   and `compose.yml profile prod`.

## Not enumerated

- Source groups and `contains`.

## Review (consistency)

- **Confirmed (minor):** the `example/*` services carried no `technology` field
  ("no claim"), while the other Compose cases record `null` for uncataloged
  images. `api` (all three), `debug-shell`, `mailer-prod` and `worker` are now
  `null`.
- **Confirmed (minor):** `setting` was not complete, although the fixture
  conventions say Compose `environment` entries are never `setting` entities.
  `setting` and `component` (no `build:`, no Dockerfile) are now complete with
  none.
- **Checked and kept:** no `configured_endpoint` for an address naming a service
  that is inactive in the context (judgment call 5) is now the shared
  convention; `compose-without-override` was changed to match.
