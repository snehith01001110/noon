# Systems map — support matrix and measured limits (SM17)

What the v1 systems map reads, what it leaves out, and how it behaves on large
repositories. Measured October 14, 2026 on an Apple M5 Pro (64 GiB, macOS
27.0.1), with the release runtime and the SM17 repairs (report
`build/SM17/measure3`). The user-owned checks at the end are **pending**.

## What the map understands

Every repository gets the **structure** map: folders grouped into source groups,
the packages its manifests declare, and the files each system owns. Anything
in the table below is drawn on top of that, only when the chain of evidence is
complete. Anything else is listed under Map coverage (ⓘ) with a reason, never
guessed.

| Stack | Mapped | Not mapped in v1 |
| --- | --- | --- |
| Docker Compose | Contexts per file and profile, services with catalog technology, published ports, configured endpoints on shared networks, `depends_on` ordering | Values from `.env` or `env_file` (names only); services across contexts |
| Dockerfile, Traefik | Build stages, `COPY --from` packaging, Traefik routes from Docker labels, standalone Dockerfiles as images that package the code they copy (SM25) | What `RUN` steps produce; Dockerfiles in hidden folders (dev environments); copied paths outside the Dockerfile's folder |
| Supabase | Edge functions, the Postgres database the migrations declare (its tables), functions' literal reads and writes through proven postgres.js and supabase-js clients (SM25) | Computed tables, clients on other URLs, `rpc` and `unsafe`, GitHub Actions and Cloud Run scripts |
| Python / FastAPI | Router registration with literal prefixes, serving through the image, settings bound to services, module-level imports between folders (the dependency lens, SM22) | HTTP client calls (`requests`, `httpx`): after release. Imports inside functions or conditions, dynamic imports, imports through a package whose `__init__.py` has such imports, projects packaged with `setup.py`, Poetry or another non-Hatch, non-setuptools backend |
| TypeScript / JavaScript | npm workspaces, Next.js routes, Express and Fastify registration, generated OpenAPI client calls, the import (dependency) lens with literal dynamic imports and web pages, Cloudflare Workers and their Durable Objects (SM24) | Dynamic imports with computed targets, most CommonJS forms, bare package imports across projects, calls to Workers (deferred) |
| Swift / Rust | SwiftPM, Xcode targets and Cargo packages with their references, remote Swift packages and the targets that use them, type references between the folders of one Swift module (SM23), the app's launch of a bundled binary | File-level links between modules or crates: package-level only in v1. Swift references through macros, conditional compilation or member lookup |
| Go / Kubernetes | Skaffold, the literal Kustomize `resources` subset, raw manifests, workloads, ingress, endpoints through Service selectors, gRPC calls through the helper chain | Helm templates, Kustomize patches, overlays and components, Skaffold profiles, gRPC servers in other languages |
| Anything else | Structure only | — |

## Limits

| Limit | Value | Beyond it |
| --- | --- | --- |
| Files listed | 50,000, and 16 MiB per Git file listing (about 280-byte paths on average at the limit) | No map is built. The app says "This repository is too large to map: it has more than 50,000 files." An earlier map stays shown (job reason `too_many_files`). |
| Text read | 1 MiB per file, 25 MiB in all: build and deployment files first, then source code, then everything else (minified, vendored and generated code last), each in path order | Unread files are counted. When any is the project's own source, build or deployment file or YAML, the status line says **"Partial map"** and why: "1 file over 1 MiB wasn't read (path)" or "N files weren't read because the analysis reads at most 25 MiB in all". Coverage names up to 16 of them. Images, fonts, data, lockfiles, and minified, vendored or generated code (by name, folder, `linguist-vendored`/`linguist-generated` or line length) are only counted, under Map coverage (ⓘ). |
| Files hashed | 16 MiB per file | Identified by size only, with a note. |
| Analysis time | 120 s per run | The run fails, and the previous map stays. |
| Layout | 5 s per view, 15 s at 500 nodes or more | Atlas's built-in layout is used, and labelled "Basic layout". |
| Web import resolution | 2 million operations per run | Further references are omitted, with a note. |

There is no persistent extraction cache in v1. Every run reads from scratch,
and warm runs take as long as cold ones (well within the targets below).

## Measured

Worker times are the time until each map tier is published; peak memory is the
worker's maximum resident size. Cold and warm runs agree within 5%.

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

## What the map says when it is incomplete

Checked against the real partial and failed states of the runs above:

- **Over the text budget** (SM21 wording): when unread files include the
  project's own code, the status line names the cause.
  - **cal.com:** "Partial map: 1429 files weren't read because the analysis
    reads at most 25 MiB in all. See Map coverage (ⓘ)."
  - **Kubernetes:** "1 file over 1 MiB wasn't read
    (pkg/apis/core/validation/validation_test.go). 16389 files weren't read
    because the analysis reads at most 25 MiB in all." Its
    `linguist-generated` files no longer count.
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
| Shuffled completion | Not applicable: the worker is single-threaded over a sorted inventory |
| Geometry across JavaScriptCore versions | Only this host's JavaScriptCore is verified. Cached geometry is keyed by the engine environment, so another version recomputes instead of reusing. |

## User-owned checks (pending)

- Pan and zoom smoothness (the 60 fps target) on the accepted views.
- Keyboard and VoiceOver use of the map, the outline and Find.
- The 1120 × 720 minimum window.
- The 30-second comprehension check on FastAPI, a TypeScript repository,
  ripgrep, Atlas and Online Boutique.
