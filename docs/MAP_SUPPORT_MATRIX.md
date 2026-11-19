# Systems map — support matrix and measured limits (SM17)

What the v1 systems map reads, what it leaves out, and how it behaves on large
repositories. Measured October 14, 2026 on an Apple M5 Pro (64 GiB, macOS
27.0.1), with the release runtime and the SM17 repairs (report
`build/SM17/measure3`). The user-owned checks at the end are **pending**.

## What the map understands

Every repository gets the **structure** map: folders grouped into source groups,
the packages its manifests declare, and the files each system owns. Folders
under the repository that no system holds are cards of their own, and the
repository's card holds the root's files and peripheral folders (AM2), so every
file has a card on the whole-repository overview. Anything
in the table below is drawn on top of that, only when the chain of evidence is
complete. Anything else is listed under Map coverage (ⓘ) with a reason, never
guessed.

| Stack | Mapped | Not mapped in v1 |
| --- | --- | --- |
| Docker Compose | Contexts per file and profile, services with catalog technology, published ports, configured endpoints on shared networks, `depends_on` ordering | Values from `.env` or `env_file` (names only); services across contexts |
| Dockerfile, Traefik | Build stages, `COPY --from` packaging, Traefik routes from Docker labels, standalone Dockerfiles as images that package the code they copy (SM25) | What `RUN` steps produce; Dockerfiles in hidden folders (dev environments); copied paths outside the Dockerfile's folder; a `Dockerfile.<x>` whose `<x>` is a source or text extension (`dockerfile.rs`, `Dockerfile.md`) is never read as one |
| Supabase | Edge functions, the Postgres database the migrations declare (its tables), functions' literal reads and writes through proven postgres.js and supabase-js clients (SM25) | Computed tables, clients on other URLs, `rpc` and `unsafe`, GitHub Actions and Cloud Run scripts |
| Python / FastAPI | Router registration with literal prefixes, serving through the image, settings bound to services, module-level imports between folders (the dependency lens, SM22). On the whole map (MS3) also, as likely: a script importing a module beside it in a folder that isn't a package, imports inside functions, conditions or `try` blocks, and imports of files that change `sys.path` | HTTP client calls (`requests`, `httpx`): after release. Imports inside functions or conditions, dynamic imports, imports through a package whose `__init__.py` has such imports, projects packaged with `setup.py`, Poetry or another non-Hatch, non-setuptools backend |
| TypeScript / JavaScript | npm workspaces, Next.js routes, Express and Fastify registration, generated OpenAPI client calls, the import (dependency) lens with literal dynamic imports and web pages, Cloudflare Workers and their Durable Objects (SM24). On the whole map (MS4) also, as likely: imports of a workspace member found by its package name (any declared range, subpaths, `exports` conditions and `*` patterns, `main`/`types`/`index`), and imports under a `tsconfig` that extends a workspace package's configuration | Dynamic imports with computed targets, most CommonJS forms, bare package imports across projects, calls to Workers (deferred) |
| Swift / Rust | SwiftPM, Xcode targets (owning their synchronized folders and, for apps and libraries, the folders only their Sources phase compiles from, AM3) and Cargo packages with their references, remote Swift packages and the targets that use them, type references between the folders of one Swift module (SM23), the app's launch of a bundled binary. On the whole map (MS1): Swift file-to-file references, exact where the rules above prove them, likely (drawn lighter) for calls and member accesses of a type (`Foo()`, `Foo.bar`), references inside type bodies, files with conditional compilation, macros or unknown attributes, files of no known target (their top folder is their module) and public types of a local module the file imports. Rust file-to-file links on the whole map (MS2): a crate's module tree from its roots (`lib`, `main`, `bin`, `tests`, `examples`, `benches`, `build.rs`, `[lib]`/`[[bin]]` paths) through any manifest, `mod` declarations (exact when plain; `#[path]` and `cfg` likely), expanded `use` trees and `crate::`/`super::`/`self::`/local module paths, and other local crates by their library name (likely) | On the systems map, file-level links between modules or crates: package-level only. Anywhere, a name declared in several places (counted, never chosen), types from the SDK or outside packages, nested types |
| Go / Kubernetes | Skaffold, the literal Kustomize `resources` subset, raw manifests, workloads, ingress, endpoints through Service selectors, gRPC calls through the helper chain. On the whole map (MS5): Go package imports also where the strict reading withholds the module, as likely: requirements of any version form, `godebug`, `retract`, `tool`, `ignore` and `exclude` lines, a `go.work` holding such lines, and modules a local `replace` names; `vendor/` is never read or counted | Helm templates, Kustomize patches, overlays and components, Skaffold profiles, gRPC servers in other languages |
| Java, Kotlin | On the whole map (N7, N8 for Kotlin, one index for both so each imports the other's declarations; Kotlin's top-level functions and properties count, and a bare call of one is a name): file-to-file links from `package` and `import` statements against the repository's declared top-level types, exact when one file declares the imported type (nested types and static imports by their class), likely for wildcard imports (to the files declaring a type the file names), the file's own package's types it names, and a type several modules declare resolved to the nearest; symbols for classes, interfaces, enums, records, methods, constructors, fields and enum constants. On the systems map (N7b): Gradle modules (literal `include`s) and Maven modules as applications or libraries owning their folders, and their dependencies on each other as references (test-only ones marked) | Computed Gradle includes, Maven profiles and `<parent>` inheritance, composite builds as such (an `includeBuild`'s own settings are read as a build of their own); a name several files declare with none nearest (counted, never chosen); types from the JDK or libraries |
| Anything else | Structure only | — |

## Limits

| Limit | Value | Beyond it |
| --- | --- | --- |
| Files listed | 250,000. The app always uses the larger `everything` profile (since October 14); the runtime's 50,000-file default applies only to older callers. Listings are streamed, so their length is no limit. | Past 250,000 (P0.12), the map holds 250,000 files: build and deployment files first, then source code, then the rest by path, and says "Partial map: N of the repository's M files aren't on the map". Past 1,000,000, no map is built: the app says the repository is too large to map, and an earlier map stays shown (job reason `too_many_files`). |
| Folder groups | 16,384 source folders (and 8 MiB of their names); 128 folders deep; 25,000 groups. | Folder groups stop at the deepest level that fits, and the map says so ("Folder groups stop N folders deep"); files in deeper folders are in the enclosing folder's group (P0.12). |
| Text read | 8 MiB per file and 512 MiB in all (the runtime default for older callers is 1 MiB and 256 MiB). Build and deployment files first, then source code, then everything else (minified, vendored and generated code last), each in path order. | Unread files are counted. When any is the project's own source, build or deployment file or YAML, the status line says **"Partial map"** and why: "1 file over 8 MiB wasn't read (path)" or "N files weren't read because the analysis reads at most 512 MiB in all". Coverage names up to 16 of them. Images, fonts, data, lockfiles, and minified, vendored or generated code (by name, folder, `linguist-vendored`/`linguist-generated` or line length) are only counted, under Map coverage (ⓘ). |
| Files hashed | 16 MiB per file | Identified by size only, with a note. |
| Analysis time | 120 s per run, for both settings | The run fails, and the previous map stays. |
| Layout | 5 s per view, 15 s at 500 nodes or more | Atlas's built-in layout is used, and labelled "Basic layout" for the session when the scene caused it (a deadline, a layout error); when the helper failed (missing, stopped, broken protocol) ELK is tried again 10 s later, or at once after any view laid out with it (P0.16). Fallbacks are logged at most once a minute. |
| Web import resolution | 2 million operations per run | Further references are omitted, with a note. |

There is no persistent extraction cache in v1. Every run reads from scratch,
and warm runs take as long as cold ones (well within the targets below).

## Measured

Measured at SM17, under the earlier 25 MiB text limit; "Size limits" below
has the current limits' figures. Worker times are the time until each map
tier is published; peak memory is the worker's maximum resident size. Cold
and warm runs agree within 5%.

| Repository | Files | Read | Not read (of which the map uses) | Structure | Full map | Peak memory | Systems / connections |
| --- | --- | --- | --- | --- | --- | --- | --- |
| full-stack-fastapi-template | 252 | 248 | 0 | 0.13 s | 0.18 s | 20 MiB | 105 / 169 |
| node-express-realworld | 67 | 67 | 0 | 0.11 s | 0.12 s | 14 MiB | 22 / 39 |
| excalidraw | 1,315 | 1,241 | 74 (0: fonts and test snapshots) | 0.30 s | 0.83 s | 64 MiB | 175 / 425 |
| taxonomy | 188 | 188 | 0 | 0.20 s | 0.23 s | 19 MiB | 50 / 141 |
| ripgrep | 237 | 236 | 0 | 0.20 s | 0.20 s | 15 MiB | 37 / 43 |
| Online Boutique | 364 | 362 | 2 (0: screenshots) | 0.16 s | 0.21 s | 25 MiB | 61 / 73 |
| Atlas | 382 | 382 | 0 | 0.14 s | 0.41 s | 31 MiB | 46 / 44 |
| cal.com (large monorepo) | 7,702 | 4,161 | 3,534 (1,565) | 1.33 s | 2.73 s | 78 MiB | 1,392 / 1,748 |
| Kubernetes (generated-heavy) | 31,435 | 1,717 | 29,713 (23,073) | 5.32 s | 5.40 s | 111 MiB | 2,401 / 2,400 |

Files that are neither read nor listed as unread (for example fastapi's 4)
are symbolic links, which are never followed. Times are warm runs; cold runs
are within 30%. Only cal.com and Kubernetes are marked "Partial map".

Against the plan's targets:

| Target | Result |
| --- | --- |
| Structure in about 1 s at 2,500 files / 25 MiB | 0.30 s (excalidraw, at the 25 MiB cap); 1.33 s at 7,702 files |
| Supported view in about 5 s | 0.12–2.73 s; Kubernetes 5.4 s at 12 times the reference size |
| Under 50 ms p95 added control latency during analysis | `project.architecture.read` p95 0.02–0.03 ms during analysis, 0.03 ms idle; worst single call 0.25 ms |
| Worker memory starting at 256 MiB | At most 111 MiB |

**Layout**, through the helper signed as the app embeds it (JIT on):
- Every overview of the nine repositories lays out in ELK with no fallback.
- The slowest are cal.com's two Dependencies overviews: 128 nodes / 283 edges
  in 0.49 s, and 118 / 278 in 0.46 s.
- Every other scene measured takes under 0.1 s. Focus scenes were sampled at
  24 per publication.
- Starting the helper adds about 0.28 s to the first view.
- Without the `allow-jit` entitlement the same cal.com scene takes 7.3 s and
  falls back to native. The shipped helper must keep it.

**Reading a publication in the app** (decode and index): 2–85 ms. Kubernetes is
the slowest at 85 ms.

Reproduce with `scripts/measure_architecture.py` (it signs a copy of the helper
the way `build-layout-helper.sh` does).

### Size limits (SM27)

**October 14 header simplification:** the app now always uses the measured
`everything` profile (250,000 files, 8 MiB per file, 512 MiB total text). The
profile names and default/opt-in descriptions below describe the historical
SM27 measurements, not a current user setting. Parsing limits remain
analyzer-specific.

Measured with `scripts/measure_limits.py`: the release worker, cold, on this Mac
(Apple Silicon, macOS 27.0.1), one run per setting. Other builds were running
during part of the runs, so treat the times as upper figures.
- **Repositories:** cal.com (7,702 files), Kubernetes (31,435), a shallow Linux
  kernel (96,080).
- **Synthetic** (`scripts/architecture_scale_fixture.py`):
  - 50,000 files with about 277 MiB of source text;
  - 50,000, 100,000 and 250,000 small files.
- **Reports:** `build/SM27/grid`, `build/SM27/scaling` and `build/SM27/chosen`.

| Setting | Repository | Files | Text read | Mapped files unread | Full map | Peak memory |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 25 MiB (v1, before) | cal.com | 7,702 | 25 MiB | 1,429 | 4.2 s | 80 MiB |
| 25 MiB (v1, before) | Kubernetes | 31,435 | 25 MiB | 16,390 | 10.1 s | 116 MiB |
| **Default: 1 MiB per file, 256 MiB** | cal.com | 7,702 | 104 MiB | 0 | 3.4–5.3 s | 170 MiB |
| **Default** | Kubernetes | 31,435 | 234 MiB | 1 (over 1 MiB) | 7.2–11.2 s | 358 MiB |
| **Default** | 50,000 files, 277 MiB of text | 50,000 | 256 MiB | 3,709 | 14.7 s | 383 MiB |
| **Default** | 50,000 small files | 50,000 | 5 MiB | 0 | 6.9 s | 149 MiB |
| **Read everything: 8 MiB per file, 512 MiB** | Kubernetes | 31,435 | 264 MiB | 0 | 8.4 s | 391 MiB |
| **Read everything** | 50,000 files, 277 MiB of text | 50,000 | 277 MiB | 0 | 12.8 s | 410 MiB |
| **Read everything** | Linux | 96,080 | 512 MiB | 38 | 17.2 s | 807 MiB |
| **Read everything** | 100,000 small files | 100,000 | 11 MiB | 0 | 13.4 s | 279 MiB |
| **Read everything** | 250,000 small files | 250,000 | 27 MiB | 0 | 51 s | 749 MiB |

- **Time:** it grows with the number of files (every file is listed and
  hashed) more than with the text read. Linux takes 15–17 s at every budget.
- **Memory:** it grows with the text read, about 1.1 bytes per byte, on top
  of about 3 KiB per file.
- **The default:** it reads cal.com completely. Kubernetes is complete
  except one test file over 1 MiB ("Partial map" names it; Read everything
  reads it). Both stay within the plan's 512 MiB, and cal.com within its 10 s.
  Kubernetes takes 7–11 s depending on load. The synthetic case at both caps
  (50,000 files and 256 MiB) is the slowest default, at about 15 s.
- **Read everything:** it is opt-in, and Map coverage shows each map's time
  and memory. It stays within the 120 s deadline at its own caps.

**MD1 (November 2):** almost all of a large repository's time went to the
inventory opening every folder on a file's path again for each file, three
times, then reading the files one at a time. The inventory now keeps the
folders it opened for neighbouring paths (each folder still opened from its
parent without following links, and again for the re-check; at most 16 per
pass and thread, so a repository of any depth stays within the 256 open
files an app opened from the Finder gets) and reads files on up to four
threads. Publications are byte-identical on 24 repositories.
Full map, cold, the `everything` profile, on this Mac: 250,000 small files
53 s → 14 s (structure tier 50 s → 11 s), Linux 21.6 s → 3.8 s, Kubernetes
8.8 s → 1.5 s, cal.com 4.0 s → 2.3 s. Threads on 250,000 files: 1, 20 s; 2,
14 s; 4, 11 s; 8, 9.5 s (structure tier). Logs: `build/MapDeadline/`.

## Drawn homes (AM1)

An agent's token stands on the card drawn for the file it last touched: the
file's owner, or the owner's nearest drawn ancestor. A file with no drawn home
parks its token beside the project. `scripts/measure_map_coverage.py` counts,
for each repository in `scripts/map_corpus.json` at its pinned commit, the
share of its files (`git ls-files`, gitlinks excluded) with a drawn home on the
whole-repository overview and on the scene the app opens on, by the rule the
app uses (`ArchitectureDrawnHomes`). Baseline before sprint AM changed the map,
measured October 16, 2026 at `932db41` with the release runtime and the
`everything` profile (report `build/AM1/baseline`):

| Repository | Stacks | Files | Overview cards | Loose folders | Drawn on overview | Opening scene | Largest homeless folders |
| --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| atlas | swift-xcode-classic, swiftpm, rust | 654 | 9 | 7 | 79.0% | overview: 79.0% | scripts/ 78, Atlas/ 35, docs/ 15 |
| atlas-snapshot | swift-xcode-classic, swiftpm, rust | 382 | 8 | 7 | 61.3% | overview: 61.3% | docs/ 69, scripts/ 47, Atlas/ 24 |
| eShopOnWeb | dotnet | 459 | 3 | 15 | 0.0% | overview: 0.0% | src/ 378, tests/ 50, (root files) 15 |
| excalidraw | typescript, npm-workspaces | 1,315 | 12 | 8 | 92.4% | overview: 92.4% | (root files) 27, public/ 26, scripts/ 20 |
| full-stack-fastapi-template | python, typescript, compose | 252 | 13 | 8 | 74.2% | overview: 74.2% | (root files) 21, .github/ 19, img/ 9 |
| laravel | php | 66 | 1 | 11 | 1.5% | inside laravel: 100.0% | (root files) 14, storage/ 11, config/ 10 |
| microservices-demo | go, python, csharp, java, node, kubernetes | 364 | 26 | 21 | 6.0% | overview: 6.0% | src/ 166, kustomize/ 71, .github/ 32 |
| node-express-realworld-example-app | typescript, node | 67 | 2 | 0 | 100.0% | overview: 100.0% | — |
| ripgrep | rust | 237 | 12 | 0 | 100.0% | overview: 100.0% | — |
| spring-petclinic | java, maven | 132 | 2 | 9 | 0.0% | overview: 0.0% | src/ 107, (root files) 14, .github/ 4 |
| taxonomy | typescript, nextjs | 188 | 1 | 0 | 100.0% | inside taxonomy: 100.0% | — |
| calcom | typescript, npm-workspaces | 7,702 | 128 | 20 | 92.5% | overview: 92.5% | .yarn/ 240, agents/ 104, .github/ 66 |
| kubernetes | go | 31,435 | 12 | 17 | 0.0% | overview: 0.0% | staging/ 16,839, vendor/ 5,211, test/ 3,945 |
| wikipedia-ios | swift-xcode-classic | 4,610 | 17 | 20 | 22.6% | overview: 22.6% | Wikipedia/ 2,655, WikipediaUnitTests/ 313, WMF Framework/ 309 |
| firefox-ios | swift-xcode-classic, swiftpm | 13,876 | 52 | 0 | 99.3% | overview: 99.3% | firefox-ios/ 97 |
| ios-oss | swift-xcode-classic | 5,410 | 43 | 12 | 83.8% | overview: 83.8% | Kickstarter-iOS/ 480, LibraryTests/ 238, graphql/ 100 |
| wagtail | python, django | 5,243 | 4 | 0 | 100.0% | overview: 100.0% | — |
| zulip | python, django, node | 9,019 | 6 | 0 | 100.0% | overview: 100.0% | — |
| youtube-dl | python, setup.py | 981 | 1 | 7 | 100.0% | inside youtube-dl: 100.0% | — |
| immich | typescript, dart, compose | 3,518 | 53 | 13 | 59.2% | overview: 59.2% | mobile/ 1,227, i18n/ 89, deployment/ 20 |
| nest | typescript, npm-workspaces | 2,584 | 71 | 0 | 100.0% | overview: 100.0% | — |
| nowinandroid | kotlin, gradle | 715 | 1 | 47 | 100.0% | inside nowinandroid: 100.0% | — |
| redis | c, make | 1,938 | 1 | 11 | 0.1% | inside redis: 100.0% | deps/ 770, src/ 702, tests/ 305 |
| flutter-samples | dart, flutter | 2,944 | 41 | 32 | 1.6% | overview: 1.6% | add_to_app/ 483, compass_app/ 325, desktop_photo_search/ 202 |
| terraform-aws-vpc | terraform | 111 | 1 | 6 | 100.0% | inside terraform-aws-vpc: 100.0% | — |

What the baseline shows:
- **Loose folders.** On an overview with at least one system, folders
  directly under the repository (and the root's own files) are not cards, so
  every file in them is homeless: Atlas's `scripts/`, `Atlas/` and `docs/`,
  eShopOnWeb's `src/` (its .NET projects aren't read), Kubernetes' `staging/`
  and `pkg/`. A repository whose only card is the repository itself draws
  everything (youtube-dl, nowinandroid, terraform-aws-vpc).
- **Classic Xcode targets.** A target that lists its files through PBXGroups
  owns no folders, so its code is homeless (Atlas's `Atlas/`, wikipedia-ios'
  `Wikipedia/`, ios-oss' `Kickstarter-iOS/`).
- **The opening scene** rescues single-system repositories (laravel, redis)
  by opening inside the repository, but not richer overviews.
- No file in the corpus is owned by the repository itself: the structure map
  gives every file a folder (root files go to "Project files").

**After sprint AM** (AM2: loose folders are cards and the repository's card
holds the rest; AM3: classic Xcode targets own the folders only they compile
from), measured on October 16, 2026 at `eed763e` from fresh analyses
(report `build/AM6/corpus`, `--gate 100` exit 0). Every repository reads 100%
on the whole-repository overview:

| Repository | Drawn on overview (before → after) | Overview cards | Opening scene | Files on system / folder / repository cards |
| --- | --- | --- | --- | --- |
| atlas | 79.0% → 100.0% | 9 → 11 | overview | 552 / 78 / 24 |
| atlas-snapshot | 61.3% → 100.0% | 8 → 10 | overview | 258 / 47 / 77 |
| eShopOnWeb | 0.0% → 100.0% | 3 → 15 | overview | 0 / 436 / 23 |
| excalidraw | 92.4% → 100.0% | 12 → 17 | overview | 1,215 / 54 / 46 |
| full-stack-fastapi-template | 74.2% → 100.0% | 13 → 17 | overview | 187 / 15 / 50 |
| laravel | 1.5% → 100.0% | 1 → 11 | overview | 1 / 45 / 20 |
| microservices-demo | 6.0% → 100.0% | 26 → 44 | overview | 22 / 281 / 61 |
| node-express-realworld-example-app | 100.0% → 100.0% | 2 → 2 | overview | 67 / 0 / 0 |
| ripgrep | 100.0% → 100.0% | 12 → 12 | overview | 237 / 0 / 0 |
| spring-petclinic | 0.0% → 100.0% | 2 → 8 | overview | 0 / 111 / 21 |
| taxonomy | 100.0% → 100.0% | 1 → 1 | inside taxonomy | 188 / 0 / 0 |
| calcom | 92.5% → 100.0% | 128 → 137 | overview | 7,123 / 168 / 411 |
| kubernetes | 0.0% → 100.0% | 12 → 27 | overview | 12 / 31,393 / 30 |
| wikipedia-ios | 22.6% → 100.0% | 17 → 30 | overview | 1,117 / 3,406 / 87 |
| firefox-ios | 99.3% → 100.0% | 52 → 53 | overview | 13,779 / 0 / 97 |
| ios-oss | 83.8% → 100.0% | 43 → 49 | overview | 5,014 / 360 / 36 |
| wagtail | 100.0% → 100.0% | 4 → 4 | overview | 5,243 / 0 / 0 |
| zulip | 100.0% → 100.0% | 6 → 6 | overview | 9,019 / 0 / 0 |
| youtube-dl | 100.0% → 100.0% | 1 → 5 | overview | 0 / 949 / 32 |
| immich | 59.2% → 100.0% | 53 → 64 | overview | 2,086 / 1,404 / 28 |
| nest | 100.0% → 100.0% | 71 → 71 | overview | 2,584 / 0 / 0 |
| nowinandroid | 100.0% → 100.0% | 1 → 42 | overview | 0 / 671 / 44 |
| redis | 0.1% → 100.0% | 1 → 10 | overview | 1 / 1,899 / 38 |
| flutter-samples | 1.6% → 100.0% | 41 → 69 | overview | 770 / 2,143 / 31 |
| terraform-aws-vpc | 100.0% → 100.0% | 1 → 4 | overview | 0 / 91 / 20 |

- `verify.sh` gates the checked-in fixtures at 100% (`--publications`,
  excluding `fastapi-default.full`, built from oracle facts with no folder
  groups); the network corpus is measured by hand with the command below.
- Overviews grew where loose folders became cards: cal.com has 137 cards,
  nest 71, flutter-samples 69, immich 64, Online Boutique 44, nowinandroid 42.
  Layout stays within its limits (largest overview 137 nodes / 283 edges, 0.5 s).
- `atlas`'s eleventh overview card was a false Docker image: the Rust module
  `Runtime/src/architecture/dockerfile.rs` was read as a `Dockerfile.<x>` and
  its `from = …` assignment as a FROM. Fixed October 19 (MR2: a Dockerfile
  variant with a source or text extension isn't a Dockerfile, and a FROM base
  must look like an image reference); the overview has 10 cards.
- Classic Xcode: app code moved onto target cards (files on application cards:
  Atlas 306 → 341, ios-oss 0 → 482, firefox-ios 131 → 565, flutter-samples
  47 → 770); a folder two targets compile from stays a folder card
  (wikipedia-ios' `Wikipedia/`).

**Timings after the sprint** (`scripts/measure_architecture.py --warm 1` on the
nine SM17 repositories, release runtime at `eed763e`, report
`build/AM6/measure`): full maps in 0.14–3.2 s, Kubernetes 6.0 s at its 31,435
files; peak memory at most 355 MiB (Kubernetes, reading everything);
`project.architecture.read` p95 0.06 ms during analysis; every overview laid
out by ELK with no fallback. Within the targets above.

Rerun with the command in [DEVELOPMENT.md](DEVELOPMENT.md); `--publications
DIR` measures the checked-in fixtures instead.

## What the map says when it is incomplete

Checked against the real partial and failed states of the runs above:

- **Over the text budget** (SM21 wording): when unread files include the
  project's own code, the status line names the cause.
  - **Kubernetes, at the SM27 default:** "Partial map: 1 file over 1 MiB
    wasn't read (pkg/apis/core/validation/validation_test.go). See Map
    coverage (ⓘ)." Read everything reads it too. Its `linguist-generated`
    files don't count.
  - **The total, in words:** "N files weren't read because the analysis
    reads at most 256 MiB in all." At the old 25 MiB limit, cal.com left
    1,429 files unread and Kubernetes 16,389; the SM27 default reads cal.com
    completely.
  - **Coverage** lists up to 16 of the unread files, counts the other unread
    files separately, and states the reading rule once.
  - **Atlas:** its one vendored 1.5 MiB `elk.bundled.js` no longer makes it
    partial.
- **Unread assets only** (excalidraw's fonts, Online Boutique's screenshots):
  only the second note. The map is complete and says nothing more.
- **Web sources** the budget left out now have a note counting them as outside
  the analysis budget (1,384 in cal.com). Before, they were reported as over
  the 1 MiB per-file limit, which only one cal.com source is.
- **Excluded and oversized files:** the notes now list only nonzero kinds, in
  the singular when there is one, and give sizes in MiB ("1 file larger than 16
  MiB is not read").
- **Over 50,000 files:** the app names the limit instead of "The analysis
  stopped unexpectedly", with or without an earlier map, and offers no Retry
  that cannot succeed. A change to the repository starts a new run anyway.
- **A layout error** takes the status line's place beside the informational
  "Partial map" and structure-only messages, instead of being hidden by them.

## Determinism

| Case | Where it is checked |
| --- | --- |
| Cold, warm, cache wipe, restart, relocated, another history to the same content | `test_architecture_determinism.py` (SM13.2) |
| Modification-time-only changes, reverse creation order, a user's global Git excludes | `test_architecture_determinism.py` (SM17) |
| A comment-only edit moves proof, not the diagram | `test_architecture_determinism.py` (SM13.2) |
| An adapter version bump changes the publication and cache keys, not the facts or their IDs | Rust `an_adapter_version_bump_changes_the_publication_not_its_meaning` |
| The same scenes from separate processes | `test_architecture_projection.sh` (860 files) |
| The same geometry from separate helper processes | `helperLaysOutFixturesIdenticallyInSeparateProcesses` |
| Shuffled completion | Files are read on up to four threads (MD1); each result lands in its own entry and an error is the first in path order. Rust `reading_on_several_threads_gives_the_same_inventory` (1, 2 and 7 threads), and MD1's comparison with the single-threaded worker: byte-identical publications on 24 repositories (`build/MapDeadline/compare.log`) |
| Geometry across JavaScriptCore versions | Only this host's JavaScriptCore is verified. Cached geometry is keyed by the engine environment, so another version recomputes instead of reusing. |

## User-owned checks (pending)

- Pan and zoom smoothness (the 60 fps target) on the accepted views.
- Keyboard and VoiceOver use of the map, the outline and Find.
- The 760 × 600 minimum window (1120 × 720 before PL18c).
- The 30-second comprehension check on FastAPI, a TypeScript repository,
  ripgrep, Atlas and Online Boutique.
