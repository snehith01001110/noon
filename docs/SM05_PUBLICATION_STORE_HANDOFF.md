# SM05 — publication store, per-file cache, protocol and Swift client — October 12, 2026

Result: any project can be refreshed and read through `project.architecture.*`.
- The runtime keeps the last verified publication per tier, restores it after a
  restart and coalesces refreshes. It runs one worker at a time and has an
  extraction cache ready for adapters.
- The Swift client treats these methods as non-fatal and reassembles a validated
  publication from record pages.
- The inspection coordinator exposes the publication per project.

Ticket: [execution plan §SM05](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md). The contract is in
[PROTOCOL.md](PROTOCOL.md), "Architecture map v1".

Model: session metadata reports Claude Opus 5.5 at xhigh effort, with Ultracode
off. This matches the plan's Opus 5.5 / high+ tag.

## Source

**Runtime (`Runtime/src/architecture/`):**
- **`store.rs`:** pure queries over immutable publications.
  - Headers.
  - Record pages of at most 768 KiB of canonical bytes, separators counted, and
    never empty.
  - `children`, following the scene parent in the context scope: the `contains`
    container, otherwise the occurrence parent in the scene context.
  - Proof pages.
  - Opaque cursors bound to their publication and to the collection or scope.
  - Stable `MethodError` codes.
- **`jobs.rs`:**
  - The per-project state keeps the last verified publication per tier; failures
    never replace it.
  - Restore runs at startup on a background thread, newest valid file first per
    tier.
  - One worker runs at a time across projects, with a FIFO of waiting projects;
    repeated refreshes coalesce.
  - Provides `read` and `publication(id)`.
  - Failure details go to stderr, which is the app's diagnostic stream.
- **`evidence.rs`:** runs under the inspection lane.
  - **Admission:** the file must still be admitted by `ls-files`, with literal
    pathspecs and repository-local ignore rules.
  - **Reading:** a descriptor-relative `O_NOFOLLOW` walk, regular files of at
    most 16 MiB.
  - **Staleness:** `stale` on a digest change or an unreadable file.
  - **Excerpts:** cut at 4 KiB and redacted (`redact`, PEM blocks removed).
    `*.pem`/`*.key` show nothing and `.env*` shows keys only.
- **`cache.rs`:** a per-project extraction cache.
  - Keys bind content digest, path, adapter version and profile.
  - Each entry carries a checksum; a damaged entry is removed and treated as a
    miss.
  - The cache is trimmed to 64 MiB after each run.
- **`server.rs`:**
  - `read`, `records` and `children` are served on the control loop, in memory.
  - `evidence` goes to `queue_inspection`.
  - `hello` adds `architecture_map_v1`, and restore starts after construction.
- **`protocol.rs`:** a `MethodError` becomes the reply's `error.code`.

**Swift (`Core/Sources/AtlasCore/`):**
- **`RuntimeClient`:**
  - `refresh`, `read`, `records` and `children` get local-only timeouts, refuse
    duplicates and have their own bound of four. A timeout never takes the fatal
    path.
  - `evidence` joins the two-slot inspection set.
  - Adds `supportsArchitectureMap()`.
- **`ArchitectureClient.swift`:**
  - `JSONValue` → `ArchitectureJSON`, accepting exact non-negative integers only.
  - `ArchitectureRead`/`Header`/`Job`, with the contract's default-tier rule.
  - Publication assembly from pages, decoded and validated as a whole document
    with hashes checked against the header.
  - Typed `children` and `evidence` pages.
  - `ArchitectureSnapshots`.

**App (`Atlas/Models/`):**
- **`InspectionKey.architecture(projectID)`:** `RuntimeInspectionLoader` reads the
  headers and, off the main actor, fetches and validates a changed publication
  into `ArchitectureSnapshots`.
- **`InspectionCoordinator`:**
  - Holds `architecture[projectID]` (read, publication, error); a failed read
    keeps the publication.
  - All the existing switches gained the new case: invalidate, `finishedAt`,
    recency, `schedule`, `receive` and `publishError`.
  - The focused project is polled every 1.5 s while a job is active and every
    30 s otherwise.
  - Adds `refreshArchitecture(projectID:)` (explicit, for SM08's control), and a
    stopped session refreshes its project.

## Checks

| Check | Result |
| --- | --- |
| `cargo test`, `cargo clippy -D warnings`, `cargo fmt --check` | 186 passed; clippy and fmt clean |
| Architecture unit tests | Pass: store pages and cursors, multi-page reassembly, `children` scopes, proof pages, cache binding, damage and trimming, excerpt redaction |
| `scripts/test_architecture_protocol.py` (new, 6 tests) | Passed 3 consecutive runs |
| `scripts/test_architecture_worker.py` | Passed after the `Jobs` rewrite |
| Swift architecture tests | 13 passed, including the live bridge against the debug runtime (`ATLAS_RUNTIME`) |
| `scripts/test_inspection_coordinator.sh` | Passed, with the new architecture fixture |
| `scripts/test_graph_shell.sh` | 18 fixtures plus the refresh-publication regression passed |
| Full Core `swift test` | 173 passed |
| Private Debug build (`build/SM05/DerivedData`, `build/SM05-native-build.log`) | `xcodebuild` exit 0, BUILD SUCCEEDED; not launched |

The protocol test covers:
- the capability;
- error codes `no_publication`, `stale_publication`, `invalid_cursor` and
  `invalid_value`;
- reassembly with the hash check;
- restart restore and generation continuity;
- identical publications for cold, warm and wiped-cache runs;
- 20 refreshes coalescing to at most two runs;
- a peak of one worker across two projects;
- a malformed run keeping the previous publication;
- `children` and `evidence` on an installed full-tier publication built with the
  SM03 Python reference: a fresh, redacted excerpt with no `hunter2`; stale for an
  uncommitted file; stale after an edit; `unknown_relation`.

## Review

One light fresh review of `be16731`, limited to blockers and majors. It confirmed:
- G2 registration;
- no inspection-lane use by analysis;
- the atomic swap, including that a late restore cannot win;
- that the cache cannot poison a publication.

It found no blockers and three majors, all repaired:
1. **`children` reply size.** `boundary` had no byte budget. A probe reply of
   11.9 MB exceeded the 1 MiB contract and the client's 8 MiB framer, which
   takes the fatal path.
   - One budget (896 KiB of records) now covers children, relations and boundary
     entities, separators included.
   - A page ends before a child whose relations do not fit. Only a lone,
     oversized child is truncated, and it says so (`relations_truncated`, now
     documented).
   - Evidence pages are limited to 30 items, so escaped excerpts stay under
     1 MiB.
2. **`.env` excerpts leaked comments and multi-line values.** They now show only
   `KEY=<redacted>` for assignments. An excerpt that starts inside a PEM block is
   redacted up to its END line.
3. **Context scope for homed entities with no occurrence.** `children` admitted
   them in every scene. They now stay in their home scene, and the contract states
   this explicitly.

It also noted that `read` rebuilt both headers on every call, about 50 ms per
tier at the 64 MiB cap, with the app polling every 1.5 s. Headers are now built
once, when a publication is retained.

**Confirmation** (the same reviewer, short): **PASS.** Its probes were re-run:
- **The 11.9 MB case:** now pages into 1,254 B and 916,772 B replies, the second
  with `relations_truncated`.
- **The `.env` case:** gives `PRIVATE_KEY=<redacted>` only.
- **The deploy-scene leak:** gone.

It also ran a randomized invariant test of the new `children` loop: 40 rounds of
up to 3,000 relations with random limits. Every invariant held: every relation
present unless truncated, exact boundaries, canonical order, and cursors visiting
each in-scope child exactly once.

**Left for SM08:** `.architecture` loads share the app `InspectionQueue`'s two
running slots, as the ticket's `InspectionKey` design implies. A large fetch can
delay a graph or diff refresh.

New tests:
- the large-boundary budget, with every page at or under 1 MiB and the lone
  child truncated;
- home-scene scoping;
- `.env` and leading-PEM redaction.

## Deviations from the ticket text

- **Store location:** publications are kept under
  `architecture-v1/<project>/publications` (SM04's layout), not
  `architecture-publications-v1/`.
- **Cache scope:** the cache is per project, under `architecture-v1/<project>/cache`,
  not shared. One repository's entries are never served to another.
- **App state:** the per-project publication lives in `InspectionCoordinator`,
  next to the graph caches, not in `WorkspaceState`. `WorkspaceState` is a small
  value type for UI selection.
- **Watcher hints:** "Mark dirty from watcher hints" is deferred to SM13. The
  graph watcher exists only after a graph request, and its hints are drained by
  the graph refresher. SM13 owns refresh on change, and refresh stays pull-driven
  here as the ticket requires.

## Limits

- **No records yet:** no adapter produces records yet (SM06). Until then,
  `children` and `evidence` are exercised through installed reference
  publications.
- **No UI:** this ticket adds none (SM08). Nothing was launched. The Debug build
  is private and was not launched.
