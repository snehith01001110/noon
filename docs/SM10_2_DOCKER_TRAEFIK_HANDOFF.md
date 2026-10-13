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
| Rust `cargo test` | 230 passed at `6ac9504`; 234 after the review repairs. clippy `-D warnings` and fmt clean |
| New Rust tests | Dockerfile: stages, opaque runs, interpolation, heredocs, escapes, bounds, `.dockerignore`. Worker `dockerfile_stages_packages_and_traefik_routes`: reached stages only, mapping and the ignored path, routes, a container with two services, a named service it lacks, no `traefik.enable`, escape, a missing Dockerfile or target. `hostile_builds_and_labels_stay_fast`: a one-line flow Compose file, a shared Dockerfile with every stage copying every earlier one, and more than 16 proxies |
| Scaling probe (release) | 100 services 1.9 s, 200 services 3.8 s (linear, about 60k records ×2 runs). At 400 the relation budget drops routes with a note, as designed |
| `scripts/test_architecture_worker.py` / `test_architecture_protocol.py` | 8 OK / 6 OK |
| Swift validator over 34 dumps | 34 `valid` |
| Core `swift test` | 202 passed. `runtimeComposeTierGivesTheSixServiceOverview` now covers routes, the `frontend-build` preview and focus, and the inspector's packaging line on the refreshed real fixture |
| `test_architecture_projection.sh` / `test_architecture_map.sh` | 516 identical files / PASS |

No app source changed, so there was no app build.

## Review

One light fresh review of `6ac9504` found four majors, all repaired. It
confirmed:
- no panics;
- nothing read from outside the repository;
- no secrets in labels or claims;
- profile contexts that share a build stay valid.

1. **False image paths.**
   - Cause: `WORKDIR` reset to `/` at every `FROM`. Bun's official pattern
     published `/node_modules` for `/usr/src/app/node_modules`.
   - Repair: a stage based on an earlier stage inherits that stage's final
     working directory. A stage based on an image starts unknown, so relative
     destinations are withheld until an absolute `WORKDIR`.
   - Test: `workdirs_are_inherited_from_stages_and_unknown_after_images`.
2. **Hostile builds past the 120 s deadline.**
   - Repairs:
     - `.dockerignore` matching is charged to a 20M-unit work budget, after
       which mappings are withheld with a note.
     - Image paths over 64 segments or 4 KiB are not mapped.
     - Each image keeps its latest 256 context copies.
     - At most 64 distinct builds are analyzed per publication.
     - Heredoc terminators use a queue.
   - Tests:
     - `dockerignore_matching_is_charged`;
     - `heredocs_open_only_in_run_copy_and_add_and_stay_linear` (one `RUN` with
       40,000 heredocs);
     - `hostile_builds_and_labels_stay_fast`, which now adds 32 packages at
       1000-segment paths with 512 ignore rules.
3. **Note memory.**
   - Cause: unresolved-router notes multiplied across profile contexts
     (703 MB).
   - Repairs:
     - The Builder keeps at most 256 distinct notes per adapter (budget notes
       keep room) and counts the rest in `omitted_notes`. This protects every
       adapter.
     - Router and opaque-stage notes are given once across contexts.
   - Test: `notes_are_bounded_and_counted_across_profile_contexts`.
4. **Traefik constraints.**
   - Cause: `--providers.docker.constraints` was ignored, so constrained
     proxies claimed routes Traefik would filter.
   - Repair: such a proxy claims no routes, with a note. Covered in the main
     worker test.

Below major, also fixed:
- `ADD` is never mapped to sources.
- Heredocs open only in `RUN`/`COPY`/`ADD` words that start with `<<`
  (`$((1<<2))` no longer swallows later stages).
- Context sources clamp `..` at the context root.

**Confirmation round 1** (`2dfb52b`): M1, M2b, M2c, M3 and M4 were confirmed
fixed. The reviewer measured:
- 1,000 distinct contexts at 0.6 s;
- 170k heredocs at 4.9 ms;
- the note probe at 42 MB, down from 703 MB.

It also confirmed that the note cap cannot produce an invalid coverage record.

One major remained (M2a): the `.dockerignore` charge counted segments, but the
cost grows with bytes. One 3,900-byte segment against 512 long rules took about
13.5 s per run while the charge was barely touched.
- Repairs:
  - An image path with a segment over 255 bytes (longer than any file name) is
    never mapped.
  - Each rule is now charged pattern bytes × path bytes × depth, an upper
    bound on its matching work, against a 2-billion budget (well under a
    second).
  - The claim for a destination that is not known statically now says why.
- Test: `long_segments_and_wide_ignore_rules_stay_bounded` (0.35 s debug).

**Confirmation round 2** (`395ee66`): **PASS, no majors.** In release:
- The earlier probes take about 0.1 s per run, down from 13.5–64 s.
- A variant built to sit just under every cap takes 0.27 s; 8 images take
  0.31 s.
- About 9.7k cheap-rule mappings take 0.75 s.

After the repairs:
- Rust 235; clippy clean.
- Oracles: 17 pass.
- The Swift validator accepts 34/34 dumps.
- The FastAPI fixture is record-identical.

## Limits

- **Traefik:** only `traefik.http` routers from Docker labels are read. TCP and
  UDP routers, file or YAML Traefik configuration, middlewares and entrypoint
  rules are not. A provider enabled only in Traefik's own configuration file is
  not recognized.
- **Image working directories:** an image's own `WORKDIR` is unknown, so
  relative destinations in a stage based on an image are withheld until it sets
  an absolute `WORKDIR`.
- **Unreferenced Dockerfiles:** a Dockerfile that no Compose file builds is not
  yet its own `dockerfile` context (fixture README rule), left to a later
  ticket.
- **Source mapping:** single-source, non-glob `COPY` from the context, latest
  copy first. `ADD` URLs and archives are not mapped.
- **User acceptance (Checkpoint A):** still pending.
