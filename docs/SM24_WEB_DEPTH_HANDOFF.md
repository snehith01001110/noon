# SM24 — web lens depth for small apps: literal dynamic imports, HTML entries and Cloudflare Workers

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM24 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM23. Model
check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh, a
match.

## The defect

tigermonkey, a vanilla ES-module game site with a Cloudflare Worker, had three
problems:
- it mapped as one "Library" package whose folders sat outside it;
- its nine lazy `await import("./golf-ui.js?v=…")` loads were unsupported by
  design;
- `wrangler.jsonc` wasn't read, so the Worker and its Durable Object weren't
  there.

## The change

- **Literal dynamic imports** (`js_index` architecture mode): `import("…")`
  with one string argument, or a template with no substitution, is an import
  (`dynamic_import`) resolved like a static one, query suffix included.
  - A computed target (a `${…}` template, a variable, or an options argument)
    is a note, now worded for the map.
  - The legacy dependency graph is unchanged.
- **Web pages** (`web_imports`): an HTML file that loads a module script is a
  "Web page" `component` owning the file, under the file's owner. Its script
  imports start from the page.
- **npm package kind:** an `index.html` that loads a module script, or a
  wrangler configuration, beside a `package.json` makes the package an
  `application` that owns its directory, even when it is private with no
  framework.
  - The wrangler files are now declarations, read first.
- **Adapter `cloudflare`** (full tier, new `cloudflare` context kind in Rust,
  Swift and PROTOCOL):
  - **Reading:** `wrangler.json`, `.jsonc` (its own comment-tolerant reader)
    and `.toml`.
  - **The Worker:** an `application` homed in the context, owning `main`'s
    folder. Its detail is "Cloudflare Worker · vars NAMES · workers.dev ·
    routes …"; vars values are never read into the map.
  - **Durable Objects:** each class is a `component` under the Worker,
    owning the file that exports it, with the binding as a second proof.
  - **Calls:** none are drawn. A `calls_unresolved` note says why: the
    client's address for the Worker isn't a literal.
  - **Names:** Map coverage calls the adapter "Cloudflare Workers", and the
    context kind reads the same.
- **Oracles:** the new synthetic case `web-worker-site` (the tigermonkey
  shape). The checker accepts `cloudflare` contexts, and `verify.sh` checks
  facts through SM24.
- **Docs:** PROTOCOL, the fixture README's npm rules, the support matrix, the
  map guide and the UI checklist.

## Results on tigermonkey (read-only, private runtime)

- **Overview:** two cards, the site `tigermonkey` (an application owning the
  root) and its Worker `tigermonkey-multiplayer`, with an import arrow between
  them.
- **The Worker's inside:** `GameRoom` (Durable Object), importing
  `src/shared`.
- **The site's inside:** `index.html` (Web page) importing `src/client`, plus
  the folders.
- **The lazy games:** they live in `src/client` itself, so their dynamic
  imports stay inside that folder and don't add an arrow.
- **Notes:** the `<meta name="multiplayer-api">` address leads to the
  Worker's `calls_unresolved` note.

## Checks

Logs: `build/SM24/final.log`.
- **Totals:** Rust 320 + 1, Clippy and fmt clean; the Swift validator accepts
  all 52 dumps; Core 234; the Debug build succeeds.
- **One corpus oracle failed at first:** `synthetic/express-fastify` pins
  `imports` as complete. Its `app.register(import('./plugins/lazy.mjs'))` is
  now a real import from the app component to its package. The fact was added
  at SM24, cited from the source, and the case passes.
- **Rust:** new unit tests for literal dynamic imports (the map follows them,
  the legacy graph doesn't), Wrangler reading (JSONC, trailing commas, TOML),
  and the Worker with its Durable Objects and redacted vars.
- **The rest:** the corpus oracles at SM24 with the new case, the Swift
  validator on the dumps, the live suites, the legacy web, JS and CommonJS
  graph suites, Core, the projection and map checks, and the Debug build.

## Not done

- **Review:** the light fresh review is pending.
- **User acceptance:** the UI is the user's to accept (pending):
  - tigermonkey's two cards and the Worker's inside.
- **Folders:** the site's `worker` folder group stays under the site with
  no files of its own, because the Worker owns them. This is the same pattern
  as Compose services that own a package's folder.
