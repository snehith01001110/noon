# SM14.3 — same-origin client calls: handoff

**Result:** the FastAPI template's frontend now calls its backend on the map,
with five `calls` relations, one per backend router. Each carries:
- the generated client's operations;
- the build stage and configuration that make the calls same-origin;
- the router's own route decorators.

The private router's call keeps its registration condition. Base URLs that are
external, computed or ambiguous withhold the calls with a note.

SM14 is split further: **SM14.4** covers the dependency lens and the excalidraw
facts. Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's
Opus 5.5 / high tag.

## Oracle facts

**fastapi-default:**
- **Source review first:** the expected calls were worked out from source
  before the extractor ran:
  - the 23 `url`s in `sdk.gen.ts`;
  - the five routers' decorators and prefixes;
  - `main.tsx:18`, `index.html`;
  - `backend/Dockerfile:14`, `frontend/.env`, `.dockerignore`;
  - the playwright service's environment.
- **Written after one run:** the JSON was written after the extractor's first
  run. The review should check it against source independently.
- **Five `calls`:** `/api/v1/` → login (5), `/api/v1/users/` → users (10),
  `/api/v1/utils/` → utils (2), `/api/v1/items/` → items (5), and
  `/api/v1/private/users/` → private (1, with `environment_equals FASTAPI_ENV
  development`). `calls` is now in `complete.families`.
- **Forbidden:**
  - an endpoint from `frontend/.env`'s development URL;
  - calls from the playwright service, whose `VITE_API_URL` is runtime
    environment, not a build argument.
- **Not the bundle:** `tests/utils/privateApi.ts`'s second `setConfig` is a
  Playwright helper, not part of the bundle.

**synthetic/client-calls** (new):
- a Vite app with a hey-api SDK, built in a stage with `ARG VITE_API=` and
  served by a FastAPI `StaticFiles` mount;
- one `calls` covering three operations;
- a `call_unmatched` note;
- a test-only configuration outside the bundle;
- the `.env` value forbidden as text.

**synthetic/unrelated-get:** SM14 covers TypeScript and JavaScript only, and no
ticket adds Python HTTP-client calls.
- Its `unresolved_destination` note moves to a "Deferred expectation" in the
  README, and the WORKTABLE backlog gains Python client calls.
- Keeping it out of the oracle keeps the case's completeness checks running.

## Runtime

- **`dockerfile.rs`:** stages record `ARG`s. A default is kept only when it is
  empty or root-relative, so no possible secret is held.
- **`compose.rs`:** `build.args` names, and `ServiceImage.stages` (each built
  stage's context copies, ARGs and last `RUN`).
- **`python.rs`** (fastapi and binding version 2):
  - route decorators become endpoints, shown in details;
  - `route_table()` walks the registrations from each app;
  - `Declarations.routes` (`packages::HttpRoute`) passes the table on.
- **`webclient.rs`** (adapter `openapi_client`): the rules are in PROTOCOL's
  "Same-origin client calls (SM14.3)". It uses iterative tree walks only.
- **`worker.rs`:** the adapter runs last in the full tier.

## Checks

- **Rust:** 266, with clippy clean.
- **Oracles at SM14.3:** 20 pass, 1 skipped (APFS). `verify.sh` runs at SM14.3.
- **Swift validator:** accepts 40/40 dumps.
- **Core:** 206.
  - The projection fixture was regenerated, and the runtime FastAPI fixture
    refreshed.
  - The overview invariant now also counts `externalRelations`; the frontend's
    calls start outside the Compose context.
  - The cross-process projection check passes (516 files).
- **Live suites:** worker, protocol, determinism and task context.
  - The upgrade test now expects the restored map to equal the old one, and a
    refresh to reproduce the old structure tier.
  - The full tier is compared with itself across the cache wipe, since its
    adapters grew in SM14.

## Limits

- **Server routes:** only FastAPI's routes form the table. Express, Fastify and
  Next.js servers (SM14.1, SM14.2) are not matched yet.
- **No raw `fetch`:** only generated clients are read. Plain `fetch('/api/…')`
  is not read.
- **The bundle walk does not follow path aliases** (`@/client`). It narrows only
  configurations; operations come from every generated module of the package,
  bundled or not.
- **Values must be established:** a base URL counts only from a `VITE_` build
  `ARG` that nothing can replace (see PROTOCOL). Builds that set it any other
  way withhold their calls.
- **One configuration:** the base URL must be the package's one bundled
  configuration. Next.js `createClientConfig` and runtime overrides are not
  read.
- **`.env` values are never read**, so a URL set only there stays unresolved.
- **User acceptance** (the FastAPI map's frontend → backend edges in the app)
  is pending.

## Review

One light fresh review of `a9d84d7` confirmed the FastAPI oracle facts against
source. The template's own README and deploy workflow state the same-origin
design. The review found five majors, all reproduced:

1. **The FastAPI route-table walk was exponential.** A self-including router
   took 11 s and 3.4 GB. The walk now has a budget (200,000 steps, with a
   note), stops at a router already on the path, and indexes edges by
   registrar. The probe now takes 0.2 s.
2. **Operation × route matching was unbounded.** Routes are now indexed by
   method and segment count, with a work budget shared across packages for
   parsing and matching.
3. **Build-time evaluation claimed same-origin falsely:**
   - an `ENV` after the `ARG`;
   - a value set inside a `RUN`;
   - an `ARG` placed after the build;
   - a non-`VITE_` name;
   - modes, `envDir`, or an `ENV` with no `ARG`.

   Now a value is established only by an unreplaceable `VITE_` `ARG` default
   before the first `RUN` after the package copy. That rules out `ENV` in the
   chain, `RUN` mentions, compose build args, and Vite `define`/`envPrefix`.
   Everything else is unknown, and the unset branch is gone.
4. **Only the first matching route's conditions counted.** Now an
   unconditional hit wins; otherwise the call is listed once per distinct
   condition set.
5. **A UTF-8 boundary panic in the common prefix.** The prefix is now cut on
   character boundaries.

Minors fixed:
- `{param}` needs a non-empty segment.
- Generator markers use the generators' header wording.

Minors kept:
- **Bundle filtering:** operations are not restricted to the bundle, because
  restricting them dropped the template's `sdk.gen.ts`, which is reached only
  through the `@/client` alias.
- **For the user:** in the default Compose view, the five calls are listed, not
  drawn. They are drawn in the repository view. The Python HTTP-client
  deferral is a scope decision for the user.

After the repairs:
- Rust 268, with tests for each case.
- Oracles: 20 pass, 1 skipped.
- The Swift validator accepts 40/40 dumps.
- Core 206, with the refreshed fixture.
- The projection check, and the worker, protocol and determinism suites.

**Confirmation** (`6e0a171`, fresh release build, every probe rerun): **PASS, no
majors.**
- The self-including hub (8 includes) and a 16-layer diamond take under 1 s.
- 4,096 operations against 65,536 routes take 0.5 s.
- Variants (a)–(g) claim no calls, and the base case still does.
- The if/else include gives two conditioned relations.
- The é/è case publishes.

Two of its minors could still make a false claim on hostile input. Both are
closed by guards added after the confirmation, and they only withhold claims:
- if the shared parse budget is spent during a package's configuration scan,
  the scan stops, so a hidden second configuration can't be missed;
- a route table cut short by its bounds (`Declarations.routes_partial`)
  withholds the calls with a note.

After the guards: Rust 268, clippy clean, oracles 20 pass and 1 skipped, and
the worker suite.
