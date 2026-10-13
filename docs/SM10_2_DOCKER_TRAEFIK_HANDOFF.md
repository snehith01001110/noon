# SM10.2 — Dockerfile stages and Traefik labels — October 13, 2026

**Result:** focusing the FastAPI `backend` shows its `frontend-build` stage.
- **Packaging:** the backend image packages that stage at
  `/app/backend/app/frontend`. The claim adds that this path is
  `backend/app/frontend` in the source tree, via the image's own
  `COPY ./backend/app /app/backend/app`.
- **Opaque builds:** the stage's `RUN bun install` and `RUN bun run build` are
  noted as opaque.
- **Routes:** the overview draws proxy → backend and proxy → adminer from
  Traefik's Docker labels. Each is proven by the router rule, `traefik.enable`,
  the service port, the proxy's `--providers.docker` and its socket mount.
- **Deploy context:** it has no routes. Its proxy mounts no socket and its
  services do not enable Traefik, so that is noted.
- **Unresolved routers:** a router whose container defines several Traefik
  services, or which names a service it does not define, stays unresolved.

**Ticket:** [execution plan §SM10.2](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).
`serves` (the app serving the frontend) is SM11; it binds `app.frontend(...)`
to the source path this ticket maps.

**Model:** Claude Opus 5.5 / xhigh, Ultracode off. This matches the plan's Opus
high+ tag.

## Source

- **`Runtime/src/architecture/dockerfile.rs`** (new): a hand-written, bounded
  reader.
  - **Lines:** continuations, the `# escape=` directive, comments, and heredoc
    bodies (skipped).
  - **Instructions:** `FROM … AS`, and `COPY`/`ADD` with `--from` and
    destinations resolved against `WORKDIR`. An interpolated `WORKDIR` or
    destination withholds only those paths. `RUN` positions are kept, opaque.
  - **Bounds:** 10,000 instructions and 128 stages; UTF-8 only.
  - **`.dockerignore`:** matching uses the shared polynomial glob, with ordered
    `!` exceptions, parents excluding their children, and 512 rules of up to
    256 bytes.
- **`compose.rs`:**
  - **Merge:** `build` (context, `dockerfile`, `target`, `dockerfile_inline`),
    `labels` (map or list), `command` (list or string), and `volumes` (short
    and long syntax, merged by target). All are capped.
  - **`declare_image`:**
    - Resolves the build inside the repository and reads each Dockerfile once.
    - Analyzes each (Dockerfile, target, context) once and shares the analysis
      across services and contexts: the stages reached through `FROM` and
      `COPY --from`, up to 256 packaging copies, and the source path of each
      packaged destination.
    - Emits stage components under the service (`contains` plus the occurrence
      parent, with the base image as reference), `packages` with the image path
      as label and the mapping in the claim, and `scripted_build_unresolved`
      notes.
  - **`declare_routes`:**
    - Builds per-container router tables once per context.
    - Considers at most 16 proxies, each with the Docker provider and a socket
      mount.
    - Honors `exposedbydefault`, `traefik.enable` and the single-service
      default. The rest is noted as unresolved.
  - **Linear citations:** citation line spans now use a cached newline index.
    The old scan was quadratic on one-line files; that affected SM10.1 too.
    Directory checks use a set built once.
- **Docs:** PROTOCOL's Compose adapter section adds the merge fields, images and
  routes.

## Checks

| Check | Result |
| --- | --- |
| `scripts/run_architecture_oracles.py --ticket SM10.2 --corpus …` | 17 pass, 1 skip. All SM10.2 facts (`frontend_build`, `packages`, both routes, the RUN note) and every forbidden route |
| Rust `cargo test` | 230 passed; clippy `-D warnings` and fmt clean |
| New Rust tests | Dockerfile: stages, opaque runs, interpolation, heredocs, escapes, bounds, `.dockerignore`. Worker `dockerfile_stages_packages_and_traefik_routes`: reached stages only, mapping and the ignored path, routes, a container with two services, a named service it lacks, no `traefik.enable`, escape, a missing Dockerfile or target. `hostile_builds_and_labels_stay_fast`: a one-line flow Compose file, a shared Dockerfile with every stage copying every earlier one, and more than 16 proxies |
| Scaling probe (release) | 100 services 1.9 s, 200 services 3.8 s (linear, about 60k records ×2 runs). At 400 the relation budget drops routes with a note, as designed |
| `scripts/test_architecture_worker.py` / `test_architecture_protocol.py` | 8 OK / 6 OK |
| Swift validator over 34 dumps | 34 `valid` |
| Core `swift test` | 202 passed. `runtimeComposeTierGivesTheSixServiceOverview` now covers routes, the `frontend-build` preview and focus, and the inspector's packaging line on the refreshed real fixture |
| `test_architecture_projection.sh` / `test_architecture_map.sh` | 516 identical files / PASS |

No app source changed, so there was no app build.

## Limits

- **Traefik:** only `traefik.http` routers from Docker labels are read. TCP and
  UDP routers, file or YAML Traefik configuration, middlewares and entrypoint
  rules are not. A provider enabled only in Traefik's own configuration file is
  not recognized.
- **Stage inheritance:** a stage's `WORKDIR` starts at `/`; working directories
  inherited from a base stage are not tracked, so relative destinations there
  may be withheld.
- **Source mapping:** single-source, non-glob `COPY` from the context, latest
  copy first. `ADD` URLs and archives are not mapped.
- **User acceptance (Checkpoint A):** still pending.
