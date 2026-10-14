# Map coverage review — October 14, 2026

The user asked why some repositories are mapped well (Atlas itself) while
their own projects (`paloma-data`, `pixel-pane`, `tigermonkey`) show almost
nothing; whether both lenses are needed; why Atlas's own map says "Partial
map"; and whether the size limit can go. This review ran the analyzer on all
four repositories through a private runtime (read-only on the repositories)
and read the code paths involved. It is a review only: the tickets at the end
(SM19–SM27) are for the next session, in the order given.

## What the analyzer produces today

| Repository | Files | Systems (overview cards) | Groups inside | Connections: interactions / dependencies | Why |
| --- | --- | --- | --- | --- | --- |
| atlas | 772 | 8 (Cargo, SwiftPM and Xcode packages) | 35 | 0 / 6 `references` | Multi-package; the `launches` arrow is gone (below) |
| paloma-data | 283 | 1 (Python project) | 21 | 0 / 0 | Single package; no Python imports lens; Supabase, standalone Dockerfile and Cloud Run aren't read |
| pixel-pane | 193 | 1 (Xcode app target) | 16 | 0 / 0 | Single module; Swift references inside a module aren't a lens |
| tigermonkey | 59 | 1 (npm package, shown as "Library") | 7 | 0 / 6 `imports` | Single package; the Worker config isn't read; 9 dynamic imports unsupported |

Each row's connections are what the *whole-repository* view can draw. The
six tigermonkey imports (`src/client → src/shared`, `worker → src/shared`,
`test → …`, `scripts → …`) are real and appear only after opening the one
card, in the Dependencies lens.

## Findings

### 1. The overview draws one card per declared system, so a single-package repository is one card

`ArchitectureProjection.systems` (PROTOCOL "Selection rules for SM07") puts a
card on the overview for every application, library, datastore, channel,
external endpoint and ingress that has no system above it. Atlas declares
nine of them (three Cargo packages, five SwiftPM packages, the Xcode target),
so its overview is rich. paloma-data, pixel-pane and tigermonkey each declare
exactly one, so their overview is one card with "+N more", and everything the
analyzer found (21, 16 and 7 folders, and tigermonkey's 6 imports) sits one
click away. Nothing tells the user that.

The card's preview rows make it worse. Previews rank "declared targets, then
boundary children, then by ID". With no connections, rank is by ID, and IDs
are `npm:…` or `structure:dir:<base64 path>`, so:
- tigermonkey previews four npm scripts (`script check:api`, `script dev`…)
  and hides every source folder under "+4 more";
- paloma-data previews `Project files`, `.github`, `assets`, `docs` and hides
  `src/paloma_data`, `supabase`, `tests` under "+12 more".

→ **SM19.**

### 2. Connections exist only for the chains the adapters prove, and the three projects use none of them

What each project needs, against what the adapters cover
([support matrix](MAP_SUPPORT_MATRIX.md)):

- **paloma-data** is a Typer CLI (`paloma_data.cli:app`) with a plain
  `Settings` class and psycopg, 119 internal `from paloma_data…` imports
  across 34 modules, a Dockerfile with no Compose file, six Supabase edge
  functions (Deno; `jsr:`/`npm:` imports) and 48 SQL migrations, GitHub
  workflows and Cloud Run scripts.
  - The Python adapter covers FastAPI registration, pydantic-settings and
    SQLAlchemy only. There is **no Python imports lens**: the dependency lens
    is the web adapter alone (`web_imports`). The legacy `python_index`
    resolver (static imports to exact in-repository modules, nearest package
    boundary, Hatch/setuptools roots) already exists and is what the web lens
    pattern reused for JavaScript. → **SM22.**
  - A **Dockerfile without Compose produces no context** (the Dockerfile
    reader runs under Compose services), so the image, its stages and the
    `ENTRYPOINT` are not entities. **Supabase** (functions, migrations, the
    Postgres they imply) has no adapter. → **SM25.**
- **pixel-pane** is one Xcode application target. Its project uses Xcode's
  synchronized folders (`objectVersion = 77`), which the Xcode adapter handles:
  the target owns `PixelPane/PixelPane` and the 16 folders under it are
  grouped. But inside one Swift module there are no `import` statements between
  folders, so the deferred file-level import lens (SM15.2) would add nothing
  here. What carries the structure is **type references between folders**
  (AgentRuntime uses AgentKernel's types, Panel uses Actions'…). The legacy
  `swift_index` already computes exactly that, conservatively ("explicit
  nominal type annotations, inheritance and extensions resolved to a unique
  visible top-level declaration within a statically observed target"), and
  the new map doesn't use it. The four remote SwiftPM packages (TelemetryDeck,
  Sentry, SwiftTerm, Sparkle) aren't shown either; the Xcode adapter draws
  local package products only. → **SM23.**
  - The ⓘ popover's **Swift compiler evidence** control attaches an export to
    the legacy `project.graph`, whose edges no view draws any more (the
    `GraphInspector` area and dependency cases are unreachable). The control
    currently changes nothing visible. → **SM23** decides: feed it into the
    map or remove it.
  - pixel-pane tracks three symbolic links (a vendored framework), so
    Workspace Cleanup refuses every workspace of this project (the R1 rule).
    Known limit; noted for the user.
- **tigermonkey** is a static site (`index.html` → `game.js` → `src/client`,
  ES modules) plus a Cloudflare Worker (`wrangler.jsonc`: `main:
  worker/index.js`, a `GameRoom` Durable Object, `ALLOWED_ORIGINS`).
  - The npm package is `private: true` with no `bin`, `main` or framework
    dependency, so the kind rule says **Library**; it is an application.
  - **Nine dynamic imports with literal targets** (`await
    import("./golf-ui.js?v=…")`, the lazy-loaded games) are unsupported by
    design, so `src/client`'s own structure is mostly unconnected.
  - **`wrangler.jsonc` isn't read**, so there is no Worker application, no
    Durable Object, and nothing says `worker/` is deployed.
  - The client reaches the Worker through a `<meta name="multiplayer-api">`
    tag and `location.hostname`, which is not a literal address; a `calls`
    arrow would need the meta tag's value in `index.html` plus the
    `new URL(\`${apiBase}/api/rooms/…\`)` construction. Possible but a
    separate chain. → **SM24.**

### 3. "Partial map" on Atlas comes from one vendored file, and the message blames the repository

Atlas tracks 14.6 MiB, under the 25 MiB budget. Exactly one file the map
"uses" is unread: `Atlas/Resources/elk/elk.bundled.js`, 1.54 MiB, over the
1 MiB per-file cap. It is a vendored, minified bundle that no lens could use.
Because it counts as a JavaScript source, the structure coverage gets the
`analysis_budget` note and the status line says "Partial map: this repository
is over the map's size limit, so some files weren't read", which is false in
every detail a user can check. The same will happen to any repository that
vendors a minified bundle. → **SM21** (wording, and vendored/minified/generated
files don't count), **SM27** (the limits themselves).

### 4. Atlas's own `launches` arrow has disappeared

SM15.1 drew `atlas → atlas-runtime` from the chain in `AtlasStore`. The
launch code has since moved into a `Task` closure where the looked-up URL is
bound to `bundled`, assigned through a tuple into a deferred `let executable`
in an `if/else`, and passed to `RuntimeClient(executable:)` inside a `while`
loop. The adapter's chain requires the constant itself to reach the
initializer "later in the same statement list", so it now notes
`launch_unresolved` ("looked up, but no launch of it is followed") and Atlas's
Interactions lens is empty. The pinned oracle still passes because it pins an
older commit. → **SM26.**

### 5. Do we need both lenses?

Counts from the real corpus fixtures and this review (interactions /
dependencies): fastapi-compose 12 / 51, fastapi-default 12 / 5, Online
Boutique 36 / 0, Atlas 0 / 6 (was 1 / 5), tigermonkey 0 / 6, paloma-data and
pixel-pane 0 / 0. Each lens is empty for some real repository, and the default
(Interactions) is empty for every one of the user's projects. So the user's
first impression is "no arrows" even when there are arrows one click away.

The two families answer different questions (how running systems talk, versus
what code depends on what), and in dense repositories they are better apart:
excalidraw has 290 imports alone. Removing Interactions would also drop the
Compose, Traefik, FastAPI, Kubernetes and gRPC work, which is the map's most
distinctive content. The recommendation is one view with both drawn and the
lens as a filter (details in SM20), not dropping either.

### 6. The size limits

Today: 50,000 files (16 MiB listing), 1 MiB per file, 25 MiB of text in all,
16 MiB per hashed file, 120 s per run, 48 MiB per publication. The reading
order is declarations, then sources, then everything else, each in path
order. The measured costs that set them (SM17): cal.com reads its 25 MiB in
1.3 s and peaks at 78 MiB; Kubernetes, 31,435 files, 5.4 s and 111 MiB; the
worker is single-threaded. None of these is near a hard wall on an Apple
Silicon Mac, so the caps can be raised by measurement rather than removed:
removing them entirely would let one repository take minutes and hundreds of
MiB, and the web resolver's own 2-million-operation budget would then be the
limit anyway. The cheap wins come first: don't count files no lens can use
(SM21), then raise what measurement supports and let a project opt into
reading everything (SM27).

## Tickets

These follow the plan's format and join it as Stage 8. The pending user
acceptance of the map (Checkpoint C) and the release items are unchanged;
these are the next implementation work after them, or alongside, at the
user's choice. Implementation and fresh review tags: the plan's **Claude Opus
5.5 / high**. Session for this review: Fable 5.1 / xhigh, documentation only.

#### SM19 — A lone system opens on its inside, and previews rank by meaning

**Result:** a single-package repository looks like what it is from the first
view. **Depends on:** nothing.

**Work.**
- When the overview scope has exactly one system card and it has two or more
  children, the initial view is that system's focus scene (breadcrumbs show
  it; Back returns to the one-card overview). Applies to the whole-repository
  view and to a single default context.
- Preview rank: after declared targets and boundary children, rank source
  groups and components before build steps, and within groups by their number
  of source files (descending), with dot-folders, `assets`, `docs` and
  `Project files` last. Hidden children keep canonical order.
- The inspector's "contains" list follows the same order.

**Pass.** tigermonkey opens on its seven folders with six arrows in the
Dependencies filter; paloma-data on `src/paloma_data` and its sibling folders
with `src/paloma_data`, `supabase/…`, `tests` previewed first; Atlas and the
FastAPI template are unchanged. Projection fixtures and the Core map tests
updated; determinism checks pass.

#### SM20 — One connections view: both families drawn, the lens as a filter with counts

**Result:** the first view shows every connection the map has, and the
control says how many of each kind there are. **Depends on:** nothing
(SM19 first is cheaper to test together).

**Work.**
- The segmented control becomes **All · Interactions (n) · Dependencies
  (n)**, default All; counts are for the current view. Zero-count segments
  stay enabled and show "No interactions mapped in this view" in the status
  line when chosen.
- Edge styling keeps dashed for configuration and solid for code-proven
  interactions, and adds a lighter, thinner style for `imports`/`references`
  so the two families read apart in the same view. Labels stay as they are.
- The outline, Find and the inspector keep the family name.
- Layout: All means both edge sets in one ELK scene; check the FastAPI
  template (12 + 51) and excalidraw (290 imports) still lay out within the
  helper's deadline and remain readable; if not, All falls back to the lens
  with more edges and says so.

**Pass.** The default view of each corpus repository shows its connections;
counts match the records; the user's 30-second comprehension check on the
FastAPI template and one personal project.

#### SM21 — Partial-map wording, and files no lens can use don't make a map partial

**Result:** "Partial map" appears only when a readable source, manifest or
YAML file that an adapter would use was left unread, and the status says
which. **Depends on:** nothing.

**Work.**
- `content_is_mapped` excludes minified and vendored sources: names ending in
  `.min.js`, `.min.css`, `.bundled.js`, `.bundle.js`; paths under a `vendor/`,
  `third_party/`, `node_modules/` folder or a Git attribute
  `linguist-vendored` or `linguist-generated` (read from the repository's
  `.gitattributes`, repository-local like its ignore rules); files whose
  average line length exceeds 1,000 bytes. They are counted under the
  "other files" note.
- The status line distinguishes the cases: "Partial map: 1 file over 1 MiB
  wasn't read (Atlas/Resources/elk/elk.bundled.js)" versus "Partial map: 1,565
  files weren't read because this repository has more than 25 MiB of text".
  Coverage lists up to 16 unread mapped paths.
- The web adapter's `javascript_file_budget` note names the file.

**Pass.** Atlas maps as complete; a synthetic repository with a vendored
bundle, a `linguist-generated` file and an over-budget set shows the three
distinct messages; cal.com's figures are unchanged except for naming.

#### SM22 — Python imports lens

**Result:** `imports` relations between the owners of Python files, from the
existing `python_index` resolution, the way `web_imports` reuses `js_index`.
**Depends on:** nothing. Rust and Go (`rust_index`, `go_index`) are the same
pattern and can follow in the same ticket or the next; the user's October 13
decision deferred Rust/Swift *file-level* lenses for v1, so they wait for the
user's word.

**Work.** Run `python_index` in an architecture mode (deterministic budgets,
no wall-clock), map each resolved import to file owners by the publication's
ownership rule, one relation per owner pair with up to 16 proofs and the full
count; unresolved and conditional imports are notes. Oracle first: paloma-data
is private, so a synthetic fixture modelled on it (a `src/` package with a
Typer CLI, `adapters/` and sibling modules, tests importing the package), plus
the FastAPI template's backend (`app/api/…` → `app/core`, `app/models`).

**Pass.** The synthetic oracle's facts; the FastAPI template's backend focus
scene gains its internal imports without changing its registrations; Rust 1
new unit suite; determinism matrix; no new `.env` or secret text in proofs.

#### SM23 — Swift references inside a module, remote packages, and the compiler-evidence control

**Result:** a one-module Swift app shows how its folders depend on each other,
and which outside packages it uses. **Depends on:** nothing.

**Work.**
- A `swift_references` adapter (dependency lens, `references` family between
  source groups of the same target) from the existing `swift_index`
  resolution: unique explicit type references only, membership from the Xcode
  or SwiftPM target (synchronized folders included). Proofs cite the reference
  and the declaration.
- Remote SwiftPM packages (`XCRemoteSwiftPackageReference`,
  `.package(url:)`) become `external_endpoint`-style dependency entities with
  `references` from the targets that link their products; version requirements
  in the details.
- The compiler-evidence control: either its export also feeds this adapter
  (replacing syntax proofs with compiler ones where present, labelled
  "imported evidence"), or it is removed from the ⓘ popover and documented as
  retired. Decide at ticket start; removing is acceptable for v1.

**Pass.** A synthetic Xcode fixture with synchronized folders and cross-folder
type use; pixel-pane-shaped structure yields folder-to-folder references with
no false claim (ambiguous and shadowed names withheld, as `swift_index`
already does); Atlas's SwiftPM packages unchanged.

#### SM24 — Web lens depth for small apps: literal dynamic imports, HTML entries, and Cloudflare Workers

**Result:** a vanilla ES-module site with a Worker maps as an application with
its lazy-loaded modules connected and its Worker declared. **Depends on:**
nothing.

**Work.**
- `web_imports`: `import("./literal.js?query")` with a literal specifier is
  an import (same resolution as static imports); templated specifiers stay
  unsupported with the existing note.
- An HTML document that loads module scripts is a `component` ("web page")
  owned by its package, with `imports` to the scripts' owners; the package is
  an **application** when it has an HTML entry or a Worker.
- A `cloudflare` adapter: `wrangler.json`/`.jsonc`/`.toml` is a context; the
  Worker is an application owning `main`'s folder; Durable Object classes are
  components; `vars` names (not values) and `routes`/`workers_dev` are details.
  A `calls` arrow from the client is drawn only when the API base is a literal
  reachable in source (the `<meta name>` indirection in tigermonkey is noted,
  not guessed).

**Pass.** A synthetic fixture with the tigermonkey shape (ES modules, nine
literal dynamic imports, `wrangler.jsonc` with a Durable Object, `node --test`
tests); the package is an application with a Worker card, the lazy modules
are connected, and the meta-tag API base produces a note.

#### SM25 — Standalone Dockerfiles and Supabase

**Result:** a service repository without Compose still shows its image, and a
Supabase project shows its functions and database. **Depends on:** nothing.

**Work.**
- A Dockerfile with no Compose service forms a `dockerfile` context: the
  image is an application (named after the folder, or the `LABEL
  org.opencontainers.image.title`), its stages are components, `COPY` sources
  own paths, `ENTRYPOINT`/`CMD` are details, and the image `serves` the
  package whose files it copies (`COPY src ./src` → the Python package).
- A `supabase` adapter: `supabase/functions/<name>/index.ts` are components of
  a "Supabase" platform application; `supabase/migrations/*.sql` declare a
  `datastore` (Postgres) with the table names from `create table` statements
  as details; functions that import `npm:postgres` or `@supabase/supabase-js`
  get `reads`/`writes` to the datastore only when the statement is literal
  (otherwise a note); `supabase/config.toml` when present names the project.
- GitHub Actions and Cloud Run are **not** in this ticket (noted as not
  mapped in the support matrix).

**Pass.** Synthetic fixtures for both; paloma-data-shaped structure shows the
image serving the Python package and six functions beside a Postgres
datastore; the FastAPI template's Compose-driven Dockerfiles are unchanged.

#### SM26 — The launch chain follows a deferred `let` and tuple assignment

**Result:** Atlas's own `atlas → atlas-runtime` arrow is back, and the oracle
pins the current shape. **Depends on:** nothing.

**Work.** Extend the `process_launch` chain: the looked-up constant may be
assigned, once, to another immutable local declared earlier in the enclosing
function (including through a tuple pattern in every branch of an `if/else`),
and the initializer call may sit inside a loop or closure within that function
as long as the local is never rebound. Everything else keeps the current
refusal and note. Add the current `AtlasStore` shape to the `atlas` oracle
case at a new pinned commit, and keep the old one.

**Pass.** Atlas's full map draws the launch again; the SM15.1 negatives (two
lookups, rebinding, typealias forms, membership exclusions) still refuse;
timing on the hostile fixtures within the existing bounds.

#### SM27 — Raise the size limits by measurement, with a per-project override

**Result:** typical large repositories map completely, and a project can opt
into reading everything with the cost shown. **Depends on:** SM21.

**Work.**
- Measure on cal.com, Kubernetes and a 100k-file repository: time and peak
  memory at 1/4/8 MiB per file and 25/64/128/256 MiB in all, and at 50k/100k/
  250k files with the listing streamed instead of held (the 16 MiB listing
  limit goes with it). Pick defaults that keep the full map under about 10 s
  and 512 MiB on the documented host; the worker deadline scales with the
  chosen budget.
- Map coverage gains "Read everything for this project", a per-project
  setting stored with the project, which lifts the text budget to the measured
  ceiling and shows the last run's time and memory. The 120 s deadline and
  the publication limits remain the backstop; a run over them fails as today.
- The guide and support matrix state the new figures.

**Pass.** The measured table in the support matrix; the determinism matrix at
the new defaults; the app's "Partial map" states still correct at every
budget; the override survives restart and removal/re-add.

## Not in these tickets

- GitHub Actions, Cloud Run and other CI/deploy scripts as map content.
- Python HTTP-client calls (`requests`, `httpx`): deferred earlier, unchanged.
- External npm and crates.io dependencies as entities: too many to draw;
  remote SwiftPM packages are the exception because they are few and named
  in the project.
- Removing either lens: see finding 5.
