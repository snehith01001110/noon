# SM25 — standalone Dockerfiles and Supabase

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM25 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM24. Model
check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh, a
match.

## The defect

paloma-data, a Python CLI with a Dockerfile and a Supabase project, mapped
without either:
- **The Dockerfile:** only Compose services read Dockerfiles, so with no
  Compose file its image, stages and `ENTRYPOINT` weren't there.
- **Supabase:** it had no adapter. The six edge functions, the 48 migrations
  and the Postgres database they declare were only folders.

## The change

**Adapter `docker_image` (full tier).** A Dockerfile that no Compose service
builds is a `dockerfile` context with its image.
- **Which Dockerfiles:** `Dockerfile`, `Dockerfile.<x>`, `<x>.Dockerfile` and
  `Containerfile`.
  - **Skipped:** one that Compose builds (`Declarations.built_dockerfiles`,
    every Dockerfile a service names, read or not), and one directly in a
    Skaffold artifact's build context (`image_dirs`, since a profile may
    select it: Online Boutique's `Dockerfile.debug`).
  - **Also skipped:** one under a hidden folder (`.devcontainer`,
    `.codesandbox`, `.github`: dev environments), `node_modules`, `vendor`
    or `third_party`.
- **The image:** an `application`, named by the built stage's literal
  `LABEL org.opencontainers.image.title` (newly read by `dockerfile.rs`), or
  else its folder (the repository's name at the root).
  - **Its detail:** "Docker image · runs <ENTRYPOINT CMD>", redacted.
  - **Its reference:** the external base image.
- **Stages:** components under the image. `COPY --from` between them is
  `packages`, and `RUN` is noted as opaque, as for Compose builds.
- **Copies:** the build context is the Dockerfile's folder (Docker's default).
  - **To a package:** a `COPY` of a path a package owns, or that holds
    packages, is `packages` from the copying stage to the package. The label
    is the image destination, preferring a copied folder. `.dockerignore` is
    honored.
  - **Ownership:** the image owns its Dockerfile, plus copied paths no package
    owns.
  - **Unlinked, with a note:** a source not in the repository under that
    folder, such as built output or another context.
- **Deviation from the ticket's wording:** the ticket says the image "serves"
  the package. PROTOCOL's `packages` ("packager (image) → packaged item") is
  the family that means this, so the link is `packages`.

**Adapter `supabase` (full tier), new context kind `supabase`.**
- **The project:** a `supabase` folder with `config.toml`, `functions/` or
  `migrations/`. It is a context, and its application is named by
  `project_id`, or "Supabase".
- **Edge functions:** each `functions/<name>/` with an `index` script is a
  component. `_shared` is not.
- **Postgres:** a `datastore` owning `migrations/`. Its detail lists the
  tables the migrations create, after drops and renames. Temporary,
  commented-out and dollar-quoted function-body tables don't count. Views
  count as part of the database.
- **reads/writes:** only through a binding proven in the same script, and only
  for literal statements on migration tables.
  - **postgres.js:** a client from `Deno.env.get("SUPABASE_DB_URL")`. It may
    pass through constants, local helpers' returns, parameters filled at every
    call site, `sql.begin` transactions and `sql.reserve()`.
  - **supabase-js:** `.from("t").select()` reads, and
    `insert`/`upsert`/`update`/`delete` write, on
    `createClient(Deno.env.get("SUPABASE_URL"), …)`.
  - **Names:** they resolve by scope, so shadowing, loops, patterns, `var` and
    reassignment are respected.
  - **SQL:** a small reader takes table names after
    `insert into`/`update`/`delete from`/`merge into`/`truncate` (writes) and
    `from`/`join`/`using` (reads). It skips CTEs, `do update`, `for update`,
    function calls, `extract(… from …)` and `distinct from`.
  - **Not linked:** everything else gets one plain note per function.
- **Bounds:**
  - **Per script:** 1 MiB, 200,000 nodes and 2,000,000 resolution steps.
  - **Per run:** 50,000,000 resolution steps, 16 projects and 256 functions.
  - **SQL:** 20,000 tokens per statement and 2,000,000 per migration, with a
    note.
  - **Tables:** 2,048, in indexed maps, so create and drop cycles stay linear.
  - **When the work runs out:** the rest of the script is noted as not fully
    analyzed, never as unproven.

**Inventory:** a Supabase project's `config.toml` and migrations, and
`Containerfile`, are declaration files, read first. The `structure` adapter
moves to version 4, since folder file counts include them.

**Names:** Map coverage shows "Standalone Dockerfiles" and "Supabase", and the
context menu shows "Supabase project".

**Docs:** PROTOCOL (the context kind, both adapters, the first `reads`/`writes`
producer, structure v4), the fixture README's naming rules, the support matrix
(GitHub Actions and Cloud Run listed as not mapped), the map guide, and the UI
checklist.

## Results (read-only, private runtime)

paloma-data:
- **The overview:** three cards. The Python package `paloma-data`, its image
  (`paloma-data · Dockerfile`, "runs paloma-data --help", from
  `python:3.12-slim`) with a `packages` arrow labelled `/app/src`, and the
  Supabase project.
- **Supabase's inside:** six functions beside Postgres ("39 tables:
  ingest.source_sync_state, …").
- **Reads:**
  - `paloma-data-progress` reads 14 statements' tables;
  - `venue-live-details` reads through its directly bound client.
- **Notes, all truthful:**
  - `paloma-conflict-review` and part of `venue-live-details` connect through
    `scopedDatabaseUrl()`, which returns either `SUPABASE_DB_URL` or a pooler
    URL it rebuilds with other credentials. So their 29 tagged templates are
    "not proven to be this project's database".
  - 8 statements name no migration table: `ingest.ingestion_runs` and
    `public.establishments` aren't created by any migration, and one statement
    has no table.

The corpus:
- **No change outside the new adapters:** compared with SM24's dumps, only the
  structure version moved.
- **FastAPI:** its Compose-driven Dockerfiles are unchanged.
- **Online Boutique:** no standalone images, since its Dockerfiles are in
  Skaffold contexts.
- **node-express-realworld:** gains its Nx-generated root Dockerfile as an
  image. Its oracle pins this as SM25 facts, cited at the pinned commit: the
  context, the image, the opaque `RUN`, and the unlinked `COPY dist/api`.
- **excalidraw:** `.codesandbox` Dockerfiles stay out, since they sit under a
  hidden folder.

## Checks

Logs: `build/SM25/final.log`.
- **Totals:**
  - Rust 332 + 1. Clippy first failed on two complex types and an unused
    field; those were fixed and it is now clean. fmt is clean.
  - The corpus oracles at SM25: 27 pass and 1 skipped (APFS), with citations
    checked for all 28 cases.
  - The Swift validator accepts the dumps.
  - Core 234.
  - The worker (9), protocol (6), determinism (4, 1 skipped) and refresh (6)
    suites.
  - The map harness, and the Debug build.
- **Rust unit tests** (new):
  - Docker: a paloma-shaped image; built, Skaffold and hidden Dockerfiles
    skipped; stages, a title, a copied file and a missing source.
  - Supabase:
    - the SQL reader, and migrations with renames, drops and function bodies;
    - an end-to-end project: constant, helper, transaction, parameter and
      supabase-js bindings, with unproven, shadowed, loop, exported, computed
      and undeclared cases;
    - a hostile script and migration, about 0.5 s in release.
- **Oracles:**
  - the new synthetic case `solo-data-platform` (paloma-shaped, with
    completeness on `reads`, `writes`, `packages` and `datastore`);
  - node-express-realworld's SM25 facts;
  - the checker accepts `supabase` contexts, and `verify.sh` checks facts
    through SM25.
- **The rest:** Core (UserText lines added), the Swift validator on the dumps,
  the live suites, the map harness, and the Debug build.

## Review

A light fresh review (`build/SM25/review.md`) found 2 blockers and 4 majors.
All are repaired.

**The blockers.** Both were hostile input past the 120 s deadline.
- **B1: Supabase name lookups.** They rescanned every enclosing scope on each
  use, and charged only part of it.
  - **The repair:** each scope (block, `switch` body, function, loop,
    `catch`) is indexed once per script, with all of its work charged. A
    lookup now costs the scope depth, and resolved values are memoized per
    declaration. The use list is no longer copied.
  - **The tests:** 2,000 templates, 10,000 declarators beside 10,000
    templates, and 30,000 parameters all resolve, in 0.5 s for the suite in
    debug. Shapes over the 200,000-node bound aren't read.
- **B2: Dockerfile copies × packages.** The work was uncharged and never
  deduplicated.
  - **The repair:** each distinct source is looked up once per image, through
    a sorted index of owned paths (a prefix walk for the owner, a range for
    the packages inside). The bound is 4,096 sources per image, with a note.
  - **The test:** two Dockerfiles of 2,000 lines × 250 sources, over 2,000
    packages, take 0.13 s in release.

**The majors.**
- **M1: false reads and writes through shadowed or rebound names.** Six
  shapes are fixed, with a test that publishes no link for any of them:
  - `switch`-case declarations;
  - `function*` expressions;
  - `[sql] =` and `({ sql } =)`;
  - `for (sql of …)`;
  - a function escaping through `{ run }`.
- **M2: secrets in the image detail.** The detail now names the program only
  (and a script or path right after it), never arguments. A test covers
  `--requirepass`, tokens and Bearer headers.
- **M3: links the build context forbids.**
  - `../` sources are outside the folder and aren't linked.
  - The per-Dockerfile ignore file is `<Dockerfile>.dockerignore`.
  - A package counts only when one of its own files survives `.dockerignore`.

  A test covers `*` then `!api`.
- **M4: Skaffold `docker.dockerfile` in a subfolder.** It counts as built,
  with a test.

**Minor notes applied:**
- **Fallbacks:** only `?? ""`.
- **postgres.js options:** options that change the host or database refuse
  the binding.
- **Other templates:** `String.raw` and imported tags aren't counted as
  unproven.
- **Proofs:** each step names its own statement's tables.
- **The SQL reader:** nested comments, and `E'…'` strings.
- **Labels:** an unresolved `WORKDIR` gives no label.
- **CMD:** an `ENTRYPOINT` resets an inherited `CMD`.
- **Test images:** Dockerfiles under `test`, `tests`, `testdata` and `e2e`
  aren't images (Kubernetes' `test/images`).
- **Budget cuts:** a cut no longer leaves an empty context.

**Left as limitations:**
- `drop materialized view` and `alter table … set schema` aren't tracked;
- a Compose build whose path uses `${…}` may reappear as a standalone image;
- extra contexts count toward the context limit, as other adapters' do.

**Final confirmation: PASS.**
- **The probes:** the reviewer reran every original probe on a fresh release
  runtime. Twelve hostile function scripts map in 6.6 s, and the hostile
  Dockerfiles in 1.23 s; both had timed out.
- **The majors:** none of the false-link shapes publishes a link.
- **Regressions:** none. paloma-data keeps its three relations, and
  Kubernetes drops its test images.

Two of its new minor notes are applied:
- `survives()` counts every entry it visits (4,096 at most), a nested
  package's too;
- a second command word is kept only when it is a path or a script by its
  extension, so `mysqld p4ss.w0rd` reads "runs mysqld".

Left as noted, both under-claims rather than false links: a computed options
key, and `sql.options = …` or `import { sql as other }` making `sql` unknown.

## Not done

- **User acceptance (pending):** paloma-data's three cards, Supabase's inside,
  and the Postgres tables in the inspector.
- **Duplicate folder cards:** each function's folder and `supabase/migrations`
  also show as folder cards inside the Python package, because the package
  owns the root. The Supabase entities win ownership of those paths, so the
  folders own no files in the full tier, but the cards stay. This is SM24's
  pattern (the Worker's folder), here with seven cards. Folding such groups
  would change the frozen SM07 scene rules, so it is a backlog candidate, not
  part of this ticket.
- **Calls into functions:** edge-function calls from clients, and functions'
  calls to each other, aren't drawn.
