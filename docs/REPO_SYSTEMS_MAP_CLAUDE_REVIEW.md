# Systems-map plan — Claude review

October 12, 2026 · Documentation/planning review requested by the user · Reviewed
commit `9e35fdd`, application baseline `b4e3b0e`.

**Outcome:** the plan's contracts are sound and its evidence rules are the right
ones, but the pre-review proposal had wrong expectations for its own lead
example, an unspecified lane conflict with existing inspections, host-dependent
inventory, and a ticket order that delayed any visible result until nine tickets
in. [The execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) is revised in place
and remains the single authoritative plan.

**Recommended first implementation result.** SM00, contain inspection timeouts,
remains the prerequisite. While this review ran, the release-readiness session
implemented it as [R2 inspection timeout containment](R2_INSPECTION_TIMEOUT_HANDOFF.md)
and fast-forwarded `main` to `2d6b37a`. Its scope matches the revised SM00
contract, and its fresh independent review then passed with no blocking findings
(recorded in `8331c4e`). SM00 is complete. The first *new* systems-map result is
therefore **SM01, qualify the layout helper**.

**Reviewer and method.** Session metadata reported Claude Opus 5.5
(`claude-opus-5-5`); effort was not reported. The review read the handoff, both
plans, the release review, the UI revision, the cited Atlas source and the pinned
research corpus and artifacts. All probing was read-only file inspection. No
build, test run, app launch, provider launch, network fetch or repository
mutation occurred. Free disk space fell from about 432 MiB to about 286 MiB during the review because of other sessions’ builds.

"Verified" below means checked against the named source in this review.
"Proposal" means a design judgment that implementation must still validate.

## Prioritized findings

### P1 — would produce wrong maps or block delivery

**1. The FastAPI oracle used the wrong Compose context (verified).**
Docker Compose merges `compose.override.yml` with `compose.yml` by default. In the
pinned template the override sets `FASTAPI_ENV: "development"`
(`compose.override.yml:65–66`), which activates the conditional private router
(`backend/app/api/main.py:13–14`). It also adds `mailpit` with
`SMTP_HOST: "mailpit"` and a `playwright` service configured with
`PLAYWRIGHT_BASE_URL=http://backend:8000` (lines 67–100). The old SM05 expected
only proxy, backend, db and Adminer "in the base context," and the preview image
omits mailpit. The revised plan defines the default context by Compose's
documented lookup, lists `compose.deploy.yml` separately and unmerged, and
corrects the SM02 oracle.

**2. The `.env` rule conflated repository files with host secrets (verified).**
The template tracks a root `.env` containing `SECRET_KEY=changethis`,
`POSTGRES_PASSWORD=changethis` and `FASTAPI_ENV=development` (lines 2, 6, 17;
listed by `git ls-files`). Compose reads it for interpolation. "No host `.env`
expansion" did not say what to do with a tracked one. The revised rule keeps
interpolation symbolic with declared defaults, never substitutes any `.env`
value and never reads untracked or ignored env files. This avoids handling
credentials at all.

**3. The plan's own rule makes its database code chain unprovable (verified).**
`DATABASE_URL` passes through `_use_psycopg_driver`, a `mode="before"` field
validator (`backend/app/core/config.py:33–40`), before
`create_engine(str(settings.DATABASE_URL))` (`backend/app/core/db.py:7`). The plan
says arbitrary validators end a proof chain, yet SM06 expected the chain. Revised
SM07 binds code to the *setting identity* only and labels the validator as an
unanalyzed transformation. The system-level backend → db arrow comes from Compose
alone (`compose.yml:64`), so the diagram still shows the connection truthfully.

**4. Long analysis would starve diff and merge preflight (verified).** The
runtime refuses a third concurrent inspection (`Runtime/src/server.rs:693`) and
the client queue runs two (`Atlas/Models/InspectionQueue.swift:143`). Map,
changes, diff and preflight share that lane. The old plan's worker did not say
which lane analysis used. Revised §3.5 gives analysis its own lane; completed
publication reads are in-memory, and only file-touching evidence reads use the
inspection lane.

**5. Nothing visible until the old SM09 (verified from the plan; proposal for
the fix).** The old order required a contract, capture, a new worker process,
three adapter tickets, projection and a layout helper before any display, while
coupling the new map to task scoping and the release. The revision retires the
layout/signing risk first (SM01), shows a read-only opt-in preview at SM05 for
every repo's declarations, and adds Compose and FastAPI semantics into that live
preview. The legacy map stays default with area-scoped tasks until SM08–SM09.

### P2 — significant correctness, determinism or packaging issues

**6. Inventory depends on the user's global Git config (verified).** The
constrained Git reader removes `GIT_*` variables but keeps `HOME` and global
configuration (`Runtime/src/review.rs:283–300`). The inventory lists untracked
files with `--exclude-standard` (`Runtime/src/code_map.rs:77–80`), which applies
the user's `core.excludesFile`. Two machines can therefore admit different
files. Revised §3.2 uses repository-local ignore rules only and adds a
different-global-excludes determinism test.

**7. Online Boutique deploys through Kustomize (verified).** `skaffold.yaml`
renders `manifests.kustomize.paths: [kubernetes-manifests]`, and that
`kustomization.yaml` lists resources while excluding `loadgenerator.yaml`. The
old SM13 named only Skaffold and concrete Kubernetes resources. Revised SM11 adds
a literal `resources` subset and a forbidden-fact check for the loadgenerator.

**8. Atlas's key internal link is scripted (verified).** The app embeds
`atlas-runtime` through a Run Script phase (`atlas.xcodeproj/project.pbxproj:121`)
calling `scripts/build-runtime.sh`, which runs `cargo build` and copies the
binary. The app launches it via `Bundle.main.url(forAuxiliaryExecutable:
"atlas-runtime")` (`Atlas/Models/AtlasStore.swift:160`). Binding the Cargo binary
to the embedded file would require interpreting the script or matching names,
both prohibited. The old SM12 expected "the designated proven interaction." The
revision makes the honest outcome explicit: a proven launch relation plus an
unresolved, explained embedding. Because Atlas is likely the user's first map,
SwiftPM/Xcode *declarations* move up into SM04.

**9. Layout determinism and packaging gaps (verified facts; proposal for
handling).** JavaScriptCore comes from macOS, so the pinned ELK bundle does not
pin the engine running it. Geometry equality is now claimed per JavaScriptCore
version, which joins the view key. `elkjs` 0.12.0 is
`EPL-2.0 OR GPL-3.0-or-later`; distributing it needs an EPL notice and a
source-availability statement. The bundle is 1.6 MB, so helper start time needs
measuring. Whether JavaScriptCore needs a JIT entitlement under the hardened
runtime is unknown; any such entitlement stays on the helper.

**10. Process isolation is justified, the long-lived worker is not (verified
basis; proposal).** When the runtime's control pipe closes, each supervisor sends
SIGTERM to its child (`Runtime/src/supervisor.rs:380–390`). A runtime abort, stack
overflow or out-of-memory in a new parser therefore ends every session, and
`catch_unwind` does not stop aborts. A separate worker is warranted. A one-shot
worker per generation gives hard kill, memory return and no restart protocol,
replacing the old long-lived worker with internal coalescing and restart.

**11. Incremental convergence was costlier than needed (proposal).** The old SM11
required dependency-aware invalidation and negative-dependency tracking.
Caching only pure per-file extraction keyed by content digest and adapter
version, and always rerunning full resolution, makes cold and warm runs converge
by construction. Incremental resolution waits for a measured need.

**12. Purpose text from names slipped into the preview (verified).** The compact
preview subtitles Adminer as "Database administration," based only on its image
name. Revised §3.3 adds a pinned technology catalog keyed by exact image
repository, with its basis shown on the box, and forbids purpose text otherwise.

**13. A required link was unnecessary (verified).** The backend image copies
`frontend-build` output to `/app/backend/app/frontend` (`backend/Dockerfile:54`),
and `main.py` serves `Path(__file__).parent / "frontend"` (lines 11, 36), which is
that same path once `COPY ./backend/app` is applied. "Packages and serves the
frontend build" needs only Dockerfile and path arithmetic; Vite's `outDir`
(`frontend/vite.config.ts:10`) corroborates it. The opaque `RUN bun run build`
is labeled, not interpreted.

### P3 — clarity and overhead

14. **Previews and entry points (proposal).** Previews now come from immediate
    children in the declared containment tree, so the backend shows `api_router`
    rather than five flattened routers. Published ports and proxy entrypoints are
    shown as ingress markers instead of an invented user actor.
15. **SM00 boundaries (verified).** `RuntimeClient.swift:160–171` already makes
    activity and workspace timeouts non-fatal; SM00 extends that pattern to named
    observational methods. The `session.start` timeout is release blocker 2 and
    stays separate.
16. **Review overhead (proposal).** One fresh review per ticket-level result,
    except substeps touching process lifecycle, persistence or Git.
17. **Comprehension check (proposal).** With one user, the 30-second test is
    recorded user acceptance, not a usability study.
18. **Release checklist (verified).** Its dragging and gap-compaction checks
    apply to the legacy map and must change when SM09 switches the default.
19. **Fixture licensing (proposal).** Permanent Atlas fixtures are minimal
    reductions with attribution, or synthetic equivalents.
20. **A later frontend → API candidate (verified chain; not committed).** The
    SPA's generated client uses `baseURL: import.meta.env.VITE_API_URL ?? ""`
    (`frontend/src/main.tsx:18`) and the Dockerfile sets an empty `VITE_API_URL`,
    so its literal `/api/v1/...` calls are same-origin. Listed in the expansion
    queue.

## What the review confirmed

- The inspection timeout defect: `InspectionQueue.swift:74` sends these reads
  with a 25 s timeout and `RuntimeClient.swift:171` takes the fatal path that
  terminates the runtime (`fail`, lines 92–104).
- Timing-dependent revisions: each Rust file parse stops after 100 ms
  (`rust_index.rs:315, 331`) and diagnostics enter the revision hash
  (`graph.rs:694`). JavaScript, Python and Go indexes use similar deadlines.
- `app.frontend()` exists in the pinned FastAPI source (`main.py:36`).
- Task scopes accept 1–16 area IDs within 16 KiB (`task_scope.rs:22, 46`) and are
  written into the effective prompt.
- Traefik single-service assignment applies: backend and Adminer each define one
  service and one router without an explicit `service` label.
- The Online Boutique chain from `mustMapEnv` and `mustConnGRPC`
  (`src/frontend/main.go:132, 142, 217–240`) to `ListProducts`
  (`src/frontend/rpc.go:46–47`) is provable with package-scoped field-write
  enumeration and two local helper summaries.

## Changes made

- Rewrote [the execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md): revised
  findings, contracts (§3), fourteen renumbered tickets SM00–SM13, checkpoints
  A–C, an updated Sol prompt and an old-to-new ticket mapping (§8).
- Retired the pending-review instructions in AGENTS.md and CLAUDE.md, updated the
  worktable and log, and pointed the research plan, product plan and graph guide
  at the revised plan. [The handoff](CLAUDE_REPO_MAP_REVIEW_HANDOFF.md) is kept as
  historical context.

## Retained tradeoffs

- **ELK in a helper over a native engine.** It keeps the strongest compound
  layout candidate at the cost of a second signed executable. SM01 decides early,
  with Graphviz and a native extension as bounded fallbacks.
- **Conditions shown, not evaluated.** The private router reads "conditional on
  `FASTAPI_ENV == development`" even though the default context sets it. That
  is less precise but cannot be wrong. Per-context evaluation is a later addition.
- **Four identities.** All are cheap hashes with distinct jobs. The view key is a
  cache key, not persisted identity.
- **Deployment-level arrows first.** Checkpoint A shows routes, configured
  endpoints and packaging, not code-level reads/writes. This matches the evidence
  rules; deeper flows arrive adapter by adapter.

## Unresolved gates

- **Layout helper:** hardened signing, a possible JIT entitlement, start time and
  kill/restart behavior are untested (SM01).
- **Worker and inventory:** performance at 2,500 files and the end-of-run
  consistency check are untested (SM03).
- **UI:** all preview and default-map acceptance is user-owned and not performed.
- **User decisions:** whether v1 waits for a map checkpoint, and whether the legacy
  area editor remains reachable after SM09 (§1 of the plan).
- **Environment:** about 286 MiB free disk at the end of the review; recheck before builds.
- **Release:** the release review's blockers remain open and are not resolved by
  this plan.
