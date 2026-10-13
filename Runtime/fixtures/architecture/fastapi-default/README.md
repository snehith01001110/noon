# fastapi-default

**Corpus:** `full-stack-fastapi-template` at
`7257e606cb94eada1dca40173e2b7f99dd549bc6`, MIT (`LICENSE`, Copyright (c) 2019
Sebastián Ramírez). These expectations come from a hand review of that commit
with `git show`. No extractor output was used.

**Scope:** `full`. The case covers:
- the default Compose context, `compose.yml` merged with `compose.override.yml`;
- the backend image's Dockerfile and its Traefik labels;
- the FastAPI registration, serving and settings code in `backend/app`;
- the npm/bun and uv package declarations.

The standalone `compose.deploy.yml` context appears here only as a context
record. Its services belong to the separate case `fastapi-deploy`.

## Expected, per ticket

| Ticket | Facts |
| --- | --- |
| SM06.0 | The `repository` entity. |
| SM06.1 | Packages `app` (backend, application, occurs in the uv workspace), `frontend` and `emails` (both application), both occurring in the bun workspace. The 7 + 4 member `package.json` scripts are opaque `build_step`s under their package; the 6 root scripts are `build_step`s homed in the bun context with no parent. |
| SM10.1 | Contexts: four, exhaustive. Six default-context services: `db` is the only datastore, and the other five are applications. Technology: `postgresql`, `traefik`, `adminer` and `mailpit` (basis `image_repository`: `postgres`, `traefik`, `adminer`, `axllent/mailpit`). `backend` (`backend:latest`) and `playwright` (build only) have `technology: null`. Eight published ports are ingress entities under their service. Five `configured_endpoint`s and four `starts_after` (backend → db labeled `service_healthy`). |
| SM10.2 | `proxy` routes to `backend` and to `adminer`, labeled with the router rule text. The backend image `packages` the Dockerfile stage `frontend-build` at `/app/backend/app/frontend`. The stage carries a `scripted_build_unresolved` note for its opaque `RUN`s. |
| SM11 | `app.main:app` registers `app.api.main:api_router` with `/api/v1`. `api_router` registers the login, users, utils and items routers, and the private router only under `environment_equals FASTAPI_ENV=development`. `app.main:app` serves `frontend-build` at `/`. The setting `binds` relations are listed after the table. |

The `binds` relations (SM11):
- `DATABASE_URL`, `SMTP_HOST` and `FASTAPI_ENV` → `backend`, in the default
  context.
- `app.core.db:engine` → `DATABASE_URL`. The engine links to the setting identity
  only.
- `DATABASE_URL` carries an `unanalyzed_transformation` note for its
  `mode="before"` field validator (`config.py:33–40`).

**Totals:**

| Records | Count |
| --- | --- |
| Contexts | 4 |
| Entities | 47 |
| Relations | 23 |
| Coverage notes | 2 |
| Forbidden entities | 4 |
| Forbidden relations | 13 |
| Forbidden texts | 5 |

**Exhaustive:**
- contexts;
- kinds `datastore`, `channel`, `ingress` and `build_step`;
- families `routes`, `configured_endpoint`, `starts_after`, `references`,
  `registers`, `reads`, `writes`, `publishes`, `receives` and `launches`.

The `deploy` context is marked `"elsewhere": "fastapi-deploy"`, so completeness
covers every record except those homed in, or relations carrying, that context.
`application` and `binds` stay open because not every service-side fact is
enumerated here.

## Judgment calls

1. **Four contexts, not two.** The plan named two Compose contexts. The
   repository also has a bun workspace root (`package.json:4–7`, members
   `frontend` and `packages/*`) and a uv workspace root (`pyproject.toml:12–13`,
   member `backend`).
   - Neither root declares a package of its own. The root `package.json` has a
     name and scripts that only delegate (`--filter`) to members. The root
     `pyproject.toml` has no `[project]`.
   - Under the aggregator rule, both are contexts and not entities.
   - `compose.yml` alone is not a context: `development.md:88` documents that
     the override is applied automatically.
   - No `dockerfile` context is listed (see call 6).
2. **Override merge.**
   - The proxy's `command` is replaced as a whole by the override's
     (`compose.override.yml:9–25`). Both lists enable `--providers.docker` with
     `exposedbydefault=false`.
   - The socket mount is kept from `compose.yml:7`.
   - The backend's `SMTP_HOST` is the override's literal `"mailpit"`
     (`compose.override.yml:67`), not the base file's symbolic `${SMTP_HOST}`.
   - All published ports come from the override.
3. **Ingress names** are the YAML scalar value without quotes, as written, for
   example `80:80` and `9323:9323`.
   - A port is expressed by its parentage under its service only. There is no
     `routes` relation from an ingress to its own service.
   - The Traefik entrypoint `--entrypoints.http.address=:80` is not modeled as a
     separate ingress, because the routes start from `proxy`, as the plan states.
4. **Route labels** are the router rule text with interpolation left symbolic,
   for example ``Host(`${DOMAIN:-localhost}`)``.
   - `db`, `mailpit` and `playwright` have no `traefik.enable`, and the
     provider sets `exposedbydefault=false`, so they get no route.
5. **Configured endpoints** are created when a value's URL host or bare value
   names a same-context service:
   - `DATABASE_URL` (host `db`);
   - `SMTP_HOST` (`mailpit`);
   - `PLAYWRIGHT_BASE_URL` and `VITE_API_URL` (`backend`);
   - `MAILPIT_HOST` (`mailpit`).

   No other environment value in the merged context names a service. Adminer has
   only `ADMINER_DESIGN`. The image's built-in default server is not a
   declaration.
6. **Dockerfile stage placement.**
   - `frontend-build` is a `component` homed in the default context under
     `backend`, the service whose `build:` (`compose.yml:73–75`, repeated at
     `compose.override.yml:37–39`) instantiates `backend/Dockerfile`.
   - Homing the stage with its instantiating service keeps
     `backend → frontend-build` within one context. The standalone deploy
     context declares no build, so the stage occurs only here.
   - `component` is used because no stage kind exists and the stage is
     analyzed, not opaque.
7. **Relations with a homed endpoint carry that endpoint's context.** This
   applies to `packages`, `serves` and `binds` setting → service. Relations
   between unhomed code entities carry none: `registers`, and `binds` engine →
   setting.
8. **Code entities** (the app, the routers, the engine and settings fields) are
   parented under the package that owns their file (`app`), not under the
   registration tree.
   - A conditional registration (the private router) cannot be expressed as
     `contains`, because `contains` carries no conditions.
   - Registration is therefore stated only by `registers`.
   - Names are `module:object`, following the `[tool.fastapi]` entrypoint form
     `app.main:app`.
9. **The `/api/v1` label** resolves `settings.API_V1_STR` to its field default
   (`config.py:22`), because no provider in the default context sets
   `API_V1_STR`.
   - The `include_router` calls on `api_router` pass no prefix, so their labels
     are left unspecified (any). Each router's own `prefix=` is on the router.
10. **`serves` target and path arithmetic.**
    - `FRONTEND_DIR = Path(__file__).parent / "frontend"` resolves to the source
      path `backend/app/frontend`.
    - `COPY ./backend/app /app/backend/app` maps that to
      `/app/backend/app/frontend`.
    - `COPY --from=frontend-build` writes that path (`backend/Dockerfile:54`).
    - The served content is therefore the stage's output. The app serves the
      stage entity with label `/`.
    - That `vite build` writes there (`frontend/vite.config.ts:10`) is not
      claimed: the `RUN` is opaque.
11. **`RUN` steps** are recorded as a `scripted_build_unresolved` coverage note on
    the stage, not as `build_step` entities.
    - This is the fixture convention. The frontend-build stage has two `RUN`s
      (lines 10 and 16), which as entities could not be told apart under
      `(kind, name, context, parent)` matching.
12. **Package kinds.**
    - `app` is runnable: it has the `[tool.fastapi]` entrypoint and depends on
      fastapi.
    - `frontend` is runnable: its `dev` script runs `vite`, with react/vite
      dependencies.
    - `emails` is runnable by the shared npm rule: a `dev` script
      (`email dev --port 3333`) with react/react-dom in `dependencies` and no
      main/module/exports. What the tooling is for plays no part.
13. **The deploy context** is standalone, as the protocol requires, even though
    `development.md:90` says it is combined with `compose.yml` when deploying.
14. **`engine → DATABASE_URL`** links to the setting identity only. The forbidden
    list blocks any engine, setting, app or package edge to `db`.

## Forbidden

- **Entities:**
  - a default-context `frontend` service;
  - `443:443` in the default context (a deploy merge);
  - an invented `User` actor;
  - any entity named `localhost` (from the tracked `.env` hosts).
- **Relations:**
  - any traffic family or `binds` from adminer to db;
  - `routes`, `calls`, `reads` or `writes` along any `depends_on` pair;
  - reversed ordering from db;
  - every family from the engine, the `DATABASE_URL` setting, the app and the
    `app` package to `db`;
  - Traefik routes to db, mailpit and playwright;
  - a direct app → private-router registration.
- **Text:** tracked `.env` values: `changethis`, `admin@example.com`,
  `info@example.com`, `localhost:5432` and `http://localhost:8025`.
  - `localhost` and `development` are not listed as text, because legitimate
    labels contain them: ``${DOMAIN:-localhost}`` and the condition value.
    Exact route labels and the forbidden `localhost` entity cover them instead.

## Deliberately not enumerated

The following are left out:
- **Other settings and bindings:** the remaining `BaseSettings` fields and their
  `binds`, such as `SECRET_KEY`, `PROJECT_NAME` and `SMTP_PORT`.
- **Inner workings:** `SessionDep`/`get_db`, path operations and interfaces,
  `CORSMiddleware`, and Sentry initialization.
- **Further Docker detail:**
  - the stage's other COPYs;
  - `packages backend → app` for `COPY ./backend/app`;
  - `builds` relations from the stage;
  - the playwright Dockerfile;
  - `RUN` entities.
- **Source groups.**
- **Frontend → backend calls (SM14).** `frontend/.env` is copied into the build
  stage, but the empty `ARG VITE_API_URL=` (`backend/Dockerfile:14`) is the
  value SM14 must reason about. The tracked `.env` value must never be used.

## Open questions

- Does SM11 nest the registration tree with `contains`, or place code entities
  by file ownership as this oracle does?
- Should Dockerfile stages also get a `dockerfile` context with
  `instantiated_by`? The fixture convention homes them in the instantiating
  Compose context, as this oracle does.

## Review (consistency)

A cross-case consistency review compared this case with `fastapi-deploy`, the
synthetic Compose cases, `excalidraw` and the shared fixture conventions.

- **Confirmed:** the `deploy` context had no `"elsewhere": "fastapi-deploy"`, so
  this case's completeness claims also reached the deploy services that
  `fastapi-deploy` owns. It is added, which also makes `ingress` (the eight
  ports) and `build_step` exhaustive here. The old open question on
  per-publication completeness is closed.
- **Confirmed:** the `db` technology was `postgres`, while the shared vector,
  `synthetic/infrastructure-only` and `synthetic/compose-without-override` use
  `postgresql` (basis `image_repository` `postgres`). It is now `postgresql`.
- **Confirmed:** `backend` and `playwright` carried no `technology` field ("no
  claim"), while the other Compose cases record `null` for uncataloged or
  image-less services. Both are now `null`; the open question on stating "no
  technology" is closed.
- **Confirmed:** `emails` was a `library` by a judgment about what react-email
  is for, but the runnability rule shared by `excalidraw`, `taxonomy` and
  `node-express-realworld` (a start/dev script plus an app framework such as
  react/react-dom in `dependencies`, no main/exports) makes it an
  `application`. Names and purposes play no part.
- **Confirmed:** root bun scripts were "unsettled", but `excalidraw` homes an
  aggregating root's scripts in its npm context. The six root scripts
  (`package.json:9-14`) are now expected that way, ticket SM06.1.
- **Closed:** the open question on `routes` completeness and the deploy
  context. `fastapi-deploy` claims `routes` complete with none, and the deploy
  context is now outside this case's reach.
- **Closed by the fixture conventions:** the Traefik entrypoint is not an
  ingress (routes start at `proxy`), and `RUN` lines are a coverage note on the
  stage, not entities.
- **Unresolved:** `docs/PROTOCOL.md` still gives `entrypoint http :80` as an
  example `ingress` name, which the fixture convention rules out.

## SM14.3 — same-origin client calls

Written from `frontend/src/client/sdk.gen.ts` (23 operations), `main.tsx`,
`index.html`, `backend/Dockerfile`, `frontend/.env`, `.dockerignore`,
`compose.override.yml` and the five routers' decorators at the pinned commit.

- **Five `calls`** from the `frontend` package, one per backend router. Each
  is labelled with its operations' common path:
  - `/api/v1/` → login (5 operations; the router has no prefix of its own);
  - `/api/v1/users/` → users (10);
  - `/api/v1/utils/` → utils (2);
  - `/api/v1/items/` → items (5);
  - `/api/v1/private/users/` → private (1). It carries the registration's
    `environment_equals FASTAPI_ENV development` condition.
- **Why same-origin:**
  - `main.tsx:18` sets `baseURL: import.meta.env.VITE_API_URL ?? ""`, in the
    module the `index.html` entry bundles.
  - The `frontend-build` stage declares `ARG VITE_API_URL=` (empty) before
    `RUN bun run build`.
  - Vite keeps an existing environment variable over `.env` files. The empty
    value therefore wins over `frontend/.env`'s development URL, which the
    build context copies (the root `.dockerignore` does not exclude it).
  - `"" ?? ""` is `""`, so calls are relative to the origin.
  - `app.main:app` serves that stage at `/` (SM11). Each operation matches
    exactly one router's decorator path under its mount prefixes.
- **Not the bundle:** `tests/utils/privateApi.ts` also calls `setConfig`, but
  it is a Playwright helper outside the bundle.
- **Forbidden:**
  - an endpoint from `frontend/.env`'s development URL;
  - calls from the playwright service, whose `VITE_API_URL` is runtime
    environment, not a build argument.

