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

- **Rust:** 264 tests, including 9 adapter tests. They cover parsing,
  resolution, deep chains, deeply nested callbacks, nested plugins, inline
  plugins and settings reads, long method chains, a module shared by
  packages, and assignment-chain exports. Clippy is clean.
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
- **Shared modules:** endpoints in a module no Express or Fastify package owns
  (a shared folder outside the packages) are not counted. Its router appears
  with no routes. This under-reports and never claims anything false.
- **No truncation note:** when the 64-level expression limit cuts an
  expression short, no note says so.
- **User acceptance** (the Express map in the app) is pending.

## Review

One light fresh review of `c6f387c` confirmed the node-express oracle facts and
found one blocker and five majors, all reproduced:

- **B1 (blocker): nested callbacks overflowed the stack and killed the
  worker.** The depth guard reset at each function body. It is now one
  reader-wide counter (64), plus an evaluator recursion cap (512). 20,000
  nested callbacks now pass on a test thread's stack.
- **M1: a module reached from two packages had two containers.** Validation
  then dropped every code-level declaration. There is now one program for the
  repository, and each component's container is the deepest package holding its
  module.
- **M2: nested plugins sharing a parameter name got a false registrar.** The
  previous value is now restored after a plugin body.
- **M3: anonymous inline plugins merged into one component.** Now an anonymous
  function is named by its line, a function expression by its own name, and the
  component key includes the role.
- **M4: long method chains were evaluated exponentially.** The receiver was
  evaluated twice per link, and budgets were per package. The callee is now
  taken from the evaluated receiver, budgets and parsing are shared across the
  run, and a 60-link chain is linear.
- **M5: `app.get('port')` was counted as a route.** An endpoint now needs a
  handler argument.

Minors fixed:
- `var app = module.exports = express()`.
- An `fp()` plugin's prefix is ignored.
- The note for `use(middleware, router)` is worded as a possibility.
- The oracle's `cors` guard now names a component that could exist.

After the repairs (`f75a8d7`):
- Rust 264.
- Oracles: 19 pass, 1 skipped.
- The Swift validator accepts 38/38 dumps.
- The worker, protocol and determinism suites pass.

**Confirmation** (`f75a8d7`, fresh release and debug builds, every probe rerun):
**PASS, no majors.**
- Nesting of 60,000 callbacks and 300-module import chains survive, with the
  "nested too deeply" note.
- 3,000 packages with 24-link chains take 4.3 s against a 4.2 s control (42 s
  before the repair).
