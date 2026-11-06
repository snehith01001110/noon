# Atlas worktable

The resume point: release scope, current state, what's next, what waits on
the user and the known limits. [AGENTS.md](../AGENTS.md) has the working
rules. Keep this file short: finished work goes in a commit message and, in
a line, under State; `git log` is the history. Everything this file held
until November 4, 2026 (finished tickets with their checks and reviews) is
in [HISTORY.md](HISTORY.md).

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. |
| Hardware / OS | Apple Silicon only; macOS 14 (Sonoma) or later from the next release (the user's decision, November 2; 0.1.0 and 0.1.1 need 27.0). Tested on 27.0.1; 14 and 15 are tested by the user on a second Mac before a release claims them. Future macOS versions are maintained as they ship, never claimed in advance. Intel is deferred. |
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while its help keeps the options Atlas passes, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`, and new Claude Code releases with `scripts/check_claude_hooks_installed.py`. |
| Cleanup | Safe manual cleanup ships. Deletion is permanent after explicit confirmation, with no recovery copy. Running agents, unmerged work and unsaved files are refused. External editors and terminals must be closed during cleanup. |
| Distribution | Signed, notarized direct download. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. |
| Prompts and transcripts | Atlas never reads them, so a task row shows no generated title or last message. |

## State (November 4, 2026)

- **Published:** Noon 0.1.0 (RC10, from `d054465`, October 29), notarized,
  with the Homebrew tap and the site.
- **Built, waiting for "go":** 0.1.1 (RC11, from `31f01a9`; the temporary
  worktree `~/Developer/atlas-rc` holds its source). `main` has moved well
  past it, so a release now means a new candidate from `main`.
- **On `main`** (details in HISTORY.md): the systems map (SM00–SM27, AM,
  MR1–MR2, MD1), the workbench (files, editing, colours, file cards: WB0–3,
  ED0–1, HL0–1, FC1), Files and the Git panel (FV1–3, GP1–5, the
  repository pane rework), cleanup (CL0–CL8, LF1–LF2), the release gaps
  (RG1–RG6), the performance pass (PF1–PF7), updates (U1), Noon's name and
  brand, macOS 14 or later (OS1, OS2), and the map platform plan's Phase 0
  below.
- **Phase 0 of the map platform plan** (`~/.claude/plans/create-a-plan-to-fizzy-ocean.md`),
  each with one fresh review, repairs confirmed:
  - SF1 (P0.2–3): structure first; a failed run keeps it.
  - P0.4: "Partial map" for every limit; unmapped languages named.
  - P0.5: an analyzer's crash costs only its part; gates fail on one.
  - P0.6: an unreadable map is said once, downloaded once.
  - P0.7: OS and editor clutter never part of a map.
  - P0.8: map progress (phase, files, elapsed, queue) and Cancel.
  - P0.9: map-run records and Help → Save Diagnostics… (maps opt-in).
  - P0.10: `verify.sh` tiers and a hosted fast gate (not yet pushed).
  - P0.11: release scripts in `scripts/release/`.
  - P0.13: runs the runtime starts on its own keep an unchanged map.
  - P0.14–15: sparse checkouts map; large unused files aren't read.
  - P0.17: the upgrade tests build their old runtime from history.
  - P0.18: this file trimmed, its history in HISTORY.md.
  - P0.16: layout fallbacks logged; a helper failure retried, a scene's
    kept; saves coalesced and closed at shutdown; the visible project first.
  - P0.12: over 250,000 files a map of the 250,000 that rank first (none
    past 1,000,000); folder groups stop at a depth that fits.
  - OS2: Merge's filter check on Git 2.39; the coordinator harness's
    flake fixed.
- **Phase 1 of the plan, the live whole map,** each with one fresh review,
  repairs confirmed:
  - LM1: the code graph's store (`codegraph.sqlite3`: a base and per-task
    overlays, a canonical dump).
  - LM2: the indexer child builds each project's base (file digests) from
    its newest map, resuming, skipping unchanged files by stamp, paused
    while a map runs; `activity.read` `codegraph`.
  - LM3a: each file's owner (the map's ownership rule), language and
    lines; an extractor bump never trusts old rows; recycling measures the
    physical footprint.
  - LM3b: JavaScript/TypeScript and Python import edges, unresolved ones
    kept with their reason; parse results cached by digest and runtime
    build, in committed batches; partial only for limits on own code.
  - LM6: `project.map.files` (columns in owner, folder, name order, paged
    under 6 MiB of JSON, by revision) and `project.map.edges` (by file
    index, linear in its owners); capability `whole_map_v1`; Swift
    decoders. The revision moves only when a file or its edges change.
  - LM7a: the whole scene in Core (`level = .whole`): every overview card a
    group of frames sized by their files (bins F0–F9), titles distinct by
    path, packed by `WholeSceneLayout` (corpus ratios 0.95–1.35); other
    scenes byte-identical.
  - LM7b: the app's Whole map button. Frames are drawn with titles and
    file counts. A drill is a camera move onto a frame (Back, breadcrumbs,
    Home, Return, the outline), and Fit shows everything. The camera
    follows only the project it was aimed at. Two repairs were confirmed.
  - LM8a: a shown whole map reads `project.map.files` page by page (the
    activity feed's `codegraph` statuses say when). It is sized by every
    file each owner holds. A failed read retries with backoff, and a moved
    base is `invalid_cursor` from the runtime. The repair was confirmed.
  - LM8b: files as tiles in their owners' frames. The cost follows what is
    on screen (row strips clipped to the columns, so gaps show the frame).
    A click picks a file from 6 pt, and a double-click opens it. The repair
    was confirmed.
  - LM8c: a tile's file after a rest on it, folder bands, and folder names
    and then file names up close (120 a redraw, nearest the centre). The
    repair was confirmed.
  - LM8d: import edges among the frames in view, once the camera rests (a
    glide is waited out). `project.map.edges` takes owner lists of 1–64,
    with first indexes from one grouped pass. The repair was confirmed.
  - LM3c: Go, Rust and Swift edges in the code graph. Go and Rust parse on
    the code graph's time. Go keeps up to 250,000 file pairs, measured at
    about 0.9 KB each. A panicking analyzer costs only its language. Two
    repairs were confirmed.
  - LM4: each task's worktree changes reach the indexer as deltas (1 s
    quiet, 3 s cap, 64 paths; re-lists on gaps, Git operations, Git panel
    writes, new bases, and every 10 s while the Git status sampler is
    blind). Ended tasks are followed for saves, after a restart too. Drops
    are kept until confirmed. The child only acknowledges deltas. The
    repair was confirmed.
  - LM5a: each task's overlay in the code graph from its deltas (`added`,
    `modified`, `deleted` against the base; reverts remove rows),
    `project.map.live`, capability `whole_map_live_v1`. Deltas run while a
    build is paused. Listings are lenient and capped. Stores stay open. The
    reply is under 6 MiB. Clutter and nested repositories are no part of an
    overlay. An unreadable path costs only itself (limited). Two repairs
    were confirmed.
  - LM9a: each task's changed files lit on the whole map in its agent's
    colour (a deleted file outlined). Reads follow the `overlays` count,
    with lookups by hash, marks built off the main actor, paths grown in
    place, and a retry backoff. Two repairs were confirmed.
  - LM5b: each task's changed JS, TS and Python files carry the import
    edges of its view (the base without what it changed, plus what it
    added). They are what a base built from the worktree would give them.
    - Configuration is followed through `extends` and `references`.
    - Changed files' parses are kept in the child by path and digest: 1,024
      changed files cost 1.4 s once, then about 27 ms a delta. Reads are
      fingerprinted by their own bytes.
    - A new base leaves rows `stale` until the relist that follows
      (`project.map.live` counts them).
    - The repair was confirmed. The design study is `build/LM5b/design.md`.
  - LM9b: on the whole map, each agent's token stands on the tile of the
    file it last touched, which glows in its colour while the touch is live.
    The minors' repair was confirmed.
  - LM5c: the same edges for Go, Rust and Swift files. Context files (every
    file of the language) are read in a context form, without their own
    imports, `use`s or type references.
    - Context parses missing from the base's cache are kept in the child,
      and at most 512 are parsed afresh a delta (`overlay_edges_deferred`).
    - Nothing resolves while a base builds, and a delta resolves only the
      languages it touched.
    - About 13 ms a delta at 10,000 Go files. The repair was confirmed.
  - LM5d: `project.map.live_edges` (capability `whole_map_live_edges_v1`)
    serves a task's resolved overlay edges, page by page with interned
    paths, counted as JSON escapes them. Core decodes it
    (`WholeMapLiveEdges`) and counts it against the client's inspection
    slots; nothing in the app reads it yet (CO1–CO2). The repair was
    confirmed.
  - LMF1 (from LM5c's review): `setup.cfg` and `.cargo/config(.toml)` wake
    their language, and a path appearing or going in the view (an
    `App.vue`, a link) wakes the web analysis. The repair was confirmed.
  - LM10a: each file's definitions in the code graph (`atlas-syntax`'s
    `symbols`, from the grammars' `tags.scm`), the base's and each task's
    own, read by `project.map.symbols` (capability `map_symbols_v1`).
    - Schema 5 adds the tables to a schema 4 code graph in place.
    - The base's pass is the indexer child's own work after `base_done`,
      sent to each new child until `symbols_done`.
    - Only definition patterns run, with no doc-comment parts, and a file
      stops at 2 s.
    - A read whose symbols aren't made for the file's content says
      `pending`; `limited` says what cut them.
    - A definition's digest leaves out those inside it.
    - The repair of three majors was confirmed.
  - LM10b: a task's added, modified and removed definitions against the
    base (`session.symbol_changes`, capability `session_symbols_v1`).
    - Matched by text first, then by name and kind in order.
    - Files pending or limited on either side aren't compared.
    - The repair of four majors was confirmed. Two of them, a file deleted
      outright and a version bump, were fixed in LM10a's repair.
- **Phase 5, the platform:**
  - EN2: map publications of schema version 2 are read by both decoders,
    with their unknown fields and values kept and hashed. Writers still
    write version 1.
    - The runtime serves a version 2 publication as its tree, and the app
      keeps the reassembled tree.
    - Every key is a lowercase identifier. Each record, and the header, is
      at most 256 KiB.
    - The vectors come from `architecture_vectors.py`, checked against
      `docs/architecture-publication.schema.json`. `docs/SCENE.md` is new.
    - Two repairs were confirmed: the app couldn't receive version 2
      publications, then their header was unbounded.
  - EN3b: file types in one table (`atlas_syntax::filetypes`). It is used
    by the structure tier's language note and source counts, the code
    graph's own-code test and the symbols. Sets that differ on purpose keep
    theirs and say so.
  - EN3d: the app's analyzer names are generated from the runtime's table
    (`names.rs` and `scripts/generate_analyzer_names.py`, checked in
    `verify.sh fast`).
  - EN3e: `Package.swift` manifests are read within a count and byte budget
    (2,000 manifests, 16 MiB, 1 MiB each), not the clock.
    `SWIFTPM_VERSION` 2. The repair (the version bump) was confirmed.
  - All three keep publications' meaning: the oracle dumps' 56 semantic
    revisions are equal.
  - FU3: merge orders by project name; the footprint says when only the
    first 10,000 files were grouped (`files_limit`, its own field) and reads
    "+N or more" for a next page; the render probe's failure line names its
    cases and the load. The repair (`truncated` also meant 100 files a
    system) was confirmed.
  - FU2: in the Coordination popover, a conflict path the task deleted reads
    "deleted in this task" instead of opening a missing file. Confirmed.
  - FU1: every full-tier adapter's panic is unit-tested, the
    shared-definitions budget is split equally by task, and a cut count
    reads "at least" on the row, hover card and popover. The repair (two
    views missed it) was confirmed.
  - P1.14a: the legacy `project.map` method is removed, with its capability,
    `code_map::index` and Core's `ProjectMap`. No app ever called it. The
    review was confirmed.
  - P1.13f: the canvas's lookups (kinds, frames and edges by id, the group
    nodes) are built once with each laid-out scene, not on every drawing
    pass. Confirmed. Follow-ups:
    - the per-pass agent overlays (`overlaySessions`, `liveTiles`, about
      0.35 ms) need their inputs' revisions to be memoized;
    - the whole map's non-group frames could be precomputed like the groups;
    - a few event-time linear scans could use the new lookups.
  - EN3a: the full tier's 14 adapters are one table (`FULL_TIER`).
    - Publications are byte-identical: the 56 oracle-case dumps match, and
      the review's 16,218 comparisons over budget cuts, dropped layers and
      every panic hook matched too.
    - Confirmed with minors.
- **Phase 2, coordination:**
  - CO6: where tasks changed the same definitions. A pair of running tasks
    lists the definitions both changed in the files they share.
    - Definitions are named by their container (`A.__init__`, `Foo.new`,
      Go's receiver, a Swift extension's type; `symbols-3`, schema 6).
    - The rows, the hover card and the Coordination popover say them before
      shared files.
    - At most 500,000 definitions are compared a read; a forecast's read
      skips them.
    - The repair of three majors was confirmed (same-name methods of
      different types, removals named from another class, no budget).
  - CO1: where tasks' changes meet. Pairs of tasks that changed a same path
    and `delete_modify` warnings (both tasks) come from their overlays.
    - `activity.read`'s `coordination` counts the live tasks' (the child
      counts after each changing delta).
    - `project.coordination.read` (capability `coordination_v1`) gives them
      in full, within 1 MiB, the tasks at most half.
    - The shared paths equal the app's own overlaps on the same base.
    - The repair was confirmed.
  - CO2: dependency overlap. A file one task changed that imports, to depth
    2 (3 at most), a file another changed, in its own view, with the
    shortest chain (`a_depends`, `b_depends`, `top`).
    - Every changed file's walk runs forwards one level at a time, so a cut
      (10,000 files a walk, 2,000,000 edges a read, live tasks first) loses
      only the deepest level.
    - The slowest read measured is 0.97 s (10 tasks × 5,000 files); dense
      Go-like graphs read in 0.2 s at depth 3.
    - Two repairs were confirmed (a budget that starved later pairs, then
      later dependents at depth 3).
  - RB1–RB2: the code graph child.
    - Memory is checked after deltas too, except while a base is due.
    - After each base, overlays of tasks Noon no longer has, or whose
      workspace a cleanup removed, are swept (`retain`), and the counts come
      with the base, so a restart or a late-followed project has them.
    - The build hands its store back (no second `quick_check`).
    - Both reviews were confirmed with minors only.
  - CO4a: the app reads `project.coordination.read` when a project's
    revision or base moves while it has two tasks: at most every 3 s, one
    read at a time, failures backed off.
    - A task's row says the most serious in amber ("Deleted a file Codex
      changed", "2 files also changed by Codex", "Imports changes by
      Codex"), all of them in its help.
    - The agent's hover card lists the warnings' files and up to two import
      chains.
    - The app keeps its own per-file overlaps for shared files: they follow
      the checkout and aren't capped at 16 paths a pair (the plan had the
      runtime's replace them).
    - The repair was confirmed (warnings lost after a restart, fixed by
      RB1's counts).
  - CO4b: on the map, tokens of tasks whose changes meet are linked in
    amber, with the shared files' count at the middle (solid, with a warning
    glyph, for a delete/modify).
    - On the whole map, a tile two tasks marked is ringed (dashed, over a
      dark halo, apart from a selection's solid square), and its frame's
      border is dashed amber.
    - Notes are built once per change. The repair was confirmed (the ring
      looked like a selection).
  - CO3: merge forecasts. Each live task's state (its HEAD plus its changed
    files as they are now) becomes a commit through a private index, and
    `merge-tree` forecasts live pairs that meet and each task against the
    project's branch (`project.coordination.read`'s `forecast` and
    `target_forecast`, capability `coordination_forecast_v1`).
    - Everything a forecast writes goes to a private object store, with the
      repository's as an alternate. The private index writes nothing
      beside the agent's, and Git through `GitReader` is never the task's
      own operation. A merge driver, a partial clone or a filtered file
      makes it unavailable.
    - The test checks each forecast against a real `git merge`, the agents'
      indexes byte-identical (a stat-dirty file and a split index
      included), and the user's object count unchanged.
    - Two repairs were confirmed (objects in the user's store, a split
      index written into the agent's gitdir, memoized commits for another
      state; then porcelain `diff` refreshing the agent's index).
  - CO5: the app shows the forecasts. Predicted conflicts come first on a
    task's row and card and make a map link solid. The task's status bar
    has a Coordination popover (the forecast into the branch, then each
    other task: its forecast with Open links, shared files, delete/modify,
    import chains). The merge line adds the forecast with uncommitted
    changes.
    - A finished forecast moves `activity.read`'s `forecasts`, so it is
      read again (the review's major), and one task's forecast is read too.
      The repair was confirmed.
  - CO7: merge-order advice (`project.coordination.read`'s `merge_order`):
    the largest set of running tasks that merge cleanly into the branch and
    with each other first, then the others by fewest predicted conflicts,
    shown in the task's Coordination popover. The repair was confirmed
    (ended tasks kept a frozen order).
  - RB3: the coordination counts start from the live tasks (11 ms with 18
    ended tasks sharing 10,000 paths, was 130 ms); a counting error is
    logged; a row inside a folder that became a nested repository goes,
    unless the base tracks that folder (the repair: Git still lists its
    changes); a held edge note is logged once. The repair was confirmed.
  - ND4: a task's footprint by system (`session.footprint`): its changed
    files grouped by the system owning them (an added file takes its nearest
    folder's), shown in its Changes tab ("Runtime 12 · Core 3 · +2 more",
    each selecting the system on the map). The repair was confirmed (a
    failed read looped; a second file in a new folder lost its system; the
    read lagged the overlay).
  - ND1: the suggested merge order under the running tasks in the Tasks
    list, and as the first part of the project's Repository pane list. Two
    repairs were confirmed (it overflowed a short pane, then was squeezed to
    its label).
  - EN1: the parsers in their own crate, `atlas-syntax` (`Runtime/syntax`),
    the three cycles broken through `common.rs` and `paths.rs`; the gates
    run `--workspace`. Confirmed with minors only.
  - LM11: the whole map's tile render probe (`measure_tile_render.sh`, in
    `verify.sh app`), at 10,000 and 100,000 files and four zooms, 2×.
    - The worst p95 is 6.05 ms on this idle Mac (8 ms budget). It warns past
      8 ms, and fails past 24 ms or when a case draws nothing; `--strict`
      fails at 8 ms.
    - The tile drawing moved unchanged into `WholeMapTileDrawing`. Two
      repairs were confirmed (it drew at 1× with a case empty; a busy Mac
      failed it).
- **RID1 (the user's app, November 5):** after a restart, macOS gave the
  Data volume another device number (…230 became …232), and every project
  read as "replaced".
  - A directory is now the same while its path and inode are; the device
    number is information only.
  - That applies in Atlas (project and workspace bindings, owner intents,
    cleanup journals and restores) and in ISO-Framework (`0cb6ee8`,
    `117b573`, pushed to its `main` with the user's go-ahead).
  - `test_repository_renumbering.py` shifts every stored device number and
    checks the map, merge, a new task, Resume, cleanup before and after,
    and Finish. A real replacement and a mounted volume are still refused.
  - Two reviews; both repairs were confirmed.
- **CI (November 5):** the fast gate runs on pull requests and by hand only
  (the user's decision, after GitHub stopped starting jobs at the spending
  limit), not on pushes: macOS minutes count ten times on a private
  repository, and the local gate runs before every merge. The runtime tier is a manual workflow (`runtime.yml`), not
  yet run.
- The shell-trace test (`claims_match_what_bash_and_zsh_actually_ran`) tries
  each shell up to three times, because a background job's error can split
  zsh's trace line (it failed about 1 run in 20). Its review was confirmed.
- A flaky test fixed: `test_codegraph_job.py`'s owner test now holds the
  map's change watcher off and waits out the racy window (16 of 16; 1 in 8
  failed before). Its review was confirmed.
- CI1: the hosted fast gate's first runs on GitHub's `macos-15` (Git
  2.39.5) failed on two Rust tests that assumed this Mac:
  - `check-attr --source` is now asked only where Git has it, in both
    loops of the filter test;
  - the shell-reads test drains every 2 ms, not 10. The loss the runner
    showed (5 of 65) is designed, and is in the provider contract's gaps.
  - The gate passed on `8b30fa9` (513 Rust tests). Git 2.39's fallback
    reads the sparse case right, so the macOS 14 path is fine. One review
    blocker (the second loop) was repaired and confirmed.
- **The roadmap's item 1, real agents and truthful presence** (November 5),
  each with one fresh review, repairs confirmed:
  - AG-R1: `verify.sh agents` (opt-in, `ATLAS_REAL_AGENTS=1`) runs the
    installed Claude Code (2.1.318) and Codex (0.166.0) through a private
    runtime as the app does: a task, its states and activity, Stop with a
    background command, Resume into a next prompt; transcripts in
    `build/Agents/<run>/`. Typing is kept from changing the machine
    (stand-in package managers, Esc on update offers, prompts only on a
    quiet screen). An early version's stray Enter updated the user's Codex
    from 0.162.1 to 0.166.0 (the hooks check passes on it). What it found is
    AG-R4 below.
  - AG-R2: each task's last touched file is kept by the runtime
    (`last_touches` in the snapshot), so a quiet agent keeps its place after
    the journal lets its records go, and after a restart.
  - AG-R3: a terminal task's Working comes from the runtime (`busy`: a write
    while its terminal prints, both within 5 s), on the row and the token,
    wherever the project is shown; the user's own save doesn't count.
  - AG-R4a: Noon's Codex hooks are the same for every runtime build
    (`"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event`), so builds from it on
    share one trust; switching with an earlier build (the installed Noon.app
    until a release has it) asks each time.
  - AG-R4b: "Waiting for Claude" or "Waiting for Codex", with where to look
    (the folder's or the hooks' trust, or the next prompt) in the tooltip,
    the agent's card, VoiceOver and Help; the tier checks the write reaches
    the map.
  - AG-R4c: `check_claude_hooks_installed.py`, the installed Claude Code
    checked through Noon's runtime with a stand-in model, no account, none of
    the user's variables or settings. It covers ready, working, a Read, an
    approval (denied) and review; the interactive terminal, the trust dialog and Needs
    input stay `verify.sh agents`'. All seven pass on 2.1.318.
- **The roadmap's item 3 begun, truthful under load:**
  - SK2b: tasks started together on a large repository all get their turn.
    - A queued start waits up to 10 minutes for the project's lock (was 40 s:
      3 of 8 failed on 100,000 files). The 45 s deadline counts from when
      the checkout holds the lock, so a task still fails at the lock, never
      partway through.
    - Stop ends a task waiting its turn at once, and its agent never starts,
      also after the lock frees. A burst of controls meanwhile can't end the
      task or the runtime. A supervisor that ends before its agent fails the
      task, never the runtime.
    - A task whose creator found the lock held says so where its terminal
      will be (the snapshot's `queued`): "Waiting its turn: another
      workspace, a merge or a cleanup is using the repository…".
    - Its repairs were confirmed (two for the queue, one for the text).
  - TR1a: what the coordination's pair cut leaves out is said (`pairs_unlisted`,
    `unlisted_live` with their forecasts, which the merge order now uses),
    dropped warnings still warn, and the import walk's cut is said.
  - TR1b: each task's changed files whose imports weren't resolved (past a
    delta's 1,024, deferred, an analyzer failed, or while a base builds) are
    counted per language in the code graph (schema 7) and said on its row,
    card and popover, and to the tasks it may meet.
  - SK1: the soak tier (`scripts/soak.py`, `verify.sh soak`). It runs the
    release runtime on a synthetic project, with stand-in agents writing,
    committing and switching branches, and the app's polling.
    - It measures each task's overlay latency (open-loop markers), the
      requests, the runtime's and the indexer's memory and restarts,
      forecasts, and status-exact convergence after the writers stop.
    - **The realistic profile, the release gate (20,000 files, 3 agents,
      15 minutes), passed on `main` once** (`build/Soak/sk1-realistic/`). It
      can fail intermittently until SK2c: a 1.5-minute run, `build/Soak/dev6/`,
      left 2 deleted markers in their overlays. The run used the script
      before its final review fix (the convergence's expected statuses; that
      run converged, so its numbers hold). The run's numbers:
      - overlay p95 4.4–4.5 s per task, no timeouts;
      - snapshot p95 8 ms, Changes p95 0.38 s;
      - runtime 24 MiB and indexer 97 MiB, flat, no restarts;
      - 71 forecast changes, converged in 0.2 s, no errors.
    - The stress profile (100,000 × 8 × 30 minutes) is SK2a's comparison
      (Next).
- **EM0 (November 6):** `scripts/measure_codegraph_density.py` measures how
  much of a repository the code graph connects, through a private runtime
  (`build/Density/`: this repository 3 resolved file edges in 840 files;
  excalidraw 3,120; ripgrep 0). Measurement tooling, no gate runs it, no
  review.
- **Pushed as we go** (the user's instruction, November 4, AGENTS.md):
  `origin/main` equals `main`.

## Next

**Priorities (Fable 5.1, November 6, 2026; the user asked for a review of
the direction after seeing this repository's map unchanged).** Measured that
day with `scripts/measure_codegraph_density.py` (EM0, `build/Density/`): the
code graph connects JavaScript and TypeScript well (excalidraw: 3,120
resolved file edges, 460 of 684 TypeScript files, 291 connected system pairs)
and packaged Python (the FastAPI template: 75), but **this repository gets 3
file edges** (Swift 3 of 274 files, Rust 0 of 114, its scripts 0 of 77, no
system pair connected), ripgrep 0 of 110, Online Boutique 0 in five
languages (Go included), and cal.com, a TypeScript monorepo of 7,702 files,
369 edges and 86 connected pairs among 943 systems (imports of workspace
packages aren't resolved). Permissive rules would give
about 540 Swift, 350 Rust and 126 script pairs here, and 118 on ripgrep
(estimated by identifier and module matching). The map's visible promise
fails on the user's own repository, and on every Swift or Rust one, because
the code analyzers publish an import only when its whole chain is proven;
and the whole map draws no connection at the fit zoom (LM8d draws them only
among frames in view whose tiles are 10 pt or more). So the order changes:
connections first, then the one-screen view, then breadth. Each ticket: a
branch, checks, one fresh review (an opus-or-stronger subagent for tagged
tickets), merge, push, Play.

1. **SK2a (paused, below): finish it** in its worktree while the map work
   begins (AGENTS.md: the next task may be built while one is in review).
   The repair is written; its gate, one confirmation and the two soaks are
   left. **[Opus 5.5 or Fable 5.1, high+]**
2. **The engine: connections where there are none.** One ticket a language,
   each measured before and after with EM0 on this repository and the corpus
   (`build/SM17/repos`), with a target of most source files of the language
   holding at least one resolved edge and every unresolved import counted by
   reason. Needs the user's answer on `likely` connections (Waiting).
   - **SW1, Swift references [Opus 5.5 or Fable 5.1, high+]:** an identifier
     that names a unique top-level type declared in the same module, or in a
     local module the file imports, is a `likely` edge (today only explicit
     annotations, inheritance and extensions count, inside one module).
     Ambiguous names are counted, never guessed. `swiftrefs` (SM23) shares
     the analyzer, so the publications' parity (`run_architecture_oracles.py`)
     holds or the adapter's version moves.
   - **RS1, Rust, re-scoped [Opus 5.5 or Fable 5.1, high+]:** `mod x;`,
     `use crate::`, `super::`, `self::` and qualified paths resolve to files
     (`exact`); grouped and glob `use`s are expanded; a `[workspace]`
     section, a `build.rs`, attributes and `cfg` no longer withhold the crate
     (both branches kept, `likely`); typical `Cargo.toml` sections are
     accepted. Oracle: a dozen known ripgrep edges by hand.
   - **PY1, scripts:** a bare import from a folder that isn't a package
     resolves to a sibling file (`likely`), as Python's own path rule does;
     `pyimports` shares the analyzer (parity, or a version).
   - **TS1, workspace packages:** a bare import of a workspace package
     (`@calcom/lib`, through `package.json` `exports` and the workspace's
     members) resolves to its files (cal.com: `web_workspace_dependency_unsupported`
     and `web_package_exports_unsupported` are most of its unresolved
     imports). `webimports` shares the analyzer (parity, or a version).
   - **GO1 (below) [Opus 5.5 or Fable 5.1, high+]**, after MAP1–MAP2 unless
     a Go repository is what the user tests next.
3. **MAP1, connections at every zoom of the whole map [Opus 5.5 or Fable
   5.1, high+]:** at fit and mid zoom, bundled connections between groups and
   between frames (count and confidence from a new `project.map.edge_summary`:
   owner-pair and folder-pair counts over the resolved edges, split by
   confidence, one query, paged); file-to-file lines from 10 pt as today;
   `likely` dashed; a legend; the unresolved counts per language in the
   coverage (ⓘ) and the banner. Hovering a group or frame brightens its
   bundles.
4. **MAP2, a stable, connectivity-aware layout for the whole map [Opus 5.5
   or Fable 5.1, high+]:** groups placed so connected ones are near (a seeded
   stress layout over the group graph weighted by MAP1's counts, sizes kept),
   the same for the same input, and anchored to the previous geometry across
   generations so nothing jumps; frames inside a group likewise; the render
   probe (LM11) and `measure_architecture_layout.swift` extended.
5. **MAP3, the whole map is the map (the user's decision, Waiting):** a
   project opens on the whole map at fit; the card overview becomes the
   Structure lens (manifest-declared relations) and the inspector's detail.
   Find, the outline, drills and the agents' tokens keep working on it.
6. **CG5 [Opus 5.5 or Fable 5.1, high+]:** the overview's connections come
   from the code graph (owner to owner, with confidence), so both views
   agree; `webimports`, `pyimports` and `swiftrefs` retire once the oracle
   corpus agrees (a version bump in the same ticket).
7. **JV1, then KT1:** Java and Kotlin, the user's first languages (the
   roadmap's item 2: the grammar in `atlas-syntax`, a structure-tier package
   adapter for Gradle and Maven, code-graph edges, an oracle case each).
8. **MAP4, communities (later):** a lens colouring groups by connectivity
   clusters (Louvain or Leiden over MAP1's counts) and naming hub files, as
   graph tools do; it moves nothing.
9. **Reliability, interleaved** (one after SW1+RS1, one after MAP1+MAP2):
   SK2c (below), then [FOLLOW_UPS.md](FOLLOW_UPS.md), under the rule that a
   minor gets a ticket or a Known-limits line within its week.

- **The roadmap (approved November 5):** `~/.claude/plans/abstract-sleeping-dragonfly.md`,
  three items: real agents and truthful presence (landed; AG1–AG2 wait for
  AG0), one code engine for every language (item 2 above, widened), truthful
  under load (TR1 landed, SK1 landed, SK2a–SK2c above). Small: MT1 a file-size
  ratchet in `verify.sh fast`; P1.13a one capability table, with the first
  ticket that adds a capability. Still the user's: whether Noon records
  Claude's folder trust for its own task workspaces (AG-R4b says what to
  press).
- **Decisions (Fable 5.1, November 5–6, 2026):**
  - **Order:** the priorities above (November 6) replace November 5's
    evening order (SK2c, GO1, CG5, RS1 after SK2a): the user's own
    repository is Swift and Rust, where the map has no connections, so the
    engine's Swift and Rust come first and GO1 follows the one-screen view.
    The user may veto.
  - **The release gate is the realistic soak** (`verify.sh soak`: 20,000
    files, 3 agents, 15 minutes, what the first users run). The stress
    profile (`--profile stress`: 100,000 × 8 × 30 min) is reported in State,
    never required for v1.
  - **Model tags** (AGENTS.md's model check): the tickets marked
    **[Opus 5.5 or Fable 5.1, high+]** need that model, and their fresh
    review runs on an opus-or-stronger subagent (`Agent` with
    `model: opus`). A weaker session warns before taking them and does the
    untagged work meanwhile. Untagged: PY1, EM0's follow-ups, checklist and
    docs.
  - **The user's hands-on run** (one real Claude task and one real Codex
    task in Play, the checklist's new rows) is the highest-value unblocked
    step: nothing from November 5 has been seen by a human.
- **In progress (November 5–6, 2026):** SK1, SK2b and AG-R4c landed
  (State). Left:
  1. **Paused (November 6, 2026): SK2a, overlays under load [Opus 5.5 or
     Fable 5.1, high+; the user's "continue" taken as the override].**
     Branch `sk2a-delta-latency` in `~/Developer/atlas-sk2a`. The commit
     `cb46003` is SK2a rebased onto `main` 3b34466; the repair is uncommitted.
     - The change (`cb46003`): small deltas ahead of relists, the Git status
       sampler paced by its cost (`Pace`), blind relists backed off, no
       relist for a commit, a slow-delta log.
     - Passed on `cb46003` (`build/SK2a/rebased/`): fmt, clippy, the Rust
       gate, and `test_git_activity`, `test_coordination_triggers`,
       `test_codegraph_overlay`, `test_workspace_watch`, `test_codegraph_job`,
       `test_runtime`, `test_last_touch` and `test_terminal_busy`, plus the
       Debug build.
     - Its review (an Opus subagent) found 3 majors. This chat wrote the
       repair, uncommitted; its commit message is drafted in the session
       scratchpad (`sk2a-repair-msg.txt`, rewrite it if lost):
       - `coordination/triggers.rs`:
         - a commit and a failed listing ask for a listing at the task's
           pace (`Meaning::Paced`, `Live::wanted`; `Finished::{Done,
           Unlisted, Lost}` replaces the `delivered` bool);
         - the watcher's `unavailable` lists the task at once, and at its
           pace while it stays unavailable (`watch_blind`);
         - the pace is capped at `MAX_PACE` 60 s, and `first_at` is set
           wherever `first` is;
         - 4 new tests, and the backoff test rescaled to a 10 s cost.
       - `codegraph/indexer.rs`: `Finished` from `listing_failed`; `slow`
         is pruned on `forget`.
       - `inspection.rs`: `Cancellable`. `git_activity.rs`: the sampler runs
         in it, and `Observer::drop` cancels it, so a slow `git status` ends
         at once. The first `Pace` deadline is 10 s. Two tests: a stop ends
         a 30 s sample in under 1 s, its process group gone; a 5.5 s command
         passes with `whole_deadline`.
       - `review.rs`: `GitReader::command_limit` and `whole_deadline()`, used
         only by the sampler.
       - `server.rs` (the reap comment), `index_main.rs` (queue-order
         comments), `docs/PROTOCOL.md` (the observer's pacing and stop),
         `docs/ARCHITECTURE.md` (paced listings, the queue order, the slow
         log).
     - Passed on the repair: fmt, clippy, and the unit tests
       `coordination::triggers`, `git_activity`, `codegraph::index_main` and
       `inspection`.
     - Stopped by the pause, so not run: the full Rust gate, the nine Python
       suites (the eight above plus `test_terminal_shutdown`) and the Debug
       build (`build/SK2a/repair/` holds partial logs).
     - **To resume:**
       1. rerun that gate;
       2. commit with the drafted message;
       3. send the repair to the SK2a reviewer (an Opus subagent) for
          confirmation;
       4. build the release runtime, then run both soak profiles with
          `ATLAS_RUNTIME` set to it, compared with `build/Soak/sk1-realistic/`
          and `build/Soak/sk1-stress/`;
       5. merge, push, update Play.
     - The stress baseline on `main` (`build/Soak/sk1-stress/`, November 5;
       load up to 124 on 18 cores, `inconclusive_load`):
       - seen markers p50 33 s, p95 58 s, every task alike;
       - 1,664 markers (about 60 %) not seen within 60 s;
       - not converged 65 s after the writers stopped;
       - Changes p95 3.6 s;
       - memory flat, no restarts;
       - 22 of 28 forecast pairs unavailable at the end.
  2. **Findings to ticket after it:**
     - **SK2c [Opus 5.5 or Fable 5.1, high+]:** the workspace watcher drops
       deletions (`workspace_watch.rs`, "never reads, metadata or
       deletions"). So a file created and deleted between two Git status
       samples stays "added" in its task's overlay until a relist.
       `build/Soak/dev6/report.json` shows 2 markers left after the writers
       stopped. Removals should reach the code graph's delta tracker
       (`LiveSet`) without going into the activity journal (the map's
       touches stay writes).
     - **GO1, the Go analyzer on real large repositories [Opus 5.5 or
       Fable 5.1, high+].** Mapping kubernetes (31,435 files, 17,904 Go;
       `build/SM17/repos/kubernetes`) on November 5 gave 2,415 systems and
       no connections, and a code graph of 25 import edges, none resolved.
       Read in `syntax/src/go_index.rs`:
       - its `go.mod` has `godebug default=go1.27`, an unknown directive:
         the module's configuration is withheld
         (`go_configuration_unsupported`), so every import fails;
       - it has 34 `replace k8s.io/x => ./staging/src/k8s.io/x`, all local
         paths: replacements are withheld too, though these are exactly the
         in-repository modules;
       - its 61 MB `vendor/` counts against the 32 MiB scan budget
         (`go_scan_budget`, 2,880 files withheld) though vendored inputs are
         withheld anyway.

       The ticket: ignore directives that don't affect resolution (`godebug`,
       `toolchain`, `retract`, `tool`); resolve local-path `replace`s within
       the repository; leave `vendor/` out of the scan budget; then measure
       kubernetes (edges resolved, time, memory) and scale the budget with
       the repository if it still cuts. The map's publications must stay
       byte-identical (`run_architecture_oracles.py` parity: the Go analyzer
       also serves the structure tier's notes; a version bump if its output
       changes). Then CG5 draws these edges on the systems map.

  After them, the priorities above. A note for SK1: 190 live pairs at 0.5 s
  each pass the forecaster's 60 s deadline, so late pairs read `merge_failed`
  until a later round. Everything the reviews found and no ticket holds is in
  [FOLLOW_UPS.md](FOLLOW_UPS.md), kept whole. Phase 3 (AG1 onward) and
  ND2–ND3 wait for the user's MCP trust spike (AG0).

**Next release:** raise `CURRENT_PROJECT_VERSION` (Sparkle compares it;
0.1.0 is build 1) and `MARKETING_VERSION`, build a candidate from
`scripts/release/candidate.sh --rc <n> --source ~/Developer/atlas-rc` (P0.11), the source a temporary worktree at the candidate commit (`git worktree add ~/Developer/atlas-rc <commit>`, removed afterwards; copy the previous candidate's `old-runtimes/` into `build/RC<n>/` and add the last release's runtime),
regression, notarize, `scripts/make-appcast.sh` (its appcast holds one
item, the new one), then a new GitHub release with `Noon.zip` and
`appcast.xml` as its only assets, and the site's version and checksum
(thenoonlight README). Installed copies find it through
`releases/latest/download/appcast.xml`. Run `scripts/check-minimum-os.sh
<app>` on the candidate (exit 0 at 14.0). The first release with macOS 14
(OS1) also changes, on the user's "publish": the site (`index.html`: the
JSON-LD `operatingSystem`, the version line, the "Why macOS 27?" FAQ, the
"macOS 27+" chip), the cask (`tools/homebrew-noon/Casks/noon.rb`
`depends_on macos: ">= :sonoma"` and its README) and the `noon-releases`
README; its release notes say macOS 14 or later.

Open:
1. **User acceptance** of the published build: the first real Claude
   Code and Codex tasks and the checklist (below), and the first real
   update once 0.1.1 exists. Installing Noon.app beside an old Atlas.app
   gives two apps with one bundle id: remove Atlas.app first.
2. Done October 29 at the user's instruction: the Homebrew tap
   `snehith01001110/homebrew-noon` is public (`brew audit --cask --online
   --strict` exit 0; `brew fetch` checks RC10's SHA), the page shows
   `brew install --cask snehith01001110/noon/noon`, and the old remote
   branches are deleted (theNoonLight's 19, the 7 unmerged tagged
   `archive/<name>`; `atlas`'s `claude/am-sprint`). Each release also
   updates the cask (thenoonlight README).

## Waiting on the user

- **The map's direction (November 6, from the review you asked for):**
  1. **The order in Next** (SW1, RS1, PY1, TS1, MAP1, MAP2, then CG5, GO1,
     JV1, KT1, with SK2a finished alongside): veto or reorder.
  2. **`likely` connections:** may the analyzers add connections from name
     and module matching, drawn dashed and counted apart, never passed off as
     exact? Recommended yes: a Swift repository showing 3 connections is less
     truthful than one showing 540 dashed ones. Coordination's import chains
     would say when they rest on a likely edge.
  3. **MAP3:** should a project open on the whole map at fit, with the card
     overview as its Structure lens? Recommended yes, once MAP1–MAP2 land.
  4. **Test repositories:** keep this one (the hard case, and your own code)
     and add `build/SM17/repos/excalidraw` beside it to see the map where the
     engine already works (291 connected system pairs today).
- **In this order (the roadmap's list):**
  1. **Move `noon-sparkle-key.txt` out of the repository root** to offline
     storage and back it up. It is excluded only by `.git/info/exclude`,
     which a fresh clone doesn't have, while `main` is pushed after every
     merge.
  2. **AG0, ten minutes:** Claude Code once with a stub MCP server declared in
     `--plugin-dir`'s `.mcp.json`, Codex once with `-c mcp_servers.*`; note
     whether a prompt appears. It chooses how Phase 3 installs.
  3. **GitHub Actions billing**, so the hosted gate runs when asked.
  4. **The hands-on run**, once AG-R1 lands: on a clean Mac, the published
     build, a disposable repository, one real Claude Code task and one real
     Codex task editing the same file at once, and the checklist's rows
     (trust prompts, approvals, Stop, Resume, Changes, Merge, the amber link,
     the forecast). Each finding becomes a ticket.
- **P1.14b–c, removing the legacy graph:** still a decision. It removes the
  new-task sheet's area picker (used while a project has no map yet) and the
  legacy area inspector; the legacy graph's types are shared with the canvas's
  connection filter.
- **GitHub Actions billing (November 5):** since 09:36 every hosted run is
  refused before starting ("recent account payments have failed or your
  spending limit needs to be increased"). The code passes the same gate
  locally (`verify.sh fast` on `ae74a96`, `build/CI-billing/`). Fix the
  payment or raise the limit in GitHub's Billing settings. The gate now runs
  only on pull requests and by hand (the user's decision).
- **The Sparkle private key (P0.1):** move `noon-sparkle-key.txt` out of the
  repository folder to offline storage; then `.gitignore` patterns and a
  secrets check follow.
- **Rust pinning (P0.10):** still yours: whether to pin Rust locally with
  `rust-toolchain.toml` (rustup would download 1.94.1 beside `stable`
  before the next build, Play's included).
- **The MCP trust spike (AG0, Phase 3):** run Claude Code and Codex once
  each with a stub server declared and report whether a prompt appears.
- **New checklist rows:** "Map progress and Cancel (P0.8)", "Save
  Diagnostics (P0.9)", the map status lines (P0.4, SF1, "Over the file
  limit" P0.12), the whole map's live rows (each task's changed files
  lit, LM9a; agents' tokens on tiles and the glow, LM9b), the coordination
  line on task rows and the hover card's warnings and imports (CO4a), the
  map's amber links between tokens and the shared tiles' rings and frames
  (CO4b), the forecasts on rows and cards, the task's Coordination popover
  and the merge line's forecast (CO5), and on the second Mac the Git row's LFS and sparse cases (OS2).

- **macOS 14 and 15 (OS1):** a Developer ID Release build on the second Mac
  (the latest 14.x or 15.x), checklist "Older macOS (14 and 15)", with its
  `git --version`. Until it passes, the docs say tested on 27.0.1 only. A
  build of `main` is still numbered 0.1.1 (2), like RC11 (27.0): the next
  candidate raises the version first.
- **Noon's brand:** the look in the app (press Play; checklist "Noon's look").
- **The first real task with each provider.** No authenticated Claude Code
  or Codex task has ever run through Atlas; all provider evidence is from
  fixtures and a stand-in model. Run one of each in a disposable repository
  and report: whether Claude Code asks "Do you trust the files in this
  folder?" in the new workspace and what Atlas shows meanwhile (Needs input
  or only Starting…); Codex's "Hooks need review" prompt; approvals, Stop,
  Resume, Changes and Merge. Each finding becomes a ticket.
- **UI acceptance:** everything in the [checklist](UI_ACCEPTANCE_CHECKLIST.md),
  including several agents typing at once, Resume, Workspace Cleanup and
  the map.
- **Clean-Mac install check** of the notarized ZIP: Gatekeeper, no Command
  Line Tools (Install Command Line Tools and Rescan), no agents installed,
  then add a project and run a task.
- **Install and upgrade** of the final artifact, keeping project and task
  history.
- **Back up Noon's update key** (created October 28) with
  `generate_keys --account dev.thenoonlight.atlas -x <file>`, kept
  offline; losing it means installed copies can't be updated.
- **Two tigermonkey workspaces hold real work** (`2d8221f5`: an unmerged
  commit; `2ea34982`: uncommitted edits). They stay until the user decides.
- **Interrupted RG5 task:** Atlas workspace `ce8dcbb0` (`rg5-filter-note`)
  still holds RG5's uncommitted start; RG5 landed from a copy, so the task
  can be removed and its workspace cleaned up when the user wants.
- **Noon's own task workspaces in this repository** (28 GB in the real
  data folder): 12 of 13 task branches are merged into `main`; free them
  with Workspace Cleanup in Noon. `7135591b` holds an unmerged commit
  (`003ac30`, named capsules); `8a4aefe2` has 63 uncommitted files,
  `ce8dcbb0` (RG5's start) 8. Agents never touch the real data folder.

## Known limits

The October 18 hang watcher expired (October 21) without a capture; the
app's own freeze detector (PF2) replaces it: a long stall leaves a line in
`Logs/runtime.log` and, from Play, a sample. Don't call the hang fixed
without that evidence.

- **Connections on the map (measured November 6, EM0):** the code graph
  connects JavaScript, TypeScript and packaged Python. Swift gets only
  explicit type annotations, inheritance and extensions inside one module
  (this repository: 3 edges in 274 files); Rust nothing in typical crates (0
  of 114 here, 0 of 110 in ripgrep: a `[workspace]`, a `build.rs`, attributes
  or `cfg` withhold the crate); scripts in a folder that isn't a package
  nothing; Go nothing on kubernetes (GO1). The whole map draws connections
  only among frames in view at 10 pt or more, so a fit view shows none, and
  its groups are packed by size, not by what they import. Until SW1, RS1,
  PY1 and MAP1–MAP2 (Next), the map of a Swift or Rust repository shows the
  manifests' dependencies only.
- **Repositories with a Git filter (Git LFS):** files are read with filters
  off. Changes checks Git LFS files against their pointers (LF1); files under
  other filters, and LFS files it hasn't checked yet (over 2,048 per
  refresh, or a large file whose hash, 2 s per refresh, is still
  continuing), can show as changed. Uncommitted files can't be counted; a merge
  whose changed files use a filter can't be checked or made (follow-up LF3).
  Cleanup frees a workspace whose filtered files are all Git LFS files
  holding their pointer or exactly its content stored in the repository's
  own `lfs/objects` (LF2); relocated storage (`lfs.storage`) keeps it.
  Workspace creation runs no repository hook (release review), so Git
  LFS's `post-checkout` doesn't make `lockable` files read-only in a task's
  workspace. A
  workspace whose content (LFS included) exceeds the confirmed cleanup's
  2 GiB/30 s hashing budget can show ready and then be kept at confirm, as
  before for large files. LF1 and LF2 share one 4,096-entry digest cache,
  so heavy Changes refreshes can evict a cleanup's partial progress. LF1 edge cases:
  an LFS file staged by real Git LFS between a review's listings can be
  missing for one refresh; a committed change whose revert is staged keeps
  its earlier status and shows an empty patch.
- **Long instructions (RG2):** a launch that fails for good keeps its
  draft, which the snapshot sends whole every second; one whose
  `session.start` alone overflows the 64 KiB frame leaves its saved draft.
- **Agent environment (RG1):** read once per runtime start, so a profile
  change needs Atlas reopened; a task started while a slow profile is still
  loading (up to 5 s after Atlas starts) pauses the task service until it
  finishes; csh/tcsh and non-UTF-8 variables keep the basic environment;
  a profile that starts daemons (ssh-agent) starts them once per Atlas
  launch. Workspace creation still uses the `git` on Atlas's own PATH (the
  app adds Homebrew's, `/usr/local` and MacPorts' folders, so `git-lfs`
  from those is found), and the supervisor's Claude batch-hook probe runs
  without the login environment (a `claude` needing the profile's `node`
  fails it, as before).
- **Appearance:** dark only (`AtlasApp.swift`, `preferredColorScheme`), and
  the window needs 1120 × 720 pt, more than a display set to "Larger
  Text" offers.
- **Running in background:** a command holds only the reply that left it
  running (a dev server holds no later reply). Claude sends counts, so a
  command from a held reply that ends during the user's next turn makes
  that turn read as Claude's wake, so its reply stays held by the rest (a
  dev server) until the next prompt; a new command started in a turn that
  ended another isn't held. Codex: an interrupted turn doesn't settle the
  commands it started, so the next reply is held once by a dev server. An older runtime
  (RC2) stops reading the activity feed on this build's `background`
  records, so run older candidates on their own data folder. Codex: a command
  that detached from the agent's tree (a daemon, `nohup … &` from a finished
  shell) isn't seen, nor one started under a second before the turn ended;
  the rule rests on Codex 0.162.1's process layout, rechecked by
  `check_codex_hooks_installed.py`. Claude relies on Claude waking its agent
  when the commands end.
- **Stop and background commands (to check):** stopping a task signals the
  agent's process group and the terminal's foreground group
  (`signal_unreaped` in `supervisor.rs`), not commands in sessions of their
  own (Claude's background shells, Codex's commands, Codex's MCP servers in
  their own groups). They end only if the agent ends them within the 750 ms
  before SIGKILL (not yet checked with either real agent). Process
  ownership: check real Claude Code and Codex, then decide whether Stop
  should end the agent's whole tree (`background.rs` finds it).
- **Codex background subagents** don't keep a task Working: its Stop event
  lists no background work. Using SubagentStart/SubagentStop changes Atlas's
  hook definitions (one more trust prompt) and needs checks of real payloads.
- **Runtime input closing:** requests still queued when the runtime's input
  closes are dropped unanswered, including a `shutdown` sent just before
  (the control loop checks the closed flag before each message). The app
  always waits for its shutdown reply, so only scripts that close input early
  see it (`422eb8b` fixed the one test that did).
- **Output batching:** a runtime killed outright can lose up to 40 ms of a
  task's output.
- **Resume:** a supervisor that fails after starting marks the task `failed`,
  which can't be resumed. Codex resumes the newest Codex conversation in that
  workspace. An ended task's old output reflows at a new width; only a
  resumed agent redraws.
- **Map hover:** a connection's card stays where the pointer was when it
  appeared; a card under the canvas controls still lights up; leaving an
  agent's card onto a token it covered may hide it until the token is
  entered again; hovering doesn't work with the keyboard (selection shows
  the same connections).
- **Map zoom:** cards and edges of the new scene appear at once (no fade),
  and an inside that takes over 3 s to lay out jumps to fit when it arrives.
  Breadcrumb jumps glide to fit without the box handoff.
  Resizing the canvas continuously during a zoom (dragging a divider)
  restarts it from rest, and a Back fit that pans far can start its pan fast.
- **Tasks started together (SK2b):** a task waiting its turn for the
  project's lock says so where its terminal will be ("another workspace, a
  merge or a cleanup is using the repository"), but its row still reads
  "Preparing workspace", and a launch waiting after its checkout reads as
  starting. A merge or cleanup, whose own lock waits are seconds, can be
  refused while a burst of starts polls for the lock.
- **Workspace Cleanup:** an always-visible "N GB can be freed" notice needs
  background previews. A workspace folder deleted outside Atlas can't be
  cleaned and blocks Remove All Atlas Data. Since RG6 a Time Machine restore
  brings back the database without its workspaces, which then hit the same
  limit (restores already failed the workspaces' inode ownership checks).
  A cleanup interrupted during deletion stays needs-attention until the user
  chooses Finish Interrupted Cleanup (CL8); deleted ignored files don't come
  back when its workspace is put back, and a folder whose `.git` link was
  removed but that holds other files (named in the refusal) must be emptied
  by hand first; Finder's `.DS_Store` is removed with the folder.
- **Repository-configured commands after Stop (narrow):** Atlas's reads
  disable the parent repository's filters, hooks and fsmonitor, but
  `status --ignore-submodules=none` runs Git in each initialized
  submodule, whose own config isn't enumerated: a filter an agent set
  inside a submodule it initialized runs during Changes refreshes after
  the agent stopped (same account, no new privilege). Options: enumerate
  submodule configs, or ignore submodule content in status.
- **Programs named by the repository's own Git settings (F2, accepted by
  the user October 27):** workspace creation turns off hooks and
  fsmonitor but runs filters, so a filter (or Git LFS transfer agent,
  credential helper, `includeIf` file, promisor-remote fetch command) an
  agent writes into the shared `.git/config` runs at a later task start.
  The user's own `git` in that checkout would run the same settings. A
  partial fix was reviewed and found incomplete (conditional includes,
  lazy fetches) and it broke git-crypt, so the user chose to document it
  (Help, "Agents share your repository's Git settings"). The attempt is
  tag `archive/f2-creation-programs`.
- **A map past its deadline publishes nothing:** a run that can't finish
  in 120 s shows `timeout` and no map; reruns back off (release review).
  Since MD1 the 250,000-file limit takes about 14 s on this Mac (was 53 s),
  so it needs a much slower disk or a repository heavy in sub-16 MiB
  binaries (all hashed; not measured). Promoting the structure tier at the
  deadline would rarely help: it finishes at 64–98 % of a run's time (SM27,
  MD1), the most on the largest repositories.
- **Past the file limit (P0.12):** every run and every page of a card's
  file list lists the whole repository: at the 1,000,000-file ceiling about
  5.5 s a listing on this Mac with a warm cache (a run 19 s, 25 s when the
  runtime starts it), so a card's list (10 s per page) can time out on a
  slow or cold disk (not measured). Files left off the map aren't in any
  card's list. Folder discovery is budgeted, but ownership still walks each
  file's folders: 250,000 files with paths near macOS's 1,024-byte limit
  take up to about 18 s in the structure tier (1.7 × `main`, the review's
  measurement).
- **Agent capsules:** names truncate between about 56 and 85 pt; the approval
  and error glyphs hide below 56 pt (the Tasks list still shows attention).
- **Starting notice:** a slow runtime can briefly show "Starting…" over an
  already-running task whose first output page hasn't arrived.
- **Test leftovers:** a test that blocks Git's config read on purpose
  (`atlas-g07-real` fixtures) can leave that Git process running after it
  kills its runtime; one was found and ended on October 16.
- **Shell-read attribution:** two rare gaps, listed in the provider
  contract's "Known gaps".
- **Large overviews (sprint AM):** loose folders are cards, so some
  overviews grew (cal.com 137 cards, nest 71, flutter-samples 69). No
  folder is hidden by name; ranking more folders onto the repository card
  would need a product decision.
- **Repository card edges (AM2):** a parentless entity that owns no paths
  but whose descendants do leaves those files homeless (none in the corpus);
  a publication whose folder groups were dropped for the budget has
  repository-owned files with no card; the repository card's members that
  aren't its direct children don't get the boundary preview rank; when no
  repository card is drawn (every root file is some package's), opening the
  repository (from the outline) shows everything it holds (MR1).
- **Folder groups under a classic Xcode app folder (AM3):** `Atlas/` gets no
  nested folder groups (`Views` 11 files, `Models` 7), so the `atlas` app
  card's inside is one `Atlas` folder card with no file count plus its two
  build steps; an agent editing `Atlas/Views/*.swift` stands on that folder
  card. Found while reviewing the map (October 19); the grouping rule
  (`graph_config::discover`) wasn't investigated.
- **Xcode folder claims (AM3):** the ambiguity rule is per project (two
  projects compiling one folder each claim it; the owner rule picks the
  smallest ID); a file reference the group walk can't resolve is skipped;
  Resources phases don't count.
- **Workspace writes (AM4/AM5):**
  - the 4,096-record activity journal fills sooner (one flooding task turns
    it over in about 4 minutes, three in about 80 s), so a quiet task's
    activity history goes sooner; its place on the map stays, from the
    runtime's last touch (AG-R2);
  - FSEvents keeps a file's created/modified flags for a few seconds, so a
    `chmod`, `touch` or xattr change on a file written moments before counts
    as an edit (also in a session's first seconds, after checkout);
  - when one path makes Git refuse a batch (inside a submodule folder that
    isn't checked out, or beyond a symlink), the batch is asked again path by
    path only up to 16 paths (folders count); a bigger one is still dropped
    with one `queue_pressure` gap, and the folder isn't learned, so each new
    path under it repeats the retry;
  - the first big burst into an ignored folder not yet learned (`npm
    install`) overflows the pending paths: one spurious `tracking_limit` gap;
  - ignore answers go stale on `info/exclude`, index (`git add -f`), a
    deleted `.gitignore` (a removal isn't an event the watcher reads) or a
    removed nested `.git` until the next `.gitignore` write; paths over the
    query budget or starting with `:` are dropped without a gap;
  - a Claude Write is both a hook edit and a workspace edit in the journal
    (the map skips the watcher's copy within 2 s); writes outside the
    workspace aren't seen;
  - a terminal task (or a Codex task still "connecting") looks busy from the
    runtime (AG-R3): a write in its workspace while its terminal printed,
    both within 5 s. So an agent that writes without printing doesn't look
    busy, and the user's save counts if it comes while the agent prints (a
    spinner, a redraw on focus);
  - files in subfolders a synchronized Xcode test target owns (wikipedia-ios
    `WikipediaUITests/Config`) go to the repository card, though the
    parent folder's card is drawn (ownership ranks predate the sprint).

## Deferred until after release

- Intel, macOS 13 and older, the Mac App Store.
- File-level Rust and Swift imports on the map (needs a new resolver on the
  Cargo/SwiftPM declarations); Python HTTP-client calls (`requests`, `httpx`).
- Official Gemini CLI/OpenCode support, more adapters, provider conversation
  titles.
- A unified provider picker, a first-run checklist, support diagnostics.
- Automatic or background cleanup, recovery copies, deleting unmerged work.
- Running agents after Atlas fully quits, remote execution, automatic task
  decomposition, test-result ingestion.
- Accounts, billing. (Updates are U1 under Next.)
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md. Check the branch and `git status`; preserve
   edits you didn't make.
2. Take the first open item in **Next** (or the user's newer request).
   Define the result and its checks, implement on a task branch, run the
   affected checks and a Debug build, get one fresh review, and fast-forward
   and push `main`. (The AM sprint's ticket file was removed when it closed;
   `git log --diff-filter=D -1 -- docs/AM_SPRINT.md` finds the commit.)
3. Update the Xcode Play folder (CLAUDE.md), then update **State**, **Next**,
   **Waiting on the user** and **Known limits** here. Remove what is done;
   don't append history.
