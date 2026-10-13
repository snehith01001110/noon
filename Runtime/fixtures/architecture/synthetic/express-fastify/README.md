# express-fastify (synthetic)

Written by hand for SM14.2; every fact cites `files.json`.

## `express-svc` (CommonJS)

- **The app:** `server.js:app` (`express()`). It registers:
  - `routes/users.js:router` at `/users`. The router is
    `express.Router()`, exported by `module.exports = router`; its routes
    include `.route('/').get().post()` chaining.
  - `routes/admin.js:admin` with **no label**: the prefix is
    `process.env.API_PREFIX`. It gets a `route_prefix_unresolved` note.
    `admin` is exported in an object literal and required by destructuring.
- **Not followed:** `app.use('/made', makeRouter())`. A router returned by a
  call gets a `registration_unresolved` note, and the router built inside the
  factory is not a system.

## `fastify-svc` (ESM)

- **The instance:** `app.mjs:app` (`Fastify({...})`). It registers:
  - the plugin `plugins/items.mjs:items` with label `/v1/items`, from
    `{ prefix }`;
  - `plugins/health.mjs:health` through `fp(health)`, with no prefix.
- **Not followed:** `app.register(import('./plugins/lazy.mjs'))`. A dynamic
  import gets `registration_unresolved`, and `lazy` is not a system.

## SM14.4 — imports

Two `imports` relations, and the family stays complete: `app.mjs:2-3` import
the two plugins. The Express side has none: its `require('./routes/users')`
calls name files without an extension, and the CommonJS subset never searches
extensions (`commonjs_file_search_unsupported`), because the inventory cannot
prove that no higher-priority candidate exists.

