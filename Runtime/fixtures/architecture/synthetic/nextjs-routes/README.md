# nextjs-routes (synthetic)

Two Next.js apps and a plain package. Written by hand for SM14.1; every fact
cites `files.json`.

## `web`

`next` in `dependencies`; no `app/` or `pages/` at the package root, so the
`src/app` and `src/pages` routers apply.

- **Registered**, by its path:
  - App-router pages: `/`, `/products/[id]` (the `(shop)` route group is not in
    the path) and `/dashboard`.
  - Route handlers, with their methods:
    - `/api/items`: GET from `export const GET =`, and POST.
    - `/api/health`: GET and HEAD, from `export { handler as GET, handler as HEAD }`.
    - `/api/proxy`: `export *` declares no methods, so none are claimed.
  - Pages-router routes: `/about`, `/blog` (from `blog/index.tsx`) and the API
    route `/api/legacy`.
- **Not routes:**
  - the private `_lib` folder, even with a `route.ts`;
  - `layout`, the `@modal` slot's `default`, and the `@stats` slot page (it
    renders inside `/dashboard`);
  - `_app` and `_document`.
- **Withheld:** the intercepting `@modal/(.)products/[id]` page, with an
  `intercepting_route_unresolved` coverage note.

## `site`

`next.config.mjs` sets `basePath` from the environment. Its pages (`/` and
`/guide`) are registered, but the registrations carry **no path label**, and a
`route_prefix_unresolved` note explains why. A label is the claimed URL path.

## `tool`

No `next` dependency, so its `app/settings/page.tsx` is not a route.
