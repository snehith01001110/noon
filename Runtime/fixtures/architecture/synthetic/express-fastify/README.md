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
