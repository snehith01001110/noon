# SM14.1 — Next.js routes: handoff

**Result:** a Next.js app's file-system routes are on the map. Its app-router
pages and route handlers, and its pages-router pages and API routes, appear as
components registered at their URL patterns, with route-handler methods from
their own exports. Computed configuration, intercepting routes and middleware
withhold only their own claims.

SM14 is split in three reviewed slices, each starting from oracle facts written
from source review:
- **SM14.1 (this):** Next.js routes.
- **SM14.2:** Express/Fastify route registration.
- **SM14.3:** generated OpenAPI clients, same-origin base URLs (the FastAPI
  frontend → backend calls), excalidraw, and the dependency lens.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's
Opus 5.5 / high tag.

## Oracle facts (written first, from source review)

- **taxonomy** (pinned `298a885`): the scope is now `full`. 21 route
  components and their `registers` relations: 6 route handlers with their
  methods, 14 pages, and the pages-router API route `/api/auth/[...nextauth]`.
  Also a `middleware_unanalyzed` note, and forbidden claims for the middleware
  matcher patterns, metadata files and loading files. Decisions are in the
  case README:
  - `_route.ts` is not a route file;
  - route groups leave the path;
  - the `withContentlayer` wrapper names no `basePath`.
- **synthetic/nextjs-routes** (new): two Next.js apps and a plain package.
  - **Routers and paths:** `src/` routers; route groups.
  - **Not routes:** private folders and parallel slots.
  - **Withheld:** an intercepting route.
  - **Handler exports:** `export const`, renamed `{ handler as GET }` and
    `export *` methods.
  - **Pages router:** beside the app router, with `index`, `_app` and
    `_document`.
  - **Computed config:** a `basePath` from the environment, so labels are
    withheld.
  - **Not an app:** an `app/` folder without `next`.
- **synthetic/unrelated-get:** its `unresolved_destination` fact moves from
  `SM14` to `SM14.3`, the client-call slice it belongs to.

## Runtime

- `Runtime/src/architecture/nextjs.rs` (adapter `nextjs`, version 1) runs in the
  full tier after the Python adapters, with the remaining budget. The rules are
  in PROTOCOL's "Next.js routes (SM14.1)" section.
- Each route `component` owns its file. SM09's overlay therefore credits edits
  to that route, and SM12 can select it as task context.
- `worker.rs` gains a shared `spent()` helper and lists the adapter's version.

## Checks

- **Rust:** 252 tests (4 new adapter tests: app and pages paths, export
  methods, config identifiers); clippy clean.
- **Oracles at SM14.1:** 18 pass, 1 skipped (APFS raw-paths), corpus citations
  checked. `verify.sh` now runs the oracles at SM14.1.
- **Swift validator:** accepts all 36 publication dumps.
- **Live suites:** worker, protocol, determinism, refresh and task context.

## Limits

- **Methods** come from single-line export statements. Multi-line `export { … }`
  lists and methods assigned after declaration are not read; the detail then
  says no methods are declared.
- **Plugin wrappers** around `next.config` (`withContentlayer(...)`) are trusted
  not to add a `basePath`. Only names the config file spells are detected.
- **Metadata routes** (`robots.ts`, `sitemap.ts`, image files) are not modeled.
- **User acceptance** (the taxonomy map in the app) is pending.

## Review

REVIEW_PENDING
