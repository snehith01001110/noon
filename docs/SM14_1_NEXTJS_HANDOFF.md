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

- **Methods** come from column-0 top-level exports. Methods assigned after
  declaration, or exported through a regular-expression literal the lexer
  misreads, are not seen.
- **Plugin wrappers** around `next.config` (`withContentlayer(...)`) are trusted
  not to add a `basePath`. Only names the config file spells are detected.
- **Metadata routes** (`robots.ts`, `sitemap.ts`, image files) are not modeled.
- **Route ownership:** route components own their files. In a source group's
  focus scene, edits to a route file are therefore credited to the project
  header (the route is not in that scene), not to the group.
- **Config imports:** a config that imports another file, or uses spreads, is
  trusted like a plugin wrapper.
- **User acceptance** (the taxonomy map in the app) is pending.

## Review

One light fresh review of `1a7136e` confirmed the oracle facts against the
source and found four majors, all reproduced:

1. **Invalid labels.** A route path that is not valid label text dropped the
   whole code level. Now that route is withheld with
   `route_path_unrepresentable`, with no truncation and no `/` fallback name.
2. **Unread configs.** A `next.config.*` that was not read (a link, oversized,
   or not kept) still let routes be claimed. Now no routes are claimed
   (`route_files_unresolved`). The config joins the early-kept declaration
   files, and middleware detection sees links too.
3. **Methods.** Comments and template strings counted as exports, `export *`
   was ignored, and multi-line lists were dropped. Now a lexer keeps top-level
   code only, exports must be at column 0, and lists span lines. A star export,
   an unclosed list or truncation marks the methods as possibly incomplete.
4. **Hostile route files.** They exceeded the worker deadline (20 nested apps
   timed out at 120 s). Now there are at most 16 citations per route, and each
   file belongs to at most one app (nested packages own their files). The same
   layout now publishes in 1.7 s on a debug build.

Minors fixed:
- `app` and `pages` pick their `src/` folder separately.
- `pages/api.ts` is an API route.
- The taxonomy metadata-route reason now says they are real routes that SM14.1
  does not model.

After the repairs:
- Rust 255 (3 new adapter tests for the review's cases).
- Oracles: 18 pass, 1 skipped.
- The Swift validator accepts 36/36 dumps.
- The worker, protocol and determinism suites pass.

**Confirmation** (`e5910ba`, fresh debug and release builds, the review's
probes rerun): **PASS, no majors.** The hostile nested layout now takes 2.2 s on
a debug build.

Follow-ups:
- **Nested-package filter cost (SM14.2).** `app()` filters nested packages
  over every inventory entry before stripping the app prefix. 100 chained apps,
  5,000 packages and 20,000 entries add about 1.2 s in release. Stripping first
  removes most of it.
- **Structure tier on deep package chains (backlog).** It took 72 s on a
  200-deep chain of 5,000 packages with no `next` at all, independent of this
  ticket.
- **Two export forms that under-claim.** Neither makes a false claim:
  - `export const GET = …, POST = …` claims only GET;
  - `export const { GET, POST } = handlers` (NextAuth v5) claims none, so its
    detail says "methods not declared".
