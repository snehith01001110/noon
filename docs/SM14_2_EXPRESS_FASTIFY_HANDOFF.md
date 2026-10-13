# SM14.2 — Express and Fastify registration: handoff

**Result:** Express apps and routers, and Fastify instances and plugins, are on
the map. Their mounts are `registers` relations labelled with literal prefixes,
and endpoint methods appear in each component's detail. Computed prefixes,
routers built by calls, dynamic imports and static roots withhold only their own
claims.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's
Opus 5.5 / high tag.

## Oracle facts (written first, from source review)

- **node-express-realworld** (pinned `30b68e1`), scope now `full`:
  - **Components:** the app `src/main.ts:app`, the anonymous default router
    of `routes.ts`, its `api` router, and the four controller routers.
  - **Registrations:** app → default (no prefix), default → `api` (`/api`),
    and `api` → each controller.
  - **Withheld static root:** a `static_root_unresolved` note on the app, and
    a forbidden static `serves`.
  - **Forbidden:** the express-jwt middleware object and `cors` as components,
    and the committed secret fallback `superSecret` as text.
- **synthetic/express-fastify** (new):
  - **Express in CommonJS:**
    - `require`, destructured requires and object-literal exports;
    - `express.Router()` and `.route('/').get().post()` chaining;
    - a prefix from the environment (no label, with a note);
    - a router factory call (unresolved).
  - **Fastify in ESM:**
    - plugins with `{ prefix }`;
    - an `fp()`-wrapped plugin;
    - a dynamic `import()` registration (unresolved).

## Runtime

- **Adapters:** `Runtime/src/architecture/nodehttp.rs` provides `express` and
  `fastify`, version 1. It is a bounded tree-sitter reader with a small
  evaluator; the rules are in PROTOCOL's "Express and Fastify registration
  (SM14.2)".
- **Wiring:** the adapters run in the full tier after `nextjs`.
- **SM14.1 follow-up:** `nextjs.rs` now checks the app prefix before the
  nested-package filter.

## Checks

- **Rust:** 258 tests. The 3 adapter tests cover parsing, resolution, and
  3,000-deep import and plugin chains (bounded, with notes). Clippy is clean.
- **Oracles at SM14.2:** 19 pass, 1 skipped (APFS). `verify.sh` runs at SM14.2.
- **Swift validator:** accepts 38/38 dumps.
- **Live suites:** worker, protocol, determinism and task context.
- **Published node-express output:**
  - the article router shows 11 routes (GET, POST, PUT, DELETE), matching its
    11 registrations;
  - the auth router shows 4 and profile 3;
  - the app shows `GET /`.

## Limits

- **Not followed:** routers created inside functions (other than registered
  Fastify plugin bodies), re-exports `from` another module, bare-package and
  tsconfig-alias imports, and `app.use(router)` where `router` arrives through
  a function parameter.
- **Endpoints are a count and methods in the detail**, not interfaces. Calls to
  them (SM14.3) target the router with a path label.
- **Test files are not excluded:** an `express()` in a test module is a
  component like any other.
- **User acceptance** (the Express map in the app) is pending.

## Review

REVIEW_PENDING
