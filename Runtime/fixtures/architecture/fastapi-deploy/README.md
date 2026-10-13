# fastapi-deploy

**Corpus:** full-stack-fastapi-template at
`7257e606cb94eada1dca40173e2b7f99dd549bc6`, MIT license.

**Scope:** `full`, limited to the standalone Compose context of
`compose.deploy.yml` read **alone**. `development.md:90` says operators combine
it with `compose.yml` when deploying, and the CI workflow does so
(`.github/workflows/deploy-docker-compose.yml:37`, `-f compose.yml -f
compose.deploy.yml`). Atlas does not read operator or CI invocations, so the
protocol rule applies: every Compose file other than the default pair is its own
context and is never merged with another. The default context (`compose.yml` +
`compose.override.yml`) belongs to the `fastapi-default` case. This case lists
only the deploy context, so `complete.contexts` is false and every completeness
claim reaches only records homed in, and relations carrying, `deploy`.

## Expected

**SM10.1:**
- **Context:** `compose`, inputs `["compose.deploy.yml"]`, no profiles, not
  default.
- **Services:** `proxy` (`:3`), `db` (`:34`), `adminer` (`:37`) and `backend`
  (`:47`). Each is an `application` homed in the deploy context with no
  container (`parent` absent) and `technology: null`: no service declares
  `image:` in this file, so there is no catalog basis.
- **Published ports:** two `ingress` entities under `proxy`, `80:80` (`:7`)
  and `443:443` (`:9`).
- **Relations:** none.

**SM10.2:** no routes, no Dockerfile stages. The adminer and backend routers
declare rules (`:41`, `:53`), but:
- `traefik.enable` is absent from this file;
- the proxy sets `--providers.docker.exposedbydefault=false` (`:17`);
- the Docker socket mount exists only in `compose.yml:7`.

From this file alone, no route is enabled. No service declares `build:`, so no
Dockerfile is reached and no stage is homed here.

**SM11:** no `binds`. `Settings.FRONTEND_HOST` (`backend/app/core/config.py:26`)
has the same name as the deploy backend's environment entry (`:50`), but the
deploy backend has no image or build, so nothing ties it to the code that
declares the field.

**SM14, SM15:** nothing specific to this context.

**Complete (reach: homed in, or carrying, `deploy`):**
- **Kinds:** `application` (the four services), `ingress` (the two ports),
  and `build_step`, `component`, `datastore`, `setting` (none).
- **Families:** `binds`, `builds`, `calls`, `configured_endpoint`, `launches`,
  `packages`, `publishes`, `reads`, `receives`, `registers`, `routes`, `serves`,
  `starts_after` and `writes` (none of any).
  - There is no `depends_on` in this file.
  - The only environment entry, `FRONTEND_HOST: https://${DOMAIN:?Variable not set}`
    (`:50`), names no same-context service.

**Forbidden:**
- **Entities:**
  - a `datastore` named `db`: a name is never a role, and the `postgres:18`
    image is only in `compose.yml`;
  - a volume `traefik-certificates` as a datastore;
  - `mailpit` and `playwright`, which exist only in the override;
  - an invented `frontend` (from `FRONTEND_HOST`) or `User` actor;
  - override-only published ports `8090:8080`, `5432:5432`, `8080:8080` and
    `8000:8000` leaking into this context;
  - Traefik entrypoints as ingress (`entrypoint http :80`, `entrypoint https :443`);
  - a deploy-homed `FRONTEND_HOST` setting;
  - the `frontend-build` Dockerfile stage homed here.
- **Relations:**
  - routes proxy → backend, proxy → adminer, and `443:443` → backend;
  - `starts_after` backend → db and adminer → db, whose `depends_on` is only in
    `compose.yml`;
  - any `configured_endpoint` from backend;
  - backend → db through `DATABASE_URL`, which is only in `compose.yml`;
  - `builds`, `packages` or `serves` from the deploy backend, which has no
    build;
  - `binds` to or from the deploy backend, in any context.
- **Text:** the tracked `.env` secret default value (lines 6, 8 and 17).

## Judgment calls

1. **Completeness is per context.** With `complete.contexts: false`, the
   fixture README limits reach to records homed in, and relations carrying,
   `deploy`. The default context's services and routes are therefore outside
   this case's claims. A relation with no `context_id` that joins a deploy-homed
   entity is outside the reach, which is why the `binds`, `builds`, `packages`
   and `serves` cases are also forbidden explicitly by endpoint.
2. **`technology: null`.** Absent means no claim, so the services carry `null`
   to say "must have none". The tempting wrong values are `traefik` for proxy
   (inferred from command flags, which are not a catalog basis) and `postgresql` /
   `adminer` (borrowed from `compose.yml`).
3. **Ingress names are the YAML scalar values.** The quoted entry `"80:80"` is
   named `80:80`, without the quotes, matching the naming convention.
4. **No route from published ports.** Routes start at the proxy service. The
   published ports are only parented under it.
5. **No socket mount, so no enabled provider.** SM10.2 derives provider
   enablement from the command and the socket mount, so even `--providers.docker`
   (`:15`) does not prove an enabled provider here.
6. **Volumes are not entities.** The named volume `traefik-certificates` is
   neither an entity nor a datastore.
7. **Image-less services are still services.** Compose refuses to run a service
   with neither `image` nor `build`, so this file is not runnable alone. The
   Compose file schema does not require `image`, and Atlas maps declarations,
   not runnable projects, so the four services are kept.
8. **Only the secret `.env` value is forbidden text here.** None of the
   variables this file interpolates (`DOMAIN` only) has a tracked `.env` value.
   The other tracked values are forbidden publication-wide by `fastapi-default`.
   - `.env` has no `DOMAIN`, so `${DOMAIN:?Variable not set}` stays symbolic,
     never `localhost`.
   - `localhost` cannot be forbidden text: the default context's route labels
     legitimately contain `${DOMAIN:-localhost}`.

## Not enumerated

- **The `FRONTEND_HOST` destination** as an unresolved `interface` or
  `external_endpoint` homed here. Plan §3.1 lets unresolved destinations stay
  as unresolved interfaces or coverage items, and no convention fixes which, so
  `interface` and `external_endpoint` are not in `complete.kinds`.
- **Let's Encrypt resolver and HTTP→HTTPS redirect flags** (`:21`–`:28`): no
  entity is expected, and none is forbidden by name.
- **Coverage notes**, for example an unresolved Traefik provider or a service
  with no image: the code is not fixed by the contract.
- **The repository entity and source groups:** SM06.0, unhomed and outside this
  case's reach.

## Open questions

None of the earlier three remain: completeness scoping, `technology: null` and
entrypoints-as-ingress are settled by the fixture README conventions.

## Review (fresh)

A fresh review re-derived every fact from `compose.deploy.yml`, `compose.yml`,
`compose.override.yml`, `.env`, `backend/Dockerfile` and
`backend/app/core/config.py` at the pin. Every original expected and forbidden
fact held. Changes:

- **Major: services claimed no technology without saying so.** An absent
  `technology` means "no claim", so a publication labeling `proxy` as `traefik`
  passed. The four services now carry `technology: null`.
- **Major: a tempting `binds` was not forbidden.** `FRONTEND_HOST` is a
  `BaseSettings` field (`config.py:26`) with the same name as the deploy
  backend's environment entry. Binding them matches contexts by service name.
  Both directions are now forbidden, and `binds` is in `complete.families`.
- **Minor: entrypoints-as-ingress were left open.** The convention says
  entrypoints are proxy configuration, not entities. `ingress` is now complete
  (the two published ports), and both entrypoint names are forbidden. Open
  question 3 is closed.
- **Minor: completeness under-claimed.** `setting` (settings come only from
  code), `component` and `build_step` (no build reaches a Dockerfile here), and
  every context-carrying family are now complete with none expected. A
  deploy-homed `FRONTEND_HOST` setting and a deploy-homed `frontend-build` stage
  are forbidden explicitly.
- **Minor: README out of date.** Judgment call 1 described a broader reach than
  the fixture README defines. The `443:443` route reason now cites the
  routes-start-at-the-proxy convention. Judgment call 7 records why image-less
  services are kept. The CI merge invocation is acknowledged in the scope.

Rejected suspicions:
- `80:80` exists in both this file and the override, so it is correctly expected
  here and not forbidden.
- `db` as `application` is right: without an image there is no catalog basis
  for `datastore`.
- Not forbidding the other tracked `.env` values here is fine: forbidden text is
  publication-wide and `fastapi-default` lists them.

Cross-case note, not edited here: `fastapi-default` lists the `deploy` context
with `complete.contexts: true` but without `"elsewhere": "fastapi-deploy"`, and
its README still describes completeness as publication-wide.

## Review (consistency)

- **Resolved:** the cross-case note above. `fastapi-default` now marks its
  `deploy` context `"elsewhere": "fastapi-deploy"` and describes its
  completeness reach accordingly, so this case alone owns the deploy records.
- **Aligned:** the catalog ID for the image repository `postgres` is
  `postgresql` in every case (shared vector), so judgment call 2 names that ID.
- **Checked and kept:** forbidding every `configured_endpoint` from `backend`
  while leaving `interface` and `external_endpoint` open matches the shared
  convention for unresolvable addresses. `FRONTEND_HOST` is an external URL
  template, so an `external_endpoint` stays possible here, unlike the bare
  service names of the synthetic Compose cases.
