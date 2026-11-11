# The folders and speed sprint (FD1–FD3, SP0–SP7)

Written by Fable 5.1 on November 9, 2026, at the user's request: "support
repositories which aren't necessarily Git repositories and are just
folders of code", and "focus on performance and have it be as performant as
VS Code: typing in the terminal, arranging the windows, things like that;
super snappy." The user asked for the tickets only; another session
executes them. Each ticket names its files and its bar, so a session with
no memory of this research can take it cold.

**Executor and reviewer:** the user's choice of model. Tickets marked
**[Opus 5.5 or Fable 5.1, high+]** touch the store's observation model or
the runtime client's core path and need that model (AGENTS.md's model
check: warn and pause on a mismatch); the rest are untagged. Review as
AGENTS.md says: one fresh reviewer per ticket, blockers and majors only.

## Status (November 10)

FD1–FD3 and SP0–SP7 are on `main`, through `7b429a36` (SP7's second
repair). The per-ticket descriptions below retain their implementation
measurements; branches named there are historical. The worktable's old
"planned" status was stale. Review follow-ups are in FOLLOW_UPS.md. The
November 10 continuation confirmed SP7's final repair with a fresh review
(no blockers or majors, both earlier concerns resolved). The runtime tier
then passed after the fake-Claude fixture race was repaired in `a399e8e`
(58 suites, 892 cases reported; optional skips retained). Fast passed too;
the fixture repair's fresh review found no blockers or majors.

The user's Release reports and folder/UI acceptance remain pending. No
on-screen performance bar is claimed from the offline measurements.

## For the executor: how to work these tickets

The working rules and the check commands are AC_SPRINT.md's "For the
executor" (workspace, review, `verify.sh` tiers, pitfalls) and AGENTS.md.
This sprint adds:

- **Speed is judged on a Release build and on numbers the user brings
  back from Play.** Agents can't run or screenshot the app (AGENTS.md), so
  SP0 builds the measuring stick first: the app writes a performance
  report the user saves after a two-minute routine, and offline harnesses
  measure what they can without the app. Every SP ticket states its bar
  against those two sources and records "not measured" when the user's
  report hasn't come; never infer a pass. A Debug build (`-Onone`, Play's
  configuration) is slower than what users get; SP0 says how the user
  switches the Play scheme to Release for a measurement.
- **Count, don't guess.** SP0's counters (body passes, store publishes by
  origin, frame hitches) are the evidence for SP3–SP5. A ticket that
  claims fewer passes shows the counter before and after.
- **Never make the terminal lose a byte or reorder input.** Every change
  on the terminal path keeps the Terminal tests
  (`Terminal/Tests/AtlasTerminalTests/`) and `scripts/test_output_wait.py`
  passing, and adds an ordering test when it touches `send`.
- **Git stays the foundation.** FD makes a plain folder *into* a Git
  repository with the user's consent; it does not teach any reader to work
  without Git (Decisions, below). No FD ticket changes `GitReader`,
  `iso-code` or the identity checks.
- **Files at their limits (N9):** `AtlasStore.swift`, `ContentView.swift`,
  `InspectionCoordinator.swift`, `WorkspaceCanvasView.swift` and
  `server.rs` are at their recorded sizes. Split before adding; new Swift
  files need `atlas.xcodeproj/project.pbxproj` entries (the worktable
  says the last ids used); lower `scripts/file_sizes.txt` only for files
  being committed.
- **Words.** The user never sees "runtime", "worktree", "unborn HEAD",
  "body pass" or "publish". A plain folder is "a folder"; what FD does is
  "set up version control"; the hidden folder is "`.git`" when it must be
  named. UserText.swift holds every sentence.
- Logs under `build/FD<N>/` and `build/SP<N>/` of the main checkout; the
  user's saved reports under `build/SP/reports/`. Review minors go to
  FOLLOW_UPS.md the same day.

---

# Half one: a folder of code as a project (FD)

## The question

Today Add Project refuses anything but a Git repository with at least one
commit (`AtlasStore.swift:816–832` opens the panel "Choose a local Git
repository with an initial commit"; the runtime's `workspace::identify`,
`Runtime/src/workspace.rs:80–95`, runs `rev-parse --show-toplevel`,
`--git-common-dir` and `--verify HEAD^{commit}`; UserText.swift:56–61 turns
the two failures into sentences). People have folders of code with no
repository, or one they initialized and never committed to. How does Noon
take such a folder, keep each agent's work apart and merge it back, without
a second code path for everything Noon does?

## What the code says

Read on November 9 (the Explore report; line numbers approximate).

1. **A project *is* its Git common directory.** `projects.common_dir` is
   `NOT NULL UNIQUE` (`database.rs:417`); `repository_identity::register`
   (`repository_identity.rs:245–318`) dedupes by it and records the root's
   and common dir's path and inode; every reader (`files.rs:235–257`,
   `architecture/inventory.rs:259`, `code_map.rs:20`, `review.rs`,
   `git_panel.rs`) goes through `GitReader` and `review::verify_identity`
   (`review.rs:1007`), which runs `rev-parse` and compares both paths.
   The per-project operation lock lives inside it
   (`<common>/atlas-operation.lock`, `repository_identity.rs:178`).
2. **A task's workspace is a `git worktree` on branch `atlas/<uuid>`,
   made by the external `iso-code` crate** (`workspace.rs:100–173`,
   `server.rs:1563–1905`, `docs/ISO.md`), with a creation-baseline commit
   that Changes, cleanup, resume and the forecasts all compare against
   (`review.rs:937`, `workspace_cleanup_preview.rs:1067`,
   `server.rs:1641`). Merge is `git merge --no-ff` in the worktree where
   the target branch is checked out (`merge.rs:923`); preflight refuses
   `target_unborn` (`integration.rs:552`).
3. **Ignore rules come from Git alone:** `GitReader::check_ignore`
   (`review.rs:584–622`) runs `git check-ignore`; the watchers
   (`architecture/watch.rs:316`, `workspace_watch.rs:601`) and the file
   listings (`ls-files --others --exclude-standard`) depend on it. No
   ignore library is linked.
4. **Partial tolerance exists for a repository with no commits:** the map
   inventory treats an unborn HEAD as an empty head (`inventory.rs:390`,
   `jobs.rs:1820`) and the Repository panel shows no history
   (`git_panel.rs:633`); the graph cache (`graph.rs:332`,
   `graph_index.rs:584`), the overlay (`overlay.rs:235`) and task start
   do not.
5. **The app knows nothing Git-specific about a project**
   (`ProjectRecord {id, name, path, requiresFolderConfirmation}`,
   `Protocol.swift:105–112`); the branch and baseline live on sessions.
   The Git panel needs `project.repository.status`; `git_panel.rs` already
   has an operation framework (`Kind {Fetch, Pull, Push, Switch}`, a
   `Record` with `operation_id`, state, output tail, `cancel`;
   `project.repository.operate`/`operation`/`cancel`) that runs Git as
   the user, with their configuration, and reports progress.
6. **What the user is told today:** Help ("Choose a Git repository with
   at least one commit", `NOON_HELP.md:44`), the first-run step "Add a Git
   project" (`FirstRunView.swift:9–46`), the release guide
   (`RELEASE_USER_GUIDE.md:120`) and the checklist's "Adding bad folders"
   row (`UI_ACCEPTANCE_CHECKLIST.md:1018`).

## The decision

**Noon sets up Git in the folder, with the user's consent, and then treats
it as any project.** Add Project accepts any folder. For a folder with no
repository, or a repository with no commits, a sheet says what Noon will
do (create a hidden `.git` folder here; record the current files as the
first commit; nothing leaves the Mac), shows what it found (file count,
size, heavy folders it proposes to leave out, whether a Git name and email
are set), and does it on one click, with progress and Cancel. Afterwards
the folder is an ordinary repository that the user, their editor and any
Git tool can see.

### Why not the alternatives

- **A hidden ("shadow") repository in Noon's data folder, with the user's
  folder as its work tree** (`core.worktree`, `GIT_DIR` on every call).
  It leaves the folder untouched, which is its only merit. Against it:
  every one of the ~30 Git call sites (`GitReader`, `user_git`, the
  forecaster's private object directory, `iso-code`, `git_activity`'s
  pointer-file check, the watchers' nested-repository detection) must
  learn a second way to find the repository, and a miss fails closed
  somewhere the tests don't look; Noon must auto-commit the user's own
  edits before every task start and merge, so their folder is versioned
  by a history they can't see; a merge conflict leaves markers in their
  files with no Git for them to resolve it, so Noon would need its own
  conflict UI; and the agents' worktrees carry `.git` pointer files into
  the shadow anyway, so "no Git" is only true of the top folder. A week
  of work for a worse failure mode.
- **Readers that work without Git** (an ignore library, a file-hash
  baseline, copies instead of worktrees). It is a second product: no
  branches to merge, no forecasts, no cleanup rules, no `iso-code`
  ownership. Out of scope for v1.
- **A text telling the user to run `git init` themselves.** That is
  today, with a better sentence. The user asked for it to work.

### Decisions taken for the user (say so if you disagree)

1. **Noon creates a real repository in the folder.** A `.git` folder
   appears there; the sheet says so before anything happens. A user who
   doesn't want it cancels and nothing is written.
2. **The first commit is of everything in the folder, less the heavy
   folders Noon proposes to leave out.** When the folder has no
   `.gitignore`, Noon writes one listing only the well-known
   build-output and dependency folders it actually found (the fixed list
   in FD1), each as a checkbox in the sheet, all on by default. An
   existing `.gitignore` is respected and never edited.
3. **The commit's author:** the user's own Git identity when configured
   (`git config user.name`/`user.email`, as `git` would resolve them in
   that folder). When it isn't, the sheet asks for a name and email,
   prefilled with the Mac account's full name, and writes them into that
   repository's own config only, never the global one.
4. **The branch is `main`** (`git init -b main`; Apple's Git supports it).
   A repository with no commits keeps whatever branch its HEAD names.
5. **Refusals:** the home folder, a volume root, the Desktop, Documents or
   Downloads folder itself (people pick them by mistake; the sheet says
   "choose the folder that holds your code"), a folder Noon can't write,
   and a folder with over 1,000,000 entries (the map's ceiling). Over
   250,000 entries or 2 GiB the sheet warns that the first commit will
   take a while and that the map draws at most 250,000 files, and goes
   on. A folder inside iCloud Drive, Dropbox or another synced location
   gets one warning line (Git and syncing clients corrupt each other's
   files) and goes on.
6. **A repository with no commits** gets the same sheet with less in it
   ("This repository has no commits yet. Noon can record the current
   files as the first one."); Noon runs `add -A` and commits. Any
   `.gitignore` the user has is respected; none is written. Hooks the
   user installed run, as `git commit` would run them; a failing hook's
   output is shown, nothing is retried.
7. **Nothing is uploaded, no remote is added, no push ever happens** from
   the setup. The Git panel's Push stays disabled until the user adds a
   remote themselves.

### Reliability (the bars)

- The setup is a job like `project.repository.operate`: it runs off the
  control loop, reports progress, is cancellable before the commit
  starts, and is journaled so that a Noon killed mid-way leaves either no
  `.git` (removed on the next start if the journal says the init was
  Noon's and the commit never finished) or a complete first commit; never
  a half-made repository Noon then refuses.
- The folder's files are never modified, moved or deleted by the setup
  (test: a byte-for-byte comparison of the tree before and after, `.git`
  and the optional `.gitignore` aside).
- Cancel before the commit removes what Noon created (`.git` and the
  `.gitignore` Noon wrote), nothing else.
- Every refusal and failure has a sentence in UserText with the way out.

### Maintainability (the shape)

Two new runtime methods (`project.inspect`, `project.setup`), one new
Swift sheet, no change to any reader or to identity. After the setup, the
project enters through the existing `project.add`.

## FD1: the runtime says what a folder is and what setting it up would do

**Goal.** `project.inspect {path}` classifies a folder and, for a plain
folder or an unborn repository, returns the plan FD3's sheet shows.
Capability `project_setup_v1`.

**Steps.**
1. `Runtime/src/project_setup.rs` (new; `server.rs` is at its limit, so
   the handler is one `match` arm that calls into it). `inspect(path,
   deadline) -> Inspection`, serialized as:
   - `kind`: `repository` (Git with a commit; the reply also carries
     `root` so the app can say "this folder is part of <root>" when the
     user picked a subfolder), `unborn` (Git, no commit), `folder`
     (no Git up the tree), `refused` with `reason` (`not_a_folder`,
     `unreadable`, `unwritable`, `home`, `volume_root`,
     `system_folder` (Desktop, Documents, Downloads, Library,
     Applications), `too_many_entries`), or `git_unavailable` (the
     `tools.check` reason, so the sheet can say "Install Command Line
     Tools").
   - For `folder` and `unborn`, `plan`: `entries` and `bytes` (a bounded
     walk: stop counting at 1,000,000 entries and say `truncated`;
     budget 10 s, reusing the inventory's walk style, not `GitReader`,
     since there is no repository yet); `heavy_folders`: each
     `{path, entries, bytes}` for the fixed list found at any depth,
     skipping ones already ignored by an existing `.gitignore`
     (`git check-ignore` only for `unborn`; for `folder`, a literal
     match of the file's lines against the folder name is enough and is
     documented as such). The list: `node_modules`, `.venv`, `venv`,
     `__pycache__`, `.tox`, `target` (only with a `Cargo.toml` beside
     it), `build` and `dist` (only with a `package.json`, `build.gradle`,
     `pom.xml` or `CMakeLists.txt` beside them), `.next`, `.nuxt`,
     `.svelte-kit`, `.turbo`, `.parcel-cache`, `coverage`, `DerivedData`,
     `Pods`, `.gradle`, `.dart_tool`, `.pub-cache`, `vendor/bundle`,
     `.terraform`, `.DS_Store` (as a file pattern). `has_gitignore`,
     `identity: {name, email}` as `git -C path config --get` resolves
     them (null when unset), `synced_location: "icloud" | "dropbox" |
     "cloud_storage" | null` (the path under `~/Library/Mobile
     Documents/`, a `Dropbox` folder in the path, or
     `~/Library/CloudStorage/`), `branch` (the unborn HEAD's name, else
     `main`), and `warnings` (`large`, `very_large`, `synced`).
2. `server.rs`: `"project.inspect"` routes to an inspection worker
   (where `files.list` runs), never the control loop.
3. `capabilities.rs`: `project_setup_v1`; regenerate the Swift side
   (`scripts/generate_capabilities.py`).
4. Tests (`Runtime/src/project_setup.rs` unit tests plus
   `scripts/test_project_setup.py` against a disposable folder): each
   `kind`; a subfolder of a repository reports `repository` with the
   root; `heavy_folders` finds a nested `node_modules` and skips an
   ignored one; `target` without `Cargo.toml` is not heavy; the walk
   stops at the ceiling with `truncated`; a symlink loop doesn't hang
   (don't follow symlinks); a folder of 300,000 small files inspects in
   under 10 s on this Mac.

**Checks.** `cargo test`, `test_project_setup.py`, `verify.sh fast`
(exit 0). **Size.** M. **Docs.** PROTOCOL.md (the two methods and the
capability; FD2 fills in `project.setup`). **Probe (for the reviewer):**
can `inspect` read outside the chosen folder (symlinks, `..`); does the
walk ever follow a symlink into `/`; is the Desktop refusal by path or by
Finder's localized name (by path: `~/Desktop` etc., compared as resolved
paths).

## FD2: the runtime sets up version control in a folder

**Goal.** `project.setup {path, exclude: [heavy folder paths], identity?:
{name, email}}` turns a plain folder or an unborn repository into a
repository with one commit, as a cancellable job with progress, and
registers it as a project.

**Steps.**
1. `project_setup.rs`: `setup()` runs on a worker (the pattern of
   `git_panel::operate`: a `Record` with `operation_id`, `state`
   (`checking`, `writing_gitignore`, `adding`, `committing`, `registering`,
   `done`, `failed`, `cancelled`), an output tail, `cancel`); the client
   polls `project.setup.operation {operation_id}` and may call
   `project.setup.cancel`. Steps, each re-checking `inspect`'s refusals:
   a. **Journal first:** `metadata project_setup:<nonce>` with the path,
      what Noon is about to create (`.git`? `.gitignore`?) and the step.
      On `serve` start, a journal whose step is before `committing` and
      whose `.git` matches the journal's creation (Noon's `init`
      produced it: compare the `.git/description` default and the
      journal's time against `.git`'s birth time) is cleaned (remove
      `.git` and Noon's `.gitignore`); one past `committing` with a
      commit present is finished (`registering`); otherwise it is left
      and logged. Never remove a `.git` Noon didn't create.
   b. For `folder`: `git init -b <branch>` with `-c init.defaultBranch`
      unused; set `core.hooksPath` **not** at all (a fresh repository
      has no hooks); write `.gitignore` when `has_gitignore` is false
      and `exclude` is non-empty: one line per folder, relative to the
      root, with a comment line "# Left out of version control by Noon
      on <date>; edit freely."
   c. `git add -A` with `GIT_PROGRESS` off, then `git commit -m "Initial
      commit"` (Git's own phrase),
      with `-c user.name/-c user.email` from `identity` when given, and
      also written to the repository's config (`git config user.name`,
      local), never `--global`. For `unborn`, run as the user's own Git
      (`git_ops::user_git`: hooks and config on), `add -A` then
      `commit`; a hook's failure fails the job with its output.
   d. Deadlines: `add` and `commit` each get 10 minutes (a 2 GiB folder
      hashes in minutes on a slow disk); cancel is honoured between
      steps and, during `add`, by killing Git and removing the index
      (the journal says so). Once `commit` starts it finishes (Git's
      own atomicity); cancel afterwards is a no-op reported as `done`.
   e. `registering`: the existing `workspace::identify` plus
      `repository_identity::register`, so the project enters as every
      project does; the reply is `project.add`'s.
2. Failure sentences (`reason` values the app maps in UserText):
   `git_unavailable`, `unwritable`, `hook_failed` (with the tail),
   `interrupted` (with what was left), `too_large` (the walk hit the
   ceiling), `identity_missing` (the app should have asked), and Git's
   stderr tail as `detail`.
3. Tests: `scripts/test_project_setup.py` grows: a folder with
   `node_modules` becomes a repository whose first commit excludes it
   and whose `.gitignore` names it; an existing `.gitignore` is
   untouched byte for byte; the tree compare (nothing but `.git` and
   the optional `.gitignore` changed; mtimes unchanged); unborn with a
   staged file and a failing `pre-commit` hook reports `hook_failed`
   and leaves the repository as it was; cancel during `adding` leaves
   no `.git`; a runtime killed (SIGKILL) during `adding` then restarted
   leaves no `.git` and no project; killed after `committing` restarts
   into a registered project; identity written locally only (global
   config untouched: run with `HOME` pointing at a disposable folder);
   a second `setup` on the same folder is refused as `repository`.

**Checks.** `cargo test`, `test_project_setup.py`, `test_runtime.py`
(the journal sweep at start), `verify.sh fast` (exit 0). **Size.** L.
**Docs.** PROTOCOL.md (`project.setup`, `.operation`, `.cancel`, the
journal), ARCHITECTURE.md ("Persistence and identity": how a folder
becomes a project; the journal), ISO.md unchanged (setup happens before
ISO is involved). **Probe (for the reviewer):** can the sweep at start
ever remove a `.git` the user made (the birth-time and journal checks:
what if the clock moved); does `add -A` in `unborn` run hooks the agent
could have planted (it runs the user's hooks, as their own `git commit`
would: say so in Help, as F2 does); is the `.gitignore` written only when
absent; is anything written before the journal entry.

## FD3: Add Project takes a folder

**Goal.** Add Project accepts any folder. A plain folder or an unborn
repository gets the "Set up version control" sheet; one click and progress
later it is a project. Help, the first run and the checklist say so.

**Steps.**
1. `AtlasStore.addProject()` (`AtlasStore.swift:816–832`): the panel's
   title becomes "Add a project to Noon", its message "Choose the folder
   that holds your code." After the pick, `project.inspect` (when the
   capability is offered; else today's `project.add` and sentences):
   `repository` → `project.add` as today (with the root, when a
   subfolder was picked, and a one-line notice "Added <root>, which
   holds that folder"); `folder`/`unborn` → present the sheet;
   `refused`/`git_unavailable` → the sentence. `AtlasStore.swift` is at
   its limit: the flow goes in `Atlas/Models/ProjectSetupModel.swift`
   (new): the inspection, the sheet's state, the operation poll (every
   250 ms while shown; the pattern of `RepositoryModel`'s operation
   polling), cancel, and the final `project.add` result.
2. `Atlas/Views/ProjectSetupSheet.swift` (new, under 400 lines): title
   "Set up version control for <folder name>"; the paragraph (UserText):
   "Noon keeps each agent's work in its own copy of your project and
   merges it back with Git. This folder doesn't use Git yet. Noon can set
   it up: it creates a hidden `.git` folder here and records the current
   files as the first commit. Nothing leaves your Mac." For `unborn`:
   "This repository has no commits yet. Noon can record the current
   files as the first one." Then: "<N> files, <size>" (plural helper);
   "Leave out of version control:" with a checkbox per heavy folder
   ("node_modules (12,400 files, 410 MB)"), all on, only when
   `has_gitignore` is false; the name and email fields only when
   `identity` is incomplete, prefilled with `NSFullUserName()` and
   empty; the warnings as one amber line each (`large`: "This will take
   a few minutes."; `very_large`: "…and Noon's map draws at most 250,000
   files."; `synced`: "This folder is synced by <iCloud Drive/Dropbox/a
   cloud service>. Git and syncing don't mix well; a copy outside it is
   safer."). Buttons: Cancel, "Set Up and Add" (default). While running:
   the step in words ("Recording 12,400 files…"), a bar when `entries`
   is known, Cancel (disabled once committing, with "Finishing the first
   commit…"). On failure: the sentence and the output tail in a
   disclosure. New files: `project.pbxproj` entries.
3. `UserText.swift`: the sentences above and the `reason` mappings;
   today's two sentences (`:56–61`) stay for runtimes without the
   capability. A project whose `.git` was later deleted by the user
   already fails identity validation; its sentence gains "If you removed
   its `.git` folder, add the folder again and Noon will set it up
   anew." Tests in `UserTextTests.swift`.
4. `FirstRunView.swift`: the step reads "Add a project" with "a folder of
   code; Noon sets up version control if it has none"; the Git tool row
   stays.
5. Docs: `NOON_HELP.md` (a section "Folders without Git": what Noon
   creates, what it leaves out, that your hooks run for a repository
   you initialized, how to undo: delete `.git`); `RELEASE_USER_GUIDE.md:
   120`; `UI_ACCEPTANCE_CHECKLIST.md` under "First run and identity": the
   plain folder (with and without `node_modules`), the unborn repository,
   cancel mid-way, a refused Desktop pick, a synced folder's warning, and
   the row at `:1018` rewritten (a non-folder, a volume root).
6. Core tests: the sheet's state machine (`ProjectSetupModelTests`: the
   inspect reply shapes → which controls show; the poll → which step
   text; a failure → which sentence), with a fake client, in the pattern
   of the inspection coordinator harness.

**Checks.** Core tests, `verify.sh app`, `verify.sh fast` (plurals,
colours, file sizes), a private Debug build, `test_project_setup.py`
against the Debug runtime (exit 0). **Size.** M. **Docs.** As step 5;
ARCHITECTURE.md's "What the app assumes" if it lists the Git
requirement. **Probe (for the reviewer):** does the sheet ever run the
setup without the click; is the identity sent only when the fields were
shown; does a cancelled sheet leave the panel's folder untouched (FD2's
cancel is called); do the sentences avoid "runtime" and "unborn".
**Hands-on (the user):** the checklist rows, in Play, on a scratch
folder copied from a real project.

---

# Half two: as snappy as VS Code (SP)

## The question

The user wants typing in a task's terminal, switching tasks, dragging the
dividers and arranging the panes to feel like VS Code: a keystroke's echo
within a frame or two, a drag at the display's refresh rate, a switch
without a blank. What makes Noon slower than that today, and how is each
cause measured and removed without the executor being able to run the
app?

## What the code says

Read on November 9 (the Explore report; line numbers approximate; the PF
and UI7–UI10 results are in HISTORY.md).

1. **Typing.** A keystroke goes SwiftTerm → `TerminalPresentation.send`
   (`Terminal/Sources/AtlasTerminal/TerminalPresentation.swift:250–273`):
   queued, then one `session.input` at a time (≤ 4 KiB, base64), each
   awaited before the next; the JSON encode and base64 run **on the main
   actor** (the transport is `@MainActor`). The echo comes back through
   the output loop (`:157–197`): `session.output(after:)`, **sleeping 100
   ms when there is no more** and never sending `wait_ms`, although the
   runtime has offered `output_wait_v1` since SH7 (echo 12–24 ms after
   the keystroke, `PROTOCOL.md:236`) and the Swift side was left to the
   SSH sprint (`SSH_SPRINT.md:1029–1033`). The page is decoded off the
   main thread (`:24`), but each chunk's base64 decode, `feed`,
   `contentChanged()`, `updateLatestButton()` and `noteContent()` run on
   the main actor per chunk (`:199–219`). SwiftTerm then redraws at most
   every 16.7 ms (`AppleTerminalView.swift:2317–2333`). So a keystroke's
   glyph is 0–100 ms of poll phase + a round trip + up to one frame:
   p50 about 60 ms, where VS Code's is under a frame. Hidden terminals
   poll and parse too (PF3).
2. **The runtime client decodes every reply on one serial queue.**
   `RuntimeClient.received` (`Core/Sources/AtlasCore/RuntimeClient.swift:
   197–225`) runs `LineFramer` and `JSONDecoder().decode(RPCResponse)`
   into a `JSONValue` for every frame on `dev.atlas.runtime.state`; a
   5.9 MB whole-map page takes about 0.7 s there and holds back every
   other reply, terminal output included (FOLLOW_UPS.md, LM8a). Requests
   are JSON-encoded on the caller (`:292`), the main actor for input and
   resize. `InspectionReply.prepare` (`InspectionQueue.swift:257–303`)
   re-encodes each reply to size the cache.
3. **A divider drag re-runs the whole window.** There is no split view:
   `ContentView` (`Atlas/Views/ContentView.swift:41–76`) lays out
   navigator, documents and inspector from `WorkspacePaneWidths`
   (`Core/Sources/AtlasCore/WorkspacePresentation.swift:70–100`); the
   drag (`paneDivider`, `:257–294`) writes `liveNavigatorWidth`/
   `liveDetailWidth` into ContentView's own `@State` (`:21–24`), so
   **every drag step re-evaluates `ContentView.body`**: the toolbar, about
   40 `focusedSceneValue` closures (`:83–115`), alerts, sheets, and every
   pane's layout. The terminal is protected by `ManagedTerminal`'s 120 ms
   hold (`ManagedTerminal.swift:55, 159–198`); the map canvas gets a new
   size each step (Known limit: a zoom in progress restarts). Focus Map /
   Focus Details (`WorkspaceModel.swift:284–294`) recompute the widths in
   one step with no animation.
4. **Seven sub-models publish through the store.** `AtlasStore`
   (`Atlas/Models/AtlasStore.swift:66`, about 35 `@Published`) forwards
   `objectWillChange` from `workspace`, `workspace.workbench`,
   `inspections`, `sessionReviews`, `workspaceFiles`, `workspaceRecovery`
   and `architectureMap` (`:268–277`). Fifteen view files observe the
   store as `@EnvironmentObject`; every `AgentTaskRow`
   (`AgentPresenceViews.swift:582+`) observes the whole store, recomputes
   `sessionReviews.snapshot`, `isBusy`, the coordination note, help and
   accessibility strings per pass, and runs its own repeating
   `keyframeAnimator`s while working (`:54, :89, :552`; PF7 and UI9 left
   them). `orderedTasks` (`ContentView.swift:447`) filters and sorts all
   sessions per pass. So an inspection result for one task (every 3 s
   for every task, `InspectionCoordinator.swift:903`), a changed snapshot
   field (1 s) or an activity change (500 ms) re-runs the window and
   every row. UI7 moved the camera out of this path; the rest remains.
5. **Switching tasks rebuilds the terminal host.** `ManagedTerminal` is
   `.id(sessionID)` (`SessionInspector.swift:41–46`), so a switch makes a
   new `TerminalHostView`, reattaches the retained presentation
   (`TerminalRegistry.presentation`, `:22–45`, which also allocates a
   transport and runs `update(state:)` on every `updateNSView`), re-lays
   out, and schedules Changes and the diff (`AtlasStore.swift:354–359`).
   The inspector itself is swapped by `switch` with `.id`.
6. **Launch waits on the login shell.** `connect` (`AtlasStore.swift:
   419–522`) reads layout and geometry JSON synchronously on the main
   thread, starts the runtime, then `loadTools` (`:893`) → `tools.check`,
   which runs **on the runtime's control loop** and first waits for the
   login environment (`Runtime/src/tools.rs:13`; up to 5 s, RG1) before
   the first `snapshot` is ever sent. Projects and tasks appear after
   that. No launch time is measured anywhere.
7. **What can be measured without the app:** `measure_load.py` (the
   request pattern at 10 agents: echo p95 34 ms when polled every 10 ms,
   PF1), `test_output_wait.py`, the map harness and render probe
   (`measure_tile_render.sh`), the Terminal tests with a fake transport.
   **What can't:** body passes, frame times, keystroke-to-glyph, drag
   smoothness, launch time. The freeze detector (PF2,
   `MainThreadWatchdog.swift`) logs stalls over 250 ms to
   `Logs/runtime.log` with the innermost `MainThreadActivity` label; the
   labels emit `OSSignposter` intervals (subsystem
   `dev.thenoonlight.atlas`). Play builds Debug (`-Onone`; SwiftTerm is
   `-O` even there).

## What VS Code does (the bar, not the design)

VS Code's terminal is xterm.js with a GPU renderer; its input goes to the
pty host process and the echo is drawn on the next animation frame, so a
local keystroke lands within one or two frames (16–33 ms). Its sash drags
set the sizes of the affected parts only and lay out at the refresh rate;
its startup telemetry reports "ellapsed time to first window ready"
and judges regressions in milliseconds. The bars below are those shapes,
in Noon's terms. They are stated as numbers so a report can pass or fail
them; they are not claims about VS Code's exact figures.

## The decision

Measure first, then remove the four causes in the order the user feels
them: the terminal's poll phase and main-thread work (SP1), the serial
decode that lets a map page stall the terminal (SP2), the drag that
re-runs the window (SP3), the store fan-out that re-runs every row on
every tick (SP4), the task switch (SP5), launch (SP6), and the repeating
animations (SP7). Polling stays (the runtime never pushes; SH4 keeps that
shape), but with `wait_ms` it becomes event-driven in effect.

### Decisions taken for the user (say so if you disagree)

1. **The bars are judged on a Release build.** SP0 adds a second Xcode
   scheme, "Noon (Release)", to `atlas.xcodeproj` for the user to pick
   in Play when measuring; the default Play scheme stays Debug. The
   Debug build must still feel fine; it is never the bar.
2. **The user measures.** A two-minute routine (SP0) and Help → "Save
   Performance Report…" produce a JSON and a text summary the user drops
   into `build/SP/reports/`. Agents read those; they never launch the
   app.
3. **No animation on Focus Map / Focus Details / Fit** (VS Code doesn't
   animate its layout either); one layout pass, no flash.
4. **Hidden terminals keep their parsers** (PF3: they answer terminal
   queries) but stop polling on a timer: with `wait_ms` they wake only
   on output.
5. **Changes polls of tasks off screen back off** (UI10's open
   trade-off): a task whose row isn't visible and that isn't selected is
   polled every 15 s instead of 3; its row's counts may lag by that
   much. This is the trade-off the worktable left to the user; SP4 takes
   it in favour of CPU, behind one constant.

### Reliability (the bars)

From the user's Release report, on this Mac, ten tasks (five working),
unless a ticket says otherwise:

| Bar | Today (estimated or measured) | Target |
| --- | --- | --- |
| Keystroke → first output bytes received (app, local) | 0–100 ms poll + RTT; p50 ≈ 60 ms (offline, SP0: output waits for the poll p50 65 ms, p95 101 ms; a 64 KiB page costs the main actor 2.5 ms) | p50 ≤ 20 ms, p95 ≤ 35 ms |
| Keystroke → glyph drawn | above + ≤ 16.7 ms | p95 ≤ 2 frames (33 ms at 60 Hz) |
| Divider drag: `ContentView.body` passes per 5 s drag | ≈ one per step (hundreds) | 0 |
| Divider drag: frames over 16.7 ms per 5 s drag | not measured | ≤ 3 % |
| Task switch: click → terminal drawn with its content | not measured | ≤ 50 ms, no blank frame |
| Idle (10 tasks, none typing): `ContentView.body` passes per minute | not measured; every changed snapshot/activity/inspection | ≤ 2 |
| Idle CPU, app + runtime, 10 idle tasks | app not measured; runtime 2.8 % (+ supervisors 3.0 %) offline under the app's idle polling (SP0, release runtime) | ≤ 2 % + ≤ 1 % |
| 20 working agents, idle CPU | not measured | ≤ 6 % |
| Main-thread stalls > 50 ms per minute, interactive routine | not measured (PF2 counts > 250 ms) | 0 over 100 ms; ≤ 3 over 50 ms |
| Launch → projects and tasks visible (warm disk, Release) | ≥ login-env wait (up to 5 s); the runtime alone (SP0, 10 ended tasks): `hello` 7 ms, first `snapshot` 7 ms, `tools.check` 257 ms | ≤ 1.0 s |
| Launch → selected terminal shows its replay | not measured | ≤ 1.5 s |
| A 6 MB map page's decode delays a terminal reply by | 0.65–0.72 s (SP0, `measure_client_decode.sh`) | ≤ 5 ms |

Nothing regresses: the Terminal tests, `measure_load.py`'s targets,
`measure_tile_render.sh`, the map harness and the soak keep passing.

### Maintainability (the shape)

One instrumentation module (`PerformanceLog`) that every later ticket
reads; the hot state split out of `AtlasStore` into the sub-models views
already have (`WorkspaceModel`, `InspectionCoordinator`), observed
directly; a pane container that owns the live widths; no new frameworks.

## SP0: the measuring stick

**Goal.** The app records what the bars need and the user can hand it
over; the offline harnesses measure what they can; the Release scheme
exists. Every later SP ticket cites this report's fields.

**Steps.**
1. `Core/Sources/AtlasCore/PerformanceLog.swift` (new): a process-wide
   `@MainActor` recorder, on in every build, cheap when idle (counters
   and ring buffers, no allocation per event):
   - **Counters** by name: `body.ContentView`, `body.AgentTaskRow`,
     `body.SessionInspector`, `body.WorkspaceCanvasView`;
     `publish.AtlasStore.<origin>` where origin is the forwarding
     sub-model or `snapshot`/`activity`/`inspection`/`own`;
     `terminal.feed.chunks`, `terminal.feed.bytes`; `client.decode.ms`
     histogram by method prefix. Views bump theirs in `body` with one
     line (`PerformanceLog.pass(.contentView)`); the store at each
     publish site.
   - **Frame hitches:** a `CVDisplayLink`-free approach: the existing
     `MainThreadWatchdog` gains a second, finer probe while a report is
     being recorded (an 8 ms ping; latencies bucketed 16/33/50/100/250
     ms+), recorded with the innermost `MainThreadActivity` label and
     the current gesture (`drag`, `typing`, `switch`, `launch`, `idle`),
     set by the views that start them.
   - **Keystroke → output:** `TerminalPresentation.send` stamps the
     time of the first byte of each quiet-to-typing burst; the output
     loop stamps the first page received after it, and `feed` the time
     its glyphs were queued for display (`queuePendingDisplay`'s next
     fire, read from SwiftTerm through a one-line patch recorded in
     `ATLAS_PATCHES.md`, or the next `draw`). Three latencies per
     keystroke, as histograms.
   - **Task switch:** stamped by the selection change; closed by the
     first `draw` of the new `TerminalHostView` with content.
   - **Launch:** `ProcessInfo` start time → window shown → first
     snapshot applied → selected terminal's first draw.
   - **CPU:** `proc_pid_rusage` of the app and the runtime (the runtime
     reports its own in `hello`/`snapshot` already if so; else add
     `cpu_ms` to the snapshot) sampled every 5 s during recording.
2. Help → "Save Performance Report…" (and ⌥ on the About item in Debug):
   writes `perf-<date>.json` and `perf-<date>.txt` (the bars table with
   each field filled, build configuration, macOS, task count, routine
   duration) to a chosen folder; a "Start recording" toggle in the same
   menu resets the counters and turns the finer probe on. Also written
   on quit to `Logs/` when `ATLAS_PERF_REPORT=1`.
3. The routine, as a checklist section "Performance routine (SP0)" in
   `UI_ACCEPTANCE_CHECKLIST.md`: Release scheme; ten tasks (ten Shell tasks started by hand in a disposable repository); Start recording; type 200 characters in one
   terminal at your pace; switch between five tasks ten times; drag each
   divider back and forth for 5 s; Focus Map, Focus Details, back; zoom
   the map in and out; sit idle 60 s; Save Performance Report; quit and
   relaunch twice with recording on. Drop the files in
   `build/SP/reports/`.
4. The Release scheme: `atlas.xcodeproj/xcshareddata/xcschemes/Noon
   (Release).xcscheme` (Run → Release, same test data rules as the
   shared scheme, GPU capture off as the November 8 hang requires).
   DEVELOPMENT.md says when to pick it.
5. Offline harnesses: `scripts/measure_terminal_path.sh` (+ `.swift`)
   compiles `AtlasTerminal` with the fake transport from
   `Terminal/Tests` and measures, `-O`: the cost per chunk of the feed
   path (base64 + `feed` + the three per-chunk calls) for 1 KiB, 64 KiB
   and 1 MiB pages; the `send` path's encode cost per keystroke; the
   poll loop's wake-to-feed time with a transport that answers at once.
   `scripts/measure_client_decode.sh` compiles `AtlasCore` and measures
   `RuntimeClient.received` with a 6 MB frame followed by a 100-byte
   frame: the small frame's delay. Both print the bars and exit 1 past
   them, like `measure_tile_render.sh`. `verify.sh app` runs them.
6. `measure_load.py`: add a `--profile idle` (10 tasks, no input, 60 s:
   runtime CPU and request counts) so the runtime's share of the idle
   bar is measured without the app.

**Checks.** Core tests for `PerformanceLog` (counters, histograms, the
report's JSON shape), the two harnesses (exit 0), `verify.sh app` and
`fast`, a private Debug build and a private Release build (exit 0).
**Size.** L. **Docs.** DEVELOPMENT.md (measuring speed: the scheme, the
routine, the harnesses, where reports go), the checklist section.
**Probe (for the reviewer):** does the recorder allocate per event when
idle; can the finer probe itself cost frames (it runs only while
recording); does the report contain any prompt, output or path of the
user's beyond the project names (it must not); is the `queuePendingDisplay`
patch recorded in `ATLAS_PATCHES.md` with the vendor check updated.
**Hands-on (the user):** the first report, Release, before any SP fix:
the "Today" column of the bars table filled from it, in this file's
Status.

## SP1: typing

**Goal.** A keystroke's echo arrives and is drawn within the bars: the
terminal waits for output instead of sleeping, and the main thread does
only `feed`.

**Steps.**
1. `TerminalPresentation.swift:157–197`: when `output_wait_v1` is
   offered, `session.output(after:, wait_ms: 2000)`; no sleep between
   polls; on `hasMore`, poll again at once. A timed-out wait (the
   runtime answers empty at 5 s at most) loops. Hidden presentations
   use the same loop (they wake only on output, decision 4). Without the
   capability, today's 100 ms sleep. `isAwaitingReply`'s 1 s back-off
   stays for a late reply. `session.stop` already wakes waiters
   (SH7).
2. The input path (`:250–273`): the transport's `send` becomes
   `nonisolated` with its own serial executor (an actor
   `TerminalTransportActor`), so the JSON encode and base64 leave the
   main actor; the queue keeps order; allow **two** `session.input`
   requests in flight (the runtime applies them in arrival order on one
   stdin; add the ordering test: 10,000 single-byte sends arrive in
   order through the fake transport under contention). The 64 KiB cap
   stays.
3. The feed path (`:199–219`): decode every chunk's base64 in the
   detached decode task (the page is already decoded there); on the
   main actor only `feed(byteArray:)` per chunk, then **once per page**
   `contentChanged()`, `updateLatestButton()`, `noteContent()`. Measure
   with `measure_terminal_path.sh`: the 64 KiB page's main-actor time
   before and after.
4. `TerminalRegistry.presentation` (`:22–45`): stop allocating a
   transport and running `update(state:)` on every `updateNSView`; do
   it when the session or state changed (compare a revision).
5. Runtime: nothing new; `test_output_wait.py` already covers
   `wait_ms`. If the harness shows the 40 ms output batch dominating a
   waited reply, SH7's rule already stores at once for a waited task;
   verify with `scripts/test_output_wait.py` and leave it.

**Checks.** Terminal tests (with the new ordering test),
`measure_terminal_path.sh` (feed main-actor time per 64 KiB page ≤ 2 ms
`-O`; wake-to-feed ≤ 1 ms with an immediate transport),
`test_output_wait.py`, `measure_load.py` at 10 and 20 agents (its
targets), a private Debug build (exit 0). **Size.** M. **Docs.**
ARCHITECTURE.md ("Terminal output": the wait, the two in-flight inputs,
what runs on the main actor); PROTOCOL.md's `wait_ms` note says the app
uses it. **Probe (for the reviewer):** can two in-flight inputs ever be
written to stdin out of order (the client's `writes` queue is serial:
show it); does a hidden terminal with a `wait_ms` outstanding hold a
poll slot that a visible one needs (`polls` lane is per key); on
disconnect, are waiters cancelled so reconnection doesn't double-poll.
**Hands-on (the user):** the routine's typing part; the bar's two rows.

**Status (November 9).** Landed on `main` as `043f0410` (originally
`sp/typing`, stacked on SP0). Offline, `-O` (`measure_terminal_path.sh --enforce`, now in
`verify.sh app`): a 64 KiB page's main-actor time p50 2.6 → 1.5 ms (1 MiB
42 → 24 ms), wake-to-feed p50 59 → 0.05 ms with the wait (55–59 ms without
it, an older runtime). Beyond the steps, the per-line scroller update is held
for the page and SwiftTerm is built without run-time exclusivity checks
(ATLAS_PATCHES.md); feed alone stayed at 2.0 ms without them. Idle (10
waiting tasks, debug runtime, the app's polling modelled): runtime CPU 3.1 →
2.2 %, requests 99 → 11 a second (`build/SP1/idle-*.log`). The user's
Release report: not measured.

## SP2: no reply waits behind a big one **[Opus 5.5 or Fable 5.1, high+]**

**Goal.** The runtime client decodes replies concurrently, so a map page
or a large Changes reply never delays a terminal reply by more than 5 ms.

**Steps.**
1. `RuntimeClient.received` (`RuntimeClient.swift:197–225`): on the
   serial queue, frame only. Find the `id` without a full decode: the
   runtime writes replies with `"id"` as the first member (change
   `server.rs`'s reply construction to a struct whose field order puts
   `id` first, or write the prefix by hand; PROTOCOL.md states the
   rule: "a reply's first member is `id`"); the client scans the first
   64 bytes for it and falls back to a full decode when the prefix
   isn't there (old runtimes). Hand the raw `Data` to the waiting
   request; the lane bookkeeping stays on the queue.
2. `request()`'s continuation receives `Data`; the typed `decode(T)` runs
   in the caller's context (the inspection queue's detached task, the
   snapshot's nonisolated context). The generic `JSONValue` path remains
   for callers that want it, decoded on a concurrent queue, not the
   state queue.
3. `InspectionReply.prepare` (`InspectionQueue.swift:257–303`): cost
   from the raw byte count (`data.count * 3`), no re-encode.
4. Request encoding (`:292`): move the `JSONEncoder` off the caller when
   the caller is the main actor (encode on the `writes` queue; the
   terminal's `send` already left the main actor in SP1, so this is for
   resize, saves and the store's requests).
5. `measure_client_decode.sh` (SP0) is the bar; add a Core test that a
   100-byte reply arriving after a 6 MB reply is delivered first when
   its request was made first (ordering of delivery is by arrival, but
   the small one's *decode* no longer queues behind).

**Checks.** Core tests (RuntimeClient's existing and the new ones),
`measure_client_decode.sh` (≤ 5 ms), `verify.sh app`, `measure_load.py`,
the inspection-coordinator harness, a private Debug build (exit 0).
**Size.** M–L. **Docs.** PROTOCOL.md (the `id`-first rule), ARCHITECTURE.md
("Runtime client": framing on the state queue, decoding at the caller).
**Probe (for the reviewer):** can a reply with a forged or missing `id`
prefix be mis-delivered (the fallback decodes fully; a mismatch between
prefix and full decode is a protocol error, logged, the frame dropped);
do timeouts still release lanes when the decode fails; does any caller
decode on the main actor now that it receives `Data` (grep every
`request(` site).

**Status (November 9).** Landed on `main` as `e8237951` (originally
`sp/decode`, stacked on SP1). The runtime writes `id` first (`protocol::Response`'s field order,
with a test); the client's state queue only frames and reads the `id` from
the leading scalar members within 64 bytes (an older runtime: a full
envelope decode there); replies decode on a concurrent queue (`request`,
`request(…, as:)`) or at the caller (`requestReply`, the inspection queue,
cost from bytes); requests encode on a serial encoding queue. Offline, `-O`
(`measure_client_decode.sh --enforce`, now in `verify.sh app`): a small
reply behind a 6 MB page waits p50 669.6 → 0.1 ms, max 719.2 → 0.1 ms (the
page's own decode stays about 0.66 s, off the queue). Also, from SP1's
review: `session.input` sits outside the 32-request bound, and a chunk
refused before sending goes back in front (the next is sent only once the
previous is on its way). The user's Release report: not measured.

## SP3: dragging a divider moves only the panes

**Goal.** A divider drag and Focus Map/Details change pane widths at the
refresh rate without re-running `ContentView.body`; the map and terminal
hold their content during the drag and lay out once at rest.

**Steps.**
1. `Atlas/Views/WorkspacePanesView.swift` (new): the three-pane
   container, taking the navigator, documents and inspector as
   `@ViewBuilder` closures, owning the live widths in an `@Observable
   PaneLayout` (new, in `Atlas/Models/`): `navigator`, `detail`, the
   drag's `live` overrides, `hasSelection`, and the saved
   `WorkspacePaneState` it reads. `ContentView.body` builds the three
   children and passes them; the dividers (`paneDivider`, moved here)
   write `PaneLayout.live*`, which only the container observes. Release
   writes the store (`setNavigatorWidth`/`setDetailWidth`) as today.
   `ContentView.swift` shrinks (it is at its limit; the move lowers
   `file_sizes.txt`).
2. The children must not depend on the width through `ContentView`'s
   `@State`: `displayedPanes` (`:32–37`) goes; anything that read it
   (the navigator's `.clipped()` width, the inspector's width) reads
   `PaneLayout`.
3. The map canvas during a drag: `WorkspaceCanvasView` learns a
   `isResizing` from `PaneLayout` (set during a drag and live window
   resize, cleared 120 ms after rest, the terminal's `settleDelay`):
   while set, the canvas keeps its camera and scene and only clips;
   on clear, one re-fit (removes the Known limit "a zoom in progress
   restarts"). The terminal already holds (`ManagedTerminal`); check
   its `reportColumns` async write doesn't publish
   through the store per step (it writes SessionInspector `@State`; make
   it write `PaneLayout` or fire on settle only).
4. Focus Map / Focus Details / restore: no animation (decision 3);
   confirm one layout pass with SP0's `body.ContentView` counter (≤ 1
   per switch).
5. SP0 counters: `body.ContentView` during a 5 s drag = 0;
   `body.WorkspaceCanvasView` ≤ 2 (start, settle).

**Checks.** Core tests for `PaneLayout` (clamping as
`WorkspacePaneWidths`, live override precedence, settle), the existing
`WorkspacePresentation` tests, the map harness, `verify.sh app` and
`fast`, a private Debug build (exit 0). **Size.** M. **Docs.**
ARCHITECTURE.md ("Window layout": the container owns live widths; the
store holds saved ones). **Probe (for the reviewer):** does any
`focusedSceneValue` or menu depend on the live width (it must not); does
a drag that ends off-window still release and save; keyboard ←/→ and the
double-click reset still work; VoiceOver's divider actions kept.
**Hands-on (the user):** the routine's drag part; the two drag rows of
the bars.

**Status (November 9).** Landed on `main` as `6e54ebdd` (originally
`sp/panes`, stacked on SP2). `WorkspacePanesView` (new) lays out the panes and owns the
dividers; the live widths live in `PaneLayout` (AtlasCore rather than
`Atlas/Models/`, so Core tests reach it), which `ContentView` holds but
never reads; release saves through the store as before, and a cancelled
gesture (`@GestureState`) or a pane hidden mid-drag saves too. The map
holds its size behind `PaneResizeHold` (applied where `DocumentView`
places it, so `WorkspaceCanvasView.swift` is unchanged) during a drag or
live window resize and gets one new size 120 ms after rest. The
terminal's `reportColumns` needed no change: it writes SessionInspector's
`@State` (not the store), only on a non-held layout. Offline, off screen
(`scripts/test_panes.sh`, in `verify.sh app`): 100 drag steps,
`body.ContentView` +0, pane bodies +0, the map's sizes +0 during and +1 at
rest, `body.WorkspaceCanvasView` ≤ 2; release 1 pass (the save); Focus
Map / Details / Restore 1 pass each; negative controls (the parent reading
the live width; no hold) fail it. `ContentView.swift` 1,057 → 983 lines.
The user's Release report: not measured.

## SP4: a tick redraws what changed **[Opus 5.5 or Fable 5.1, high+]**

**Goal.** A snapshot, activity read or inspection result re-runs only
the views whose data changed: no row of another task, not the window.
Idle, the window's body runs at most twice a minute.

**Steps (two tickets, SP4a then SP4b).**

**SP4a: the Tasks list and its rows.**
1. `Atlas/Models/TaskRowModel.swift` (new): one `@Observable` object per
   session id, owned by a `TaskRowModels` registry on the store, holding
   exactly what `AgentTaskRow` draws: name, state, busy, the attention
   kind, the Changes counts, the coordination note, the last-touch
   line, the help and accessibility strings (built once when inputs
   change, not per pass). `apply` (snapshot), `pollActivity` and the
   inspection result path update the row model whose session changed,
   comparing before assigning.
2. `AgentTaskRow` (`AgentPresenceViews.swift:582+`) takes its
   `TaskRowModel` and no `@EnvironmentObject`; its `TimelineView(.periodic
   30 s)` stays (relative times). The `.help()` string from the model.
3. `orderedTasks` (`ContentView.swift:447–451`) and the per-project
   filters: computed in `WorkspaceModel` once per `sessions` change
   (keyed by a revision), published as an ordered array of ids; the
   list's `ForEach` runs over ids and looks up models.
4. Decision 5: `InspectionCoordinator.tick` (`:903–905`) polls Changes
   every 3 s for the selected task and tasks whose rows are visible
   (`onAppear`/`onDisappear` of the row report visibility to the
   coordinator), every 15 s otherwise, behind `offscreenChangesInterval`.
5. SP0 counters: a snapshot changing one task's state → `body.AgentTaskRow`
   +1, `body.ContentView` +0; an inspection result for task A →
   `body.AgentTaskRow` +1 (A's), none for B.

**SP4b: the store stops forwarding.**
1. `AtlasStore.swift:268–277`: remove the seven `objectWillChange`
   forwards, one at a time, each with the views that broke moved to
   observe the sub-model directly (`@ObservedObject` for the
   `ObservableObject`s, or migrate the sub-model to `@Observable` where
   its observers are few: `sessionReviews`, `workspaceFiles`,
   `workspaceRecovery` first; `workspace` and `inspections` last, they
   have the most observers). Each step: Debug build, the harnesses, the
   SP0 counters.
2. The 35 `@Published` on `AtlasStore`: group the ones that change
   together per tick into one `@Observable` snapshot object (`StoreTick`:
   projects, sessions summary, agents, tools, runtime state) so a tick
   publishes once; the rare ones (sheets, alerts, requests) stay.
   `AtlasStore.swift` is at its limit: the groups move to
   `Atlas/Models/AtlasStore+Tick.swift`, `+Agents.swift` etc. (each a
   new file in `project.pbxproj`), lowering `file_sizes.txt` for
   `AtlasStore.swift`.
3. SP0 counters, idle, 10 tasks, 60 s: `body.ContentView` ≤ 2;
   `publish.AtlasStore.*` total ≤ 70 (one per second from the snapshot,
   only when something changed) with `publish.AtlasStore.inspection` = 0.

**Checks (each).** Core tests, the session inspector, inspection
coordinator and workbench harnesses, the map harness, `verify.sh app` and
`fast`, a private Debug build, `measure_load.py` (exit 0). **Size.** SP4a
M, SP4b L. **Docs.** ARCHITECTURE.md ("State and observation": who
publishes what, who observes it; the off-screen interval). **Probe (for
the reviewer):** does any view read a sub-model through the store
without observing it now (a stale view that never redraws: the
harnesses' "a change shows" tests, and grep each removed forward's
observers); do row models leak when a task is archived (the registry
drops them with the session); does the off-screen interval ever hold the
selected task's Changes (never); does an `@Observable` migration drop a
`Combine` sink something else used (`AtlasStore.swift:256–368` wires
sinks). **Hands-on (the user):** the routine's idle minute; the idle
rows of the bars.

**Status SP4a (November 10).** Landed on `main` as `70ddf13d` (originally
`sp/rows`, stacked on SP3). Each row draws its `TaskRowModel` (`Atlas/Models/TaskRowModel.swift`:
one `TaskRowContent` value with the help and VoiceOver strings, built by
`TaskRowContent.make`) and a `TaskRowActions` handle; no
`@EnvironmentObject`. `TaskRowModels` refreshes every model once per
run-loop turn after a publish of the store, `workspace`, `inspections` or
`sessionReviews` (each subscribed directly, so SP4b can remove the forwards)
or a change of the activity board (observation tracking), assigning only
changed values and dropping models of tasks no longer listed. Deviation:
one coalesced refresh of every row rather than a write at each of the
snapshot, activity and inspection sites, so no input (selection, merges,
agent names, busy) can go stale and `AtlasStore.swift` stays under its
limit (1,473 → 1,470). `TaskListView` (`Atlas/Views/TaskRowViews.swift`,
its own lazy stack: a parent's lazy stack doesn't make a child's rows lazy)
takes ordered IDs (`TaskListOrder`, cached per sessions revision in
`WorkspaceModel.taskOrder`) and is `Equatable`. Decision 5:
`InspectionCoordinator.rowVisibility` (`TaskRowVisibility`, counting
appear/disappear) gives off-screen tasks 15 s, the selected task and shown
rows 3 s. Offline, off screen (`scripts/test_task_rows.sh`, in `verify.sh
app`): 9 of 30 rows made and reported shown; a snapshot changing t03's state
→ `body.AgentTaskRow` +1 (t03), `body.TaskList` +0; a Changes result for t05
→ t05 +1 only; an activity-board change → its row +1, parent +0; selection
→ the two rows involved; an unchanged snapshot → +0; a removed task's model
dropped; control (rows observing the store, as before) 11 row passes on the
same snapshot. While the forwards remain, the window's body still runs once
per store publish (the stand-in's `body.ContentView` +1 per snapshot): SP4b's
part. The user's Release report: not measured.

**Status SP4b (November 10).** Landed on `main` as `7d5dfc6f` (originally
`sp/store`, from `main` with SP4a). The seven forwards are gone; nothing forwards a
sub-model's change through the store. Every root installs the store and
its seven sub-models (`View.atlasStore`, `StoreEnvironment.swift`), and each
of the 47 views that observe the store declares an `@EnvironmentObject` for
each sub-model it reads, directly or through a store helper
(`scripts/check_store_observers.py`, in `verify.sh fast`, with a control).
The window (`ContentView`) observes only the store, the workspace and the
workbench; what reads the inspections, Changes, listings and the map moved
into `NavigatorRails.swift` (`TaskListSection`, `ExplorerRail`,
`ProjectRail`, `WorkspaceActionsPublisher` for the menus' availability and
Back/Open); the canvas's memo follows `AtlasStore.anyChange`. The store's
per-snapshot properties are one `StoreTick` (`StoreTick.swift`), assigned once
per `apply` (`batchTick`) and only when changed. Deviation: the sub-models
stay `ObservableObject`s observed as environment objects rather than
migrating any to `@Observable` (one mechanism, the same behaviour for every
reader, no Combine sink lost: `TaskRowModels` and the store's own sinks keep
theirs). The counters: `publish.AtlasStore.*` is the store's own
(`snapshot`, `activity`, `own`); sub-models count as `publish.<Model>`
(`publish.AtlasStore.inspection` no longer exists: nothing forwards).
Offline, off screen (`scripts/test_store_idle.sh`, in `verify.sh app`): the
window and its stand-in observe the same three; 60 idle ticks (unchanged
snapshot through the real `WorkspaceModel.update`, `InspectionCoordinator.update`
and `StoreTick`, a coordinator publish, Changes for an unselected task) →
`body.ContentView` +0, store publishes 0, the Changes observer +60; a changed
snapshot (a draft, an agent name, a task ending) → one store publish,
`body.ContentView` +1; controls (the forwards put back; the window observing
the inspections) → +60. `AtlasStore.swift` 1,470 → 1,422,
`WorkspaceCanvasView.swift` 1,837 → 1,821, `ContentView.swift` 969 → 774.
The user's Release report: not measured.

## SP5: switching tasks

**Goal.** Clicking a task shows its terminal, with its content, within
50 ms and without a blank frame; the inspector's other parts follow.

**Steps.**
1. `SessionInspector.swift:41–46`: drop `.id(sessionID)` on
   `ManagedTerminal`; `TerminalHostView` keeps living and `install`s the
   newly selected presentation's `TerminalView` (the registry already
   retains it; `bind`/`install` exist in `ManagedTerminal.swift`),
   removing the old one in the same layout pass. Size applies at once
   (no hold on a switch; the hold is for drags).
2. The inspector swap by `switch … .id` (`ContentView.swift:645–659`):
   keep one `SessionInspector` across session switches (its `@State`
   reset explicitly by `onChange(of: sessionID)`), so the switch doesn't
   rebuild the inspector's view tree; measure with `body.SessionInspector`.
3. The Changes and diff for the new selection are usually cached (every
   task is polled); show the cached review at once and refresh behind
   (`AtlasStore.swift:354–359`, `onPresentationChange`); never clear the
   pane to "Loading" when a cached value exists.
4. `TerminalRegistry` (`:22–45`): `trimStopped` not on every
   presentation call (keep a count; trim when past the limit).
5. SP0's switch latency and the "no blank frame" check (a `draw` with
   content before any `draw` without).

**Checks.** Terminal tests (install/uninstall ordering, a switch during
output loses nothing), the session inspector harness, `verify.sh app`, a
private Debug build (exit 0). **Size.** M. **Docs.** ARCHITECTURE.md
("Terminal hosting": one host, many presentations). **Probe (for the
reviewer):** does the old presentation's view keep a strong reference to
the host (a leak per switch); is first-responder status moved to the new
view so typing continues; does a switch while the old terminal is in
live resize apply the right size to the new one; accessibility (PF5)
still reads the new content. **Hands-on (the user):** the routine's ten
switches; the switch row of the bars.

**Status SP5 (November 10).** Landed on `main` as `eb75f9b3` (originally
`sp/switch`, stacked on `sp/store`). One `TerminalHostView` for every task:
SessionInspector's `ManagedTerminal` lost `.id(sessionID)`, and
`ManagedTerminal` resolves the selected task's presentation on every
update; `TerminalHostView.bind` removes the old presentation's view and
installs the new one in the same call, which sizes it at once (also while
the old one was held mid-resize), reports its columns afresh, moves the
keyboard to it when the old terminal had it and posts an accessibility
layout change. The presentation holds its host weakly; a switched-away,
ended, evicted presentation and its view are freed (Terminal test). One
SessionInspector across switches (ContentView already keyed it by kind);
its only `@State`, `terminalColumns`, is kept (it describes the host; the
reset cost a pass); the header's popovers and the name field stay keyed by
the task; Changes stays rebuilt per task (deviation: its Discard… and
Merge… confirmations name one task's files). Step 3 needed no change:
`prepareDiff` keeps a cached diff for the same file and a refresh replaces
it only on its answer (now checked in `test_session_inspector`). Step 4:
`trimStopped` counts ended terminals and returns under the limit before
sorting. Offline, off screen (`test_session_inspector.sh`, built `-O`: a
stand-in window with the real `ManagedTerminal`, host and SP0 stamps):
ten switches among three visited tasks → 0 hosts made, one
`body.SessionInspector` each, `terminal.switch.blank_draws` 0,
`terminal.switch.drawn` p50 3.5 ms, max 4.8 ms (a lower bound: the window
holds only the inspector); control (`.id(sessionID)` back) → a host per
switch. Not a bar: a first visit draws one blank frame before its replay
arrives (its presentation is made on that visit). The user's Release
report: not measured.

## SP6: launch

**Goal.** Projects and tasks are on screen within a second of launch, and
the selected terminal shows its replay within 1.5 s; nothing on the main
thread waits for the login shell.

**Steps.**
1. `Runtime/src/tools.rs:13`: `tools.check` no longer waits for the login
   environment. It probes with the environment at hand (the runtime's
   own `PATH` plus the Homebrew, `/usr/local` and MacPorts folders it
   already adds) and reports `login_environment_pending: true` until
   `login_env` finishes; the app re-requests `tools.check` once when
   the snapshot (which gains `login_environment_ready`) flips, so a
   provider found only through the profile's `PATH` appears a few
   seconds later instead of blocking everything. `server.rs:308` moves
   `tools.check` off the control loop to an inspection worker (it is a
   read; its deadlines are 2 s each).
2. `AtlasStore.connect` (`:419–522`): the layout and geometry reads
   (`configureLayoutStorage`, `architectureMap.configure`,
   `configureAgents`) run on a background task and apply on the main
   actor; `Process.run()` is synchronous (`RuntimeClient.swift:147–169`): run it
   and `handshake()` off the main actor. The first `snapshot` goes right after
   `hello`; `loadTools` and the capability awaits run alongside, not
   before. The window shows "Starting…" only while the first snapshot
   hasn't come.
3. Terminal replay at launch: the selected task's presentation is
   created first (`terminalRegistry.update` ordering) and its first
   `session.output(after: 0)` sent before the others'.
4. Runtime `serve` start (`server.rs:3300–3420`): measure the integrity
   check and migrations on a 28 GB data folder (`PRAGMA quick_check`
   instead of `integrity_check` when the previous shutdown was clean,
   recorded in metadata); the reconciliation capture and the tmp sweep
   stay but are timed in the log (`startup_ms` fields in `hello`).
5. SP0's launch stamps are the bar; `measure_load.py` gains
   `--profile launch` (runtime start → `hello` → first `snapshot`
   answered, with 10 tasks retained).

**Checks.** `test_runtime.py` (a `tools.check` before the login
environment answers with `pending`, then complete), Core tests for the
re-request, `verify.sh runtime` and `app`, a private Debug build (exit
0). **Size.** M. **Docs.** ARCHITECTURE.md ("Startup": the order, what
waits for what), PROTOCOL.md (`login_environment_pending`,
`login_environment_ready`, `startup_ms`). **Probe (for the reviewer):**
can a task start before the login environment is ready and get the
basic environment (today it waits, `server.rs:1567`: keep that wait);
does the early `tools.check` ever mark a provider missing permanently
(the re-request replaces it); does `quick_check` skip a corruption the
old check caught after an unclean shutdown (only used after a clean
one). **Hands-on (the user):** two relaunches with recording on; the two
launch rows.

**Status SP6 (November 10).** Landed on `main` as `4f2f2c7d` (originally
`sp/launch`, stacked on `sp/switch`). (1) `tools.check` never waits for the login
shell: it looks on the PATH at hand and says `login_environment_pending`;
the snapshot says `login_environment_ready`, and the app asks once more
(`ToolsRecheck`, Core-tested; a failed recheck is retried on later
snapshots, at most three times); meanwhile an agent not found yet reads
"Noon is still looking for …". It runs on a lane of its own
(`server/startup.rs`; not a shared inspection slot; at most 4). Task
starts, Git writes and `providers` keep their waits. (2) The runtime's
process starts off the main thread (`AtlasStore.startRuntime`) while the
layout, panes, workbench and agent names are read off it (`LaunchReads`,
applied on main); after `hello` the capability flags (local reads, no
request; deviation: kept before the first snapshot, since they connect
the readers it feeds), then `tools.check` and the first snapshot together;
"Starting…" until that snapshot is applied. (3) The snapshot makes the
shown terminal's presentation (`TerminalRegistry.update(selected:)`,
Terminal-tested), so its replay is the first asked for; no other is made
at launch. (4) The start runs `quick_check` only after a clean shutdown
(a `clean-shutdown` file beside the database, written as `serve` ends
normally, never a database write, and removed by the next start before it
opens the database) and the full `integrity_check`
otherwise (a first start of this version, a crash, `kill -9`; tested);
before SP6 every start ran `quick_check`, so a clean start costs the same
and an unclean one more (1 GB of output, warm cache: quick 139 ms, full
145 ms, `build/SP6/database-check-1GB.log`; the user's 28 GB folder is
mostly workspaces, not measured). `hello`'s `startup_ms` and the log time
each step. (5) `measure_load.py --profile launch` (10 retained tasks,
`tools.check` sent first, the snapshot right behind it, as the app asks;
same script on both binaries, quiet Mac): first snapshot 250 → 23 ms
(behind the check: 230 → 0.7 ms); `tools.check` 229 → 185 ms, now
pending with the login shell read at ~210 ms; runtime start 10–13 ms.
The user's Release report (window, first snapshot, terminal drawn): not
measured.

**Runtime validation continuation (November 10).** The incomplete runtime
run's fake-Claude failure was reproduced: if the other task registered
before the first prompt hook, the hook correctly returned a coordination
note and the fixture's empty-stdout assertion killed its own provider.
Repair `a399e8e` validates the documented hook JSON and sends the first
prompt after the second task is running, exercising that ordering. Failed
input and missing acknowledgements now include the private terminal's
traceback. The focused case passes; restoring only the old assertion
fails the ordered negative control. Final fast/runtime gates exit 0
(58 runtime suites, 892 cases reported, 26 optional skips; synthetic
oracles 18 passed with 12 corpus cases skipped). Fresh fixture review:
no blockers or majors; privacy and both terminal-continuity assertions
preserved. App/private Debug evidence was reused because product/build
source is unchanged. Logs and reviews: `build/Resume-20261110/`.

## SP7: one clock for the animations

**Goal.** Twenty working agents cost under 6 % CPU idle: the pulses on
rows, capsules and tokens share one clock instead of a `keyframeAnimator`
each.

**Steps.**
1. `Atlas/Views/PulseClock.swift` (new): one `TimelineView(.animation)`
   at the window level publishing a phase (0–1 over the pulse period)
   through an `@Observable` only pulse views read; paused when no
   agent is working or the window is occluded (`NSWindow.occlusionState`).
2. `WorkingPulse` (`AgentPresenceViews.swift:54`), `WorkingCapsulePulse`
   (`:89`), `AgentRowMark` (`:552`) and the busy token ring
   (`WorkspaceCanvasView`) draw from the phase; the per-row
   `TimelineView(.periodic 30 s)` for relative times becomes one
   window-level 30 s tick the rows read (UI5 made them redraw already).
3. The agent trails' `Task` with two sleeps per move (UI7's leftover)
   ride the same clock.
4. SP0: CPU during the idle minute with 20 working agents (20 Shell tasks running `while sleep 1; do echo; done`, started by the
   user: working without flooding).

**Checks.** The map harness, `verify.sh app` and `fast`, a private Debug
build (exit 0). **Size.** S–M. **Docs.** ARCHITECTURE.md (one line under
"Window layout"). **Probe (for the reviewer):** does the clock run while
nothing pulses (paused); does reduce-motion (`accessibilityReduceMotion`)
still stop the pulses; are phases continuous across a row's appearing.
**Hands-on (the user):** the 20-agent row.

**Status SP7 (November 10).** Landed on `main` as `16b17370`, repaired
in `01b4c91f` and `7b429a36` (originally `sp/pulse`, from `main` with
SP0–SP6). The November 10 continuation's fresh review found no blockers
or majors and confirmed both repairs; evidence in
`build/Resume-20261110/sp7-review.md`. (1) `Atlas/Views/PulseClock.swift`: one `@Observable
PulseClock` driven by one display link (`PulseClockView`, installed once at
the window's root in `AtlasApp`) at 30 Hz (`framesPerSecond`; the review's
repair, below), not a `TimelineView`: it publishes `glow` and `breath`,
sampled from SwiftUI keyframe timelines equal to the old keyframes (1.5 s
and 1.4 s; largest difference 8e-15), quantized (opacity 1/255, growth
1/256) and written only when changed (nothing during the glow's 0.5 s
rest); `time`, for trails, is written only while one fades. It runs only
while a pulse view is shown (each holds a token on appear) or a trail
fades, the window is neither occluded nor miniaturized, and Reduce Motion
is off; a watchdog stops it when shown pulses haven't read it for 60
frames (2 s at 30 Hz; frames, so a stall never trips it) (a hold never released). `pulse.clock.frames` counts its frames in the
performance report. (2) `WorkingPulse` and `WorkingCapsulePulse` (moved
into `PulseClock.swift` so the harness can compile them) and
`AgentRowMark`'s bar read it in one small modifier or view each, so a
frame re-runs only those; the token's outline is drawn outset
(`Capsule().inset(by:)`), no longer padded, so its growth changes no
layout. Every working agent now pulses in step, and a row made mid-cycle
draws the shared phase. The rows' relative line (`TaskRowMetaLine`) reads
one 30 s tick (`relativeNow`, refreshed when the window shows again)
instead of a `TimelineView` per row. (3) Trails fade on the clock
(`AgentTrailLine`: 0.8 for 80 ms, ease-out over 1 s, as before; at 30 Hz
about 2 frames held, then 30 fading) instead of a `Task` with two sleeps
per move; with Reduce Motion they go after 1.08 s without fading, by one
wake. (4) Offline, `scripts/test_pulse_clock.sh` (in `verify.sh app`): 60
pulse views (20 agents) hold one display link; paused with none working,
occluded, Reduce Motion, stale readers; a frame in the glow's rest writes
nothing; a bar made at the breath's trough renders alpha 0.44 where the
old animator made then renders 1.0; frames don't invalidate relative
times. Its CPU report (off screen, not a bar; on-screen compositing not
measured): main-thread work per frame, unpaced, 0.43 ms for the 60 views
against 0.27 ms for one update of the 60 old animators, so 12.9 ms/s at
30 Hz against 16.2 ms/s for the old at 60 Hz and 32.3 at 120 Hz. The
first version (60 Hz, padded outline, one switching modifier) took
0.48–0.63 ms a frame, about 30 ms/s, more than the animators: the fresh
review's major, repaired. Paced by a 30 Hz timer (the display link gives
no frames off screen) the clock reads 6.9 % of a core, which includes
low-clock-core time and has no paced old counterpart; paused, 0.0 %. The
20-agent idle CPU (≤ 6 %): not measured (the user's Release report).

## Order

FD1 → FD2 → FD3, on their own branches, any time. SP0 → SP1 → SP2 → SP3
→ SP4a → SP4b → SP5 → SP6 → SP7. After SP0 the user's first Release report
fills the "Today" column; after SP4b and after SP7 a report again. SP1
and SP3 are the two the user feels most and can land in the first days.
About a week and a half of executor days in all, FD and SP in parallel
about a week.

## Done when

- FD: a plain folder and an unborn repository become projects through
  the sheet in Play, with the heavy folders left out and the user's
  identity used; cancel and a killed Noon leave no half repository; the
  checklist rows pass (the user's hands-on); Help says what Noon does.
- SP: the user's Release report after SP7 meets every row of the bars
  table or this file records the misses with their numbers; the offline
  harnesses are in `verify.sh app`; no Terminal, load, render or soak
  check regressed.
- ARCHITECTURE.md describes the terminal path, the client's decoding,
  the pane container, the observation model and startup as they now
  are; the worktable's Known limits lose "a zoom in progress restarts"
  and gain the off-screen Changes interval.

## Sources

The two Explore reports of November 9, 2026 (file and line references
above); HISTORY.md's PF1–PF7, UI7–UI10 and LM8a entries; FOLLOW_UPS.md;
SSH_SPRINT.md (SH7's `wait_ms` measurement and the terminal polling
plan); `docs/ISO.md`; Git's `git-init`, `git-check-ignore` and
`git-worktree` manual pages (Apple Git 2.54, `/usr/bin/git`). No external
write-up was consulted for the VS Code bars; they are stated as Noon's
own targets.
