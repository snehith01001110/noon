# taxonomy

- **Corpus:** `taxonomy`, shadcn-ui/taxonomy, a Next.js 13 app-router project
  with Prisma.
- **Pinned commit:** `298a8857c7128a0d121e7f699dfd729f23b3966d`.
- **License:** MIT (`LICENSE.md`, © 2022 shadcn).
- **Scope:** `full`. Packages, workspaces and scripts (SM06.1), and Next.js
  routes (SM14.1). The repository entity (SM06.0) is listed without its source
  groups.

Every fact was written from reading `package.json`, `.env.example`,
`prisma/schema.prisma`, `lib/db.ts`, `.husky/*` and the `app/` and `pages/`
file list at the pinned commit. None of it comes from extractor output.

## Expected

| Ticket | Facts |
| --- | --- |
| SM06.0 | `repository` `taxonomy`. Its source groups are not enumerated. |
| SM06.1 | `application` `taxonomy`, the only `package.json` in the repository. |
| SM06.1 | Seven `build_step` entities, each with `unresolved: scripted_build_unresolved` and the package as parent: `script dev`, `script build`, `script turbo`, `script start`, `script lint`, `script preview`, `script postinstall` (`package.json:10-16`). |

- **Contexts:** none, and the list is complete (`complete.contexts: true`).
  `package.json` has no `workspaces` field and no `pnpm-workspace.yaml` is
  tracked. A `pnpm-lock.yaml` on its own does not declare a workspace; this one
  is in single-project form (top-level `dependencies:`, no `importers:`). A
  single package without a workspace gets no `npm` context.
- **Relations:** none expected beyond `contains` (the package to its scripts
  through `parent`, and the repository to its source groups, which are not
  enumerated). Every other family is listed in `complete.families`, so none may
  appear:
  - `builds`, `packages` and `launches`: scripts are never analyzed.
  - `references` and `imports`: every dependency is a registry range, and
    SM06.0 emits no imports in this tier.
  - `starts_after`: there is no Compose file.
  - `routes`, `configured_endpoint`, `calls`, `reads`, `writes`, `registers`,
    `serves`, `binds`, `publishes` and `receives`: not allowed in a structure
    publication at all (`tier_violation`). They are listed so the case states it.
- **Complete kinds:** `application`, `library`, `build_step`, `component`,
  `datastore`, `interface`, `setting`, `external_endpoint`, `ingress` and
  `channel`. The repository has exactly one package and exactly seven scripts.
  No SM06 adapter produces any of the other kinds here: there is no Dockerfile
  (stages), no Compose file (ingress), and settings come only from code (SM11),
  never from `.env.example` or `env.mjs` at this tier.

## Judgment calls

1. **`application`, not `library`.** The package has a `start` script
   (`next start`, line 13), a `dev` script (line 10) and the app framework
   dependency `next` (line 70), and no `main`, `module`, `exports` or `bin`.
   This is the runnability rule excalidraw's case uses. `"private": true` plays
   no part in the decision.
2. **The package has no parent.** The protocol lets the repository contain only
   `source_group` entities, so a root-level package has no `contains` container.
3. **No technology is expected on the package.** Catalog technology for packages
   is not specified for SM06.1. An absent field is not compared.
4. **Husky hooks are not build steps.** `.husky/pre-commit` and
   `.husky/commit-msg` are Git hooks. Build steps come only from `package.json`
   scripts and Xcode run-script phases (Dockerfile `RUN` is a coverage note, not
   an entity). One hook is listed as forbidden; completeness of `build_step`
   covers both.
5. **`script turbo` is an opaque script, not Turborepo.** It runs
   `next dev --turbo`. There is no `turbo.json` and no workspace, so no context
   or tool may be inferred from the name.
6. **`.env.example` is treated like a tracked `.env`.** The protocol's excerpt
   rules cover `.env.*`. It holds a sample `DATABASE_URL` with credentials
   (`root:root@localhost:3306`) and `localhost:3000` URLs. These values are
   forbidden text, so they can never appear substituted into any fact.
7. **`datastore` and `interface` are complete with none expected**, rather than
   only forbidden by name. A datastore "inferred from `prisma/`" could carry any
   name, so completeness is the only exhaustive guard. The named forbids (`db`,
   `mysql`, `DATABASE_URL`, `prisma`, `/api/posts`, `/dashboard`,
   `/api/auth/[...nextauth]`) document the specific temptations. Whether the
   Prisma `datasource db { provider = "mysql" }` becomes a datastore in the
   `full` tier is for SM14's own oracle; this case does not decide it.
8. **Forbidden relations use `"*"` targets.** `pkg -> *` for
   `references`/`imports` is stronger than a `{kind?, name}` pattern per
   dependency, and the registry dependencies are also forbidden as `library`
   entities (`@prisma/client`, `next`). Both families are also complete with
   none expected.

## Not enumerated

- `source_group` entities and their `contains` edges (SM06.0 discovery).
- `owned_paths`, which an oracle does not record.
- Scripts' `detail` (the redacted command).
- Settings declared in `env.mjs` (`@t3-oss/env-nextjs`), Prisma models,
  NextAuth configuration, and the Stripe/Postmark clients: SM11/SM14 facts.
- Routes, left for SM14's full-scope oracle. Notes for that oracle:
  - `app/api/auth/[...nextauth]/_route.ts` is not named `route.ts`, so it is
    not a route handler.
  - `pages/api/auth/[...nextauth].ts` is the active NextAuth route, through the
    pages router.
  - App-router groups such as `(dashboard)` do not form URL segments.

## Open questions

- **The root package's `owned_paths`.** The protocol allows the root `""` only
  in the repository's `owned_paths`. A root-level package therefore cannot own
  `""`, and SM06.1 must say which paths it owns (top-level entries, or
  everything outside other owners). The oracle does not compare owned paths.

## Review (fresh)

A fresh review re-derived every fact from the pinned checkout
(`package.json`, `.env.example`, `.husky/*`, `prisma/schema.prisma`,
`lib/db.ts`, `pnpm-lock.yaml`, the route files and `LICENSE.md`). Every expected
entity, citation, direction and ticket held. Changes:

- **Completeness widened (minor).** `component`, `setting`,
  `external_endpoint`, `ingress` and `channel` were added to `complete.kinds`.
  No SM06 adapter can produce them for this repository. A `setting` from
  `.env.example` or `env.mjs`, or an `external_endpoint` from the Stripe or
  Postmark dependency, was previously only partly guarded by name.
- **Stale convention removed (minor).** The `pre-commit` forbid and judgment 4
  said Dockerfile `RUN` is a build-step source. Under the settled Dockerfile
  convention it is a coverage note on the stage. Both now name only
  `package.json` scripts and Xcode run-script phases.
- **Stale tooling claim removed (minor).** Judgment 8 said the checker crashes
  on `{kind?, name}` targets. It now tests for the pattern before the key
  lookup. The `"*"` targets are kept because they are stronger.
- **Wording.** The relations bullet no longer calls the code-level families
  "SM14 or later": `routes`/`configured_endpoint` come from SM10 and `binds` from
  SM11, and none is allowed in a structure tier. The application rule now also
  cites the absent `main`/`module`/`exports`/`bin`, matching excalidraw.
  The lockfile's single-project form is recorded.

Rejected suspicions:
- An `npm` context for the lone package: the convention is a workspace context,
  and node-express makes the same call.
- `technology: null` on the package: no package catalog is specified, so the
  field stays absent (no claim), as in node-express.
- No citation on the repository entity: it has no proof by protocol, and the
  other cases do the same.

## SM14.1 — Next.js routes

Written from the `app/` and `pages/` file lists, each route file's exports,
`middleware.ts` and `next.config.mjs` at the pinned commit.

- **Routes:** 21 `component`s, children of the package, named by their URL
  pattern. The package `registers` each one with that pattern as the label.
  - **Route handlers** (`app/**/route.ts(x)`), with their exported methods:
    `/api/og` (GET), `/api/posts` (GET, POST), `/api/posts/[postId]` (DELETE,
    PATCH), `/api/users/[userId]` (PATCH), `/api/users/stripe` (GET) and
    `/api/webhooks/stripe` (POST).
  - **Pages** (`app/**/page.tsx`): `/`, `/login`, `/register`, `/dashboard`,
    `/dashboard/billing`, `/dashboard/settings`, `/docs/[[...slug]]`,
    `/guides`, `/guides/[...slug]`, `/editor/[postId]`, `/[...slug]`, `/blog`,
    `/blog/[...slug]` and `/pricing`.
  - **The pages-router API route** `/api/auth/[...nextauth]`
    (`pages/api/auth/[...nextauth].ts`). It has a default export, so its
    methods are not declared.
- **Decisions:**
  - Route groups such as `(marketing)` are not part of the path.
  - Dynamic segments keep their bracket spelling.
  - `app/api/auth/[...nextauth]/_route.ts` is not a route file (only
    `route.*` is). That path comes only from the pages router.
  - `layout`, `loading` and `not-found` files are not routes.
  - Metadata files (`robots.ts`, `opengraph-image.jpg`) are not modeled.
  - `next.config.mjs` wraps a literal config in `withContentlayer(...)`. It names
    no `basePath`, `pageExtensions` or `i18n`, so paths take no prefix.
- **Middleware:** `middleware.ts` redirects by its own logic, so its effects are
  withheld. It gets a `middleware_unanalyzed` coverage note, and its matcher
  patterns are forbidden as routes. The routes themselves stay.
- **Prisma:** the datasource remains forbidden as a datastore. SM14 does not
  model Prisma datasources as deployed stores.

## SM14.4 — imports

Eight key `imports` relations. The family is no longer complete: there are 72,
mostly route components and groups importing `lib`, `components` and `config`.
- **Resolution:**
  - `tsconfig.json` maps `@/*` to `./*` (baseUrl `.`).
  - Its `plugins: [{"name": "next"}]` is a language-service plugin for the
    editor and does not change resolution, so the architecture resolver
    ignores it.
  - `contentlayer/generated` maps to `./.contentlayer/generated`, which is
    generated and not in the repository. Its 7 imports stay unresolved
    (`web_alias_unresolved`).
- **Entities:** the groups `lib`, `components`, `config` and the root group
  "Project files" (for `env.mjs`). Each is cited by a member file.

