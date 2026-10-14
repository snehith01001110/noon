# solo-data-platform (synthetic)

SM25 on a personal data tool: a src-layout Python CLI with a Dockerfile and no
Compose file, and a Supabase project.

- `Dockerfile` (no Compose service builds it) is a `dockerfile` context. Its
  image, named after its folder (the repository at the root), owns the
  Dockerfile and `packages` the Python package whose `src` it copies,
  labelled `/app/src`. `RUN` is noted as opaque.
- `supabase/config.toml` names the `supabase` context and its application
  `solo-platform`. Six `functions/<name>/` folders are edge functions under it;
  `_shared` is not one.
- The migrations declare a Postgres datastore: tables after renames and drops,
  never temporary, commented-out or function-body ones.
- `reads`/`writes` come only through proven clients and literal statements on
  those tables: a constant (`venue-feed`), a helper and a transaction
  (`review-queue`), a parameter filled at every call (`review-list`, reading a
  view), and supabase-js (`progress`). `credentials` has no database, and
  `media-upload` rebuilds its URL with another user, so it is a note.
