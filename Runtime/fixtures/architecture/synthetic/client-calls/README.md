# client-calls (synthetic)

Written by hand for SM14.3; every fact cites `files.json`.

- **The frontend:** `web/` is a Vite app. Its `index.html` loads `/src/main.ts`,
  which calls `client.setConfig({ baseURL: import.meta.env.VITE_API ?? "" })`.
  `src/client/sdk.gen.ts` is a generated hey-api client (by its header) with
  four operations.
- **The build:** the `Dockerfile` stage `web-build` copies `./web`, declares
  `ARG VITE_API=` (empty) and runs the build.
  - Vite keeps that environment variable over `web/.env`, whose value is never
    read, so the base URL is `""`.
  - The `api` service's image copies the build output to `/app/app/static`,
    and `app.main:app` mounts that folder with `StaticFiles` (SM11 `serves`).
- **Expected:**
  - **One `calls`** from the `web` package to `app.items:router`, labelled
    `/api/items/`, for GET and POST `/api/items/` and DELETE
    `/api/items/{id}`. These match the decorators under the `/api` include
    prefix and the router's `/items` prefix.
  - **A `call_unmatched` note** for GET `/api/reports/`.
- **Ignored:**
  - `tests/setup.ts` also configures the client. It is not in the bundle, so it
    is not a second configuration.
  - `web/.env`'s URL must never appear in the publication.
