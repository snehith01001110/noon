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
| Swift / Rust | SwiftPM, Xcode targets (with the top-level folders a classic target alone compiles from, AM3) and Cargo packages with their references, remote Swift packages and the targets that use them, type references between the folders of one Swift module (SM23), the app's launch of a bundled binary | File-level links between modules or crates: package-level only in v1. Swift references through macros, conditional compilation or member lookup |
| Go / Kubernetes | Skaffold, the literal Kustomize `resources` subset, raw manifests, workloads, ingress, endpoints through Service selectors, gRPC calls through the helper chain | Helm templates, Kustomize patches, overlays and components, Skaffold profiles, gRPC servers in other languages |
| Anything else | Structure only | — |

## Limits

| Limit | Value | Beyond it |
| --- | --- | --- |
| Files listed | 250,000. The app always uses the larger `everything` profile (since October 14); the runtime's 50,000-file default applies only to older callers. Listings are streamed, so their length is no limit. | No map is built. The app says the repository is too large to map, and an earlier map stays shown (job reason `too_many_files`). |
| Text read | 8 MiB per file and 512 MiB in all (the runtime default for older callers is 1 MiB and 256 MiB). Build and deployment files first, then source code, then everything else (minified, vendored and generated code last), each in path order. | Unread files are counted. When any is the project's own source, build or deployment file or YAML, the status line says **"Partial map"** and why: "1 file over 8 MiB wasn't read (path)" or "N files weren't read because the analysis reads at most 512 MiB in all". Coverage names up to 16 of them. Images, fonts, data, lockfiles, and minified, vendored or generated code (by name, folder, `linguist-vendored`/`linguist-generated` or line length) are only counted, under Map coverage (ⓘ). |
| Files hashed | 16 MiB per file | Identified by size only, with a note. |
| Analysis time | 120 s per run, for both settings | The run fails, and the previous map stays. |
| Layout | 5 s per view, 15 s at 500 nodes or more | Atlas's built-in layout is used, and labelled "Basic layout". |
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
| Shuffled completion | Not applicable: the worker is single-threaded over a sorted inventory |
| Geometry across JavaScriptCore versions | Only this host's JavaScriptCore is verified. Cached geometry is keyed by the engine environment, so another version recomputes instead of reusing. |

## User-owned checks (pending)

- Pan and zoom smoothness (the 60 fps target) on the accepted views.
- Keyboard and VoiceOver use of the map, the outline and Find.
- The 1120 × 720 minimum window.
- The 30-second comprehension check on FastAPI, a TypeScript repository,
  ripgrep, Atlas and Online Boutique.
