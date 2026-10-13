# node-express-realworld (declarations)

**Corpus:** `node-express-realworld-example-app`, from
gothinkster/node-express-realworld-example-app, pinned at
`30b68e1e881462b2f4164ea09ab4c4f5699c7b0b` (2024-01-04).

**License:** MIT, as `package.json:4` declares (`"license": "MIT"`). The
repository has no license file at this commit.

**Scope:** `full` (it was `declarations`, written for SM06.0 and SM06.1; SM14.2 below adds the Express facts). It covers the package,
its scripts and workspaces. Routes, Prisma, datastores and clients wait for
SM14, which needs its own full-scope oracle written from source review.

## Expected facts

| Ticket | Fact | Proof |
| --- | --- | --- |
| SM06.0 | `repository` `node-express-realworld-example-app` | None: the repository entity has no proof. |
| SM06.1 | `application` `@api/source`, unhomed, with no container | `package.json:2` (name), `:6` (start script), `:22` (express) |
| SM06.1 | `build_step` `script start`, `script build` and `script test`, each `scripted_build_unresolved` and parented under `@api/source` | `package.json:6`, `:7`, `:8` |

There are no contexts and no relations. `package.json` has no `workspaces`
field, and `package-lock.json` holds only the root package and `node_modules/`
entries, none of them `"link": true`. Every dependency is a registry semver
range: there is no `workspace:`, `file:` or path dependency.

## Completeness

- **`complete.contexts: true`**, with no contexts.
- **`complete.kinds`:** `application`, `library`, `build_step`, `component`,
  `interface`, `datastore`, `ingress`, `setting`, `channel` and
  `external_endpoint`. Only the one application and three
  build steps exist; there are no libraries.
- **`complete.families`:** `references`, `imports`, `packages`, `builds`,
  `launches`, `starts_after`,
  `registers`, `serves`, `routes`, `calls`, `reads`, `writes`,
  `configured_endpoint`, `publishes`, `receives` and `binds`, all empty.

All of these are exhaustive **for the declarations scope** only (see judgment
call 6).

## Forbidden facts

- **Name-based datastores:** `prisma` and `src/prisma` (the directory) and
  `@prisma/client` (a client-library dependency).
- **A dependency as a system:** `express` as an application or a library.
- **Wrong kind:** `@api/source` as a library.
- **Nx projects as packages:** `api` (the project.json name), and `e2e` as an
  application or a library.
- **Non-script build steps:**
  - `script seed`, from `prisma.seed`;
  - `script serve`, `script lint`, `script docker-build` and `script e2e`, which
    are Nx targets.
- **An ingress from a comment:** `3000:3000` appears only in a Dockerfile
  comment.
- **Inferred script effects:** any relation out of `script start`,
  `script build` or `script test`.
- **Local references:** `references` out of `@api/source`; every dependency is
  a registry range.
- **Express mounting as routes:** the `routes` family from Express router
  mounting (`routes.ts:13`).
- **Secret text:** the hard-coded fallback JWT secret `superSecret`
  (`auth.ts:16`).

## Judgment calls

1. **Application, not library.** The root package has a `start` script
   (`nx serve`) and the express dependency, which meets the README's runnable
   rule for a web/server app. `project.json:5` `"projectType": "application"`
   agrees, but it is not the deciding evidence.
2. **Name.** The entity is named by the `package.json` name `@api/source`, not
   the Nx project name `api` (`project.json:2`) or the Docker tag `api`.
3. **No container for the package.** The protocol lets the repository contain
   only `source_group` entities, so the root package has no `parent`. SM06.0
   source groups are not enumerated; no oracle entity depends on them.
4. **Nx is not a workspace context.**
   - `nx.json` and the two `project.json` files are Nx configuration. The
     protocol has no Nx context kind, and an Nx project is not a package.
   - `e2e/` has no `package.json`, so it is no package. Its
     `implicitDependencies: ["api"]` is no `references` edge.
   - Nx targets (`serve`, `lint`, `docker-build`, `e2e`) are not package.json
     scripts and are never named `script <name>`.
5. **`prisma.seed` is not a script.** It is a Prisma configuration value under
   the `prisma` key, not under `scripts`.
6. **Completeness is scope-bound.**
   - The Dockerfile (a single unnamed `FROM` stage with three `RUN` lines at
     14, 18 and 22) is deployment (SM10.2) and is not enumerated. The
     structure tier this case is checked against holds SM06 facts only, so its
     `dockerfile` context, stage note and any `packages` relation never appear
     there; the completeness lists make no claim about the full tier. (`RUN`
     lines are a coverage note on the stage, never `build_step` entities.)
   - Likewise, SM14's routes, interfaces, components and Prisma datastore are
     outside its completeness. SM14 needs its own full-scope oracle, not these
     completeness lists.
   - Forbidden facts, by contrast, hold at every ticket. That is why route
     interfaces and a Prisma-declared datastore are not forbidden by name; only
     name- and directory-based inferences are.
7. **The `routes` family is forbidden permanently.** Express `Router().use`
   mounting is framework registration (SM14's `registers`), not a proxy,
   ingress or Service-selector rule.
8. **`superSecret` is treated as a credential.** It is the literal fallback
   for `JWT_SECRET` in `auth.ts:16`, `:21` and `token.utils.ts:4`. No `.env`
   is tracked; `.gitignore:36` ignores it.
9. **No technology, no coverage notes.** No `technology` is expected on the
   package, because no package catalog entry is defined yet. No coverage notes
   are expected for the scripts: the entity's `unresolved` code carries the
   fact.

## Not enumerated

- SM06.0 source groups.
- Dockerfile facts.
- Express registration and route interfaces.
- The Prisma datasource (`schema.prisma:1-4`, `env("DATABASE_URL")`).
- The Dockerfile `ENV` and `process.env` settings.
- The e2e axios base URL (`e2e/src/support/test-setup.ts:9`).
- Imports.
- Registry dependencies.

## Review (consistency)

- **Confirmed (minor):** completeness was narrower than in the other
  declarations-scope cases (`taxonomy`, `ripgrep`, the synthetic ones) for the
  same reasons. Settings come only from code (fixture conventions), no SM06.1
  rule yields a `channel` or `external_endpoint`, and the structure tier has no
  `imports` (plan SM06.0) or `packages`. Those are now complete with none.
- **Checked and kept:** `@api/source` is an `application` under the shared npm
  rule (a `start` script plus `express` in `dependencies`, no main/exports);
  a lone package with no `workspaces` has no context, as in `taxonomy`.

## Review (fresh)

Re-derived every fact from `package.json`, `package-lock.json`, `project.json`,
`e2e/project.json`, `nx.json`, `Dockerfile`, `.gitignore`, `src/main.ts`,
`src/app/routes/routes.ts`, `auth.ts` and `token.utils.ts` at the pin. All
expected entities, kinds, parents, `unresolved` codes and citations hold.

- **Fixed (minor):** `complete.families` omitted `publishes`, `receives` and
  `binds`, which `taxonomy` lists. None can appear in a structure publication
  (`tier_violation`), so they are now complete with none.
- **Fixed (minor):** the script forbids named only some families, and
  `script test` had none. Scripts are permanently opaque, so all three now
  forbid every family (`["*"]`) as source, as in `taxonomy`.
- **Fixed (minor):** added `references` out of `pkg` (permanently true: no
  `workspace:`, `file:` or path specifier, no lockfile `link`) and `express` as
  a `library`. Both were covered only by declarations-scope completeness, while
  forbidden facts hold at every ticket.
- **Fixed (minor):** judgment call 6 said Dockerfile facts lie outside the
  context and `packages` completeness, contradicting `complete.contexts: true`
  and `packages` in `complete.families`. Reworded: the structure tier never
  holds SM10.2 facts, and `RUN` lines are stage notes, not `build_step`s.
- **Rejected:** an `npm` context for the root (no `workspaces` field); Nx
  `project.json` as a package or context (no protocol kind); `e2e` forbids
  catching the legitimate `e2e` source group (they carry `application`/
  `library` kinds); `superSecret` matching anything legitimate (it occurs only
  as the fallback literal at `auth.ts:16`, `:21` and `token.utils.ts:4`).
- **Not forbidden on purpose:** `imports` out of `pkg` (left to SM14/SM15; it
  is complete-with-none only for this tier).
- **Open (producer question, not an oracle fact):** a root package cannot own
  `""` (reserved for the repository), so SM06.1 must choose its `owned_paths`
  explicitly; the oracle does not compare them.

## SM14.2 — Express registration

Written from `src/main.ts`, `src/app/routes/routes.ts`, the four
`*.controller.ts` files and `auth/auth.ts` at the pinned commit.

- **Components** (children of the package), named `<file>:<binding>`:
  - the app `src/main.ts:app`, from `express()`;
  - the anonymous router `routes.ts:default`, exported by default;
  - `routes.ts:api`;
  - the four controllers' `router`s.
- **Registrations** (`registers`):
  - app → `routes.ts:default`, from `app.use(routes)` with no prefix. `routes`
    is the default import of `./app/routes/routes`.
  - `routes.ts:default` → `api`, with label `/api`.
  - `api` → each controller router, through `.use(controller)`. Each is a
    default import.
- **Endpoints** (`router.get('/tags', …)` and the like) belong to their
  router's detail, as FastAPI's do in SM11. They are not separate entities.
- **Withheld:**
  - `express.static(__dirname + '/assets')`: `__dirname` is the build output at
    run time. It gets a `static_root_unresolved` note, and `serves` is
    forbidden.
  - `auth.optional`/`auth.required` (express-jwt) and `cors()` are middleware,
    not routers, and are forbidden as components.
- **Forbidden text:** `superSecret`, the committed JWT secret fallback.

## SM14.4 — imports

Every `imports` relation, so the family stays complete: 13 relations.
- **Resolution:** `tsconfig.json` is solution-style (`files: []`,
  `include: []`). Each file resolves under the one referenced project whose
  scope includes it: `tsconfig.app.json` for `src/**/*.ts`, `tsconfig.spec.json`
  for tests. Both inherit `moduleResolution: node`, and the extension search
  finds dotted names such as `./tag/tag.controller`.
- **Owners:** route components own their files.
  - `routes.ts` is owned by two components (`default` and `api`). The owner
    rule picks the byte-smallest ID, so `main.ts:4` imports the `api` router.
  - Other files belong to the source groups `src/app`, `src/prisma` and
    `src/tests`, cited by a member file.
- **Cross-check:** an enumeration of the import statements, done without the
  extractor, agrees. Its line-based scan misses two multi-line imports
  (`article.controller.ts:15`, `article.service.test.ts:6`), which are cited
  here from source.

### Deferred expectation

`src/tests/prisma-mock.ts:3` imports `../prisma/prisma-client` (tests →
`src/prisma`). That file is in neither referenced project's scope: the app
excludes `src/tests/**/*`, and the spec project includes only test-named files.
TypeScript still compiles it, because test files import it, but the resolver
does not follow the program. The import is left unresolved with a note, and is
not in `expected.json`.

