# web-worker-site (synthetic)

SM24 on a small vanilla site shaped like a browser game with a multiplayer
Worker:

- `package.json` is private with no `bin`, `main` or framework, but
  `index.html` beside it loads a module script and a `wrangler.jsonc` sits
  there too: the package is an **application** owning the root.
- `index.html` is a **web page** component (under the root's project files)
  importing `src/client`.
- `src/client/menu.js` lazily imports the games: a literal with a query
  (`?v=3`) and a substitution-free template are imports to `src/games`; the
  `${name}` template is not, and is counted in a note.
- `wrangler.jsonc` is a `cloudflare` context: the Worker `game-api` owns
  `worker/`, and the Durable Object `GameRoom` is a component owning
  `worker/room.js`. Only the `vars` name reaches the map, never its value.
- The client finds the API through a `<meta>` tag, so no call to the Worker
  is drawn (`calls_unresolved` on the Worker).
