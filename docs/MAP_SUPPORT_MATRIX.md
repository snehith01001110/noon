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

Full maps, release runtime, on an Apple M5 Pro (October 2026): the nine reference
repositories in 0.14–3.2 s and Kubernetes (31,435 files) in 6.0 s, peak memory at
most 355 MiB, `project.architecture.read` p95 0.06 ms during analysis, and every
overview laid out by ELK with no fallback. At the limits, cold, with the
`everything` profile (November 2): 250,000 small files 14 s, a Linux kernel
(96,080 files) 3.8 s. Time grows with the number of files, memory with the text
read. Without the helper's `allow-jit` entitlement a large overview takes 7 s and
falls back to the native layout.

Every file of the 25 repositories in `scripts/map_corpus.json` has a card on the
whole-repository overview (100 %, October 16). `verify.sh` holds the checked-in
fixtures to that; the network corpus is measured by hand
(`scripts/measure_map_coverage.py`, [DEVELOPMENT.md](DEVELOPMENT.md)). The other
measurements are `scripts/measure_architecture.py` and `scripts/measure_limits.py`.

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
