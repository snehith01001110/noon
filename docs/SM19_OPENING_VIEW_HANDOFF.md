# SM19 — a lone system opens on its inside, and previews rank by meaning

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM19 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Model check: the
plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh (`/model`,
`/effort`), a match.

## The defect

A repository that declares one package mapped to one card with "+N more",
and the previews were chosen by ID: npm scripts, `.github`, `assets`, `docs`.
Running the analyzer on the user's projects (read-only, private runtime) found
one more cause, which the review had missed:

- **tigermonkey:** the root `package.json` is tooling-only (no main, bin or
  runtime dependencies), so by the fixture README's root-ownership rule it
  owns just itself. Every folder then sits under the repository, which the
  overview never draws. Opening the one card showed only its npm scripts, and
  the 7 folders and their 6 imports were reachable only through the outline.
- **pixel-pane:** the Xcode target's only child is its synchronized folder
  `PixelPane/PixelPane`, and the 11 folders inside sit one level below that.

## The change

**File counts on source groups** (runtime, `structure` adapter version 2):
- `file_count` and `source_file_count` are optional entity fields, only on
  `source_group`, both or neither, with source ≤ files. Rust and Swift decode
  and validate them identically. Four new shared vectors (134 in all): one
  valid, three `invalid_value`.
- **What they count:** the files a group stands for on the map. Each regular
  file goes to its owner by the publication's ownership rule among the
  structure tier's records. It counts for every group on that owner's
  `contains` chain. This is computed after packages take their folders
  (`reparent_groups`).
  - A folder doesn't count the files of a package inside it. The first
    version counted by path, and pixel-pane's outer `PixelPane/` folder then
    claimed all 128 of the target's files.
  - Source files are what `structure::analyzable` accepts: the indexed
    languages and declaration files.
- **Basis line:** "Folder · 46 source files", "Folder · 79 files", or the old
  "Folder · source folders" for publications from before the counts.

**Preview rank** (`ArchitectureProjection.rank`; the inspector's "contains"
list uses the same order):
1. declared targets;
2. boundary children;
3. other children;
4. build steps;
5. peripheral folders: the root's own files, dot-folders, `assets`, `docs`.

Within a rank, more source files, then more files, then ID. Hidden children
keep ID order.

**Opening view** (`ArchitectureProjection.openingFocus`,
`ArchitectureMapNavigation`):
- **Which scene:** an overview with exactly one card opens on a focus scene,
  with the overview one Back away:
  - **The repository's inside:** when the repository's own folders hold more
    source files than the card's (tigermonkey). This scene now holds every
    member without a scene parent, so the package sits beside the folders,
    and the outline and inspector list the same.
  - **Otherwise the card's inside:** while that holds exactly one card, the
    view goes one level further in (pixel-pane opens on
    `PixelPane/PixelPane`).
  - **Two or more cards:** the scene must have them, or the view stays on the
    overview.
- **When it applies:** the whole-repository view, a single default context,
  and a context chosen from the menu. Until the user navigates, each new
  publication decides again, so a structure tier with one system doesn't
  hold the view once the full tier has several. Back, Home, Enter and the
  breadcrumbs end that.

**Docs:** PROTOCOL (entity fields, validation table, the selection rules) and
the user's [map guide](MAP_GUIDE.md).

## Results on the user's projects (read-only)

| Project | Opens on | Cards | Arrows (Dependencies) |
| --- | --- | --- | --- |
| paloma-data | the application's inside | 16 folders | 0 (Python imports are SM22) |
| pixel-pane | `PixelPane/PixelPane` | 11 folders | 0 (Swift references are SM23) |
| tigermonkey | the repository's inside | the package + 7 folders | 6 imports |

paloma-data's one-card overview now previews `tests`, `src/paloma_data`,
`venue-live-details` and `scripts`, with `Project files`, `.github`, `assets` and
`docs` last. Atlas, the FastAPI template and Online Boutique have several
systems, so they open on their overviews as before.

## Checks

The results below are for the final state of the branch.

- **Rust:** 309 + 1, including two new count tests (by ownership; a package
  inside a folder) and the four vectors. Clippy and fmt are clean.
- **Vectors:** 134 up to date. Oracle schema check.
- **Core:** 231 with the embedded runtime and the release helper. New tests:
  - a lone system opens on its inside;
  - previews rank by source files, peripheral folders last;
  - one-card insides open further in;
  - the navigation path opens until the user navigates;
  - the inspector follows the preview order.

  The corpus layout-validity test now includes the two new fixtures and every
  opening scene.
- **Fixtures:** `solo-web.full` and `solo-python.full`, from synthetic
  repositories shaped like tigermonkey and paloma-data. They are generated by
  the new `scripts/architecture_single_package_fixtures.py`, and a second run
  reproduced identical publication IDs. No private project content is
  committed.
- **Live suites:** worker, protocol, refresh, task context, determinism.
  - The determinism suite's upgrade case pinned that the structure tier is
    unchanged since a pre-SM13 runtime. SM19 changes it on purpose, so both
    tiers are now compared with themselves across the cache wipe.
- **Oracles:** the corpus at SM16.2, 23 pass and 1 skipped (APFS). The Swift
  validator accepts all 46 dumps.
- **Projection and harnesses:** the projection cross-process check, the
  projection fixture check, and the map harness.
- **App:** the private Debug build (`build/SM19/DerivedData`) succeeds. It was
  not launched.
- **Logs:** `build/SM19/final.log`, `build/SM19/core.log`,
  `build/SM19/xcodebuild.log`.

## Review

A light fresh review (`build/SM19/review.md`) found one major, now repaired:
- **The defect:** in a context, folders whose package is outside it (npm
  workspaces whose Compose file declares only a database) were missing from
  the repository's inside and its outline. That is the view such a repository
  now opens on.
- **The repair:** inside the repository, a member whose scene parent is out of
  scope sits directly under it, in the cards, the focus walk and the outline.
  The new monorepo test covers it.
- **Checks after the repair:** Core 232; the projection check (884 files);
  the map harness.

The confirmation found the first repair had added one major:
- **The defect:** in a chosen workspace context, folders of other packages,
  which the repair now places in the repository's inside, counted as the
  repository's loose folders. So ripgrep's `fuzz` workspace and FastAPI's uv
  workspace opened on the whole repository instead of their package.
- **The repair:** the opening decision uses the repository's direct children
  again. The inside still shows everything in scope.
- **The test:** a new one pins the uv workspace opening on `app`.
- **Checks after the second repair:** Core 233; the projection check; the map
  harness.

The rest checked sound: Rust/Swift agreement, count cost (Kubernetes
unchanged), determinism, navigation, and every opening scene across 46 dumps.

## Not done

- **User acceptance:** the UI is the user's to accept (pending):
  - opening each personal project;
  - Back to the one card;
  - the new basis lines.
- **Out of scope:** what the map draws inside these projects is unchanged.
  Python imports (SM22), Swift references (SM23) and literal dynamic imports
  (SM24) follow.
