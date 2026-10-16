# Atlas

A native macOS orchestrator for installed coding agents, local projects, isolated workspaces, and a live project map.

Open **atlas.xcodeproj**, choose **atlas → My Mac**, and Run. Xcode builds and embeds the Rust runtime automatically.

## Available now

- Durable projects, drafts, session records, lifecycle journal, and bounded terminal history in SQLite.
- Versioned, asynchronous Swift–Rust protocol; one runtime owner per data directory.
- ISO creates a unique, locked Git workspace for each session. Failed operations preserve files; stopped sessions keep their workspaces.
- Real PTYs with interactive SwiftTerm terminals, input, resizing, interrupts, stop, and process exit reporting.
- Installation discovery for Claude Code, Codex, Gemini CLI, OpenCode, and zsh, plus arbitrary executable/argument launches. Existing user environment and logins are reused.
- Process supervision, bounded queues, shutdown escalation, parent-disconnect cleanup, and conservative crash recovery.
- Real workspace changes and selectable diffs against each workspace’s starting commit, including committed, staged, unstaged, and untracked files.
- An evidence-backed systems map that refreshes as files change: systems, connections and their proof, coverage details and session-linked changes. Named areas created by older versions stay visible but can no longer be edited.
- Resizable, hideable and restorable workspace panes, focus controls, search and saved layout.
- Explicit review, merge and retained recovery controls for committed workspace changes.
- Claude task submission and conservative observed working/input/approval/response-finished states through a session-only local plugin; a version-scoped Codex activity adapter.
- Global attention for observed provider events, errors, unsuccessful exits, and interruptions. Closing the window leaves sessions running; Quit offers keeping Atlas running or stopping sessions.

Add a Git repository with an initial commit. For Claude Code, use **New task → Run with Claude** to send the instructions directly into an isolated session. Codex 0.160.0 and later, including new releases, also receive the instructions directly; Atlas observes tools, approvals and finished turns through Codex hooks that you trust once, shows process status when a version’s hooks aren’t available, and shows “Waiting for Codex status” instead of a stale status when a Codex update sends an event it can’t read. Existing installations, authentication, and permission settings are reused. Respond to questions and approvals in the embedded terminal. Optional target areas are saved context; they do not restrict file access or establish observed edits. Experimental providers and custom commands use **Save draft → Run…**; activity detail depends on the supported provider and version, with process status retained when observation is unavailable.

Use the map to browse source groups and logical areas, select a connection to inspect its evidence, and open associated sessions. Use a session’s changes view to review its entire delta from creation, including committed changes. Explicit merge controls recheck the selected commits before writing. Renames currently appear as deletion/addition pairs, ignored new files are excluded, and previews are limited to 256 KiB with an explicit notice. Binary changes are listed without a text preview.

Use **Layout** to show, resize, focus and restore panes or reset the saved layout. These presentation controls preserve running sessions. Removing a task hides it while keeping its history; when its work is merged, Atlas offers to delete its workspace too, and removing a project offers the same for its finished tasks. **File → Workspace Cleanup…** lists every stored workspace with its size and cleans up all ready ones with one confirmation: the workspace's files (including ignored build output), its Git registration and its merged branch. Uncommitted or unmerged work is never removed, and no recovery copy is created. Close external editors and terminals until deletion finishes. **Atlas → Remove All Atlas Data…** removes everything Atlas keeps, including its folder and lock in each project's `.git`, and quits. See the [cleanup plan](docs/CLEANUP_PLAN.md).

Claude observation applies to newly launched observed sessions. Existing terminal sessions cannot gain hooks without a new launch. `Response finished` means a turn ended, not that tests passed or the task is complete. When hooks are unavailable or disabled by provider policy, inspect the terminal; Atlas does not guess status from screen text. Generic terminals display `Terminal open` while the process lives.

Static connections describe the supported observed source inputs, not runtime calls or verified deployment architecture. JS/TS/web, Python, Swift, Go and Rust each have bounded static subsets; other languages remain inspectable through inventory and grouping. See [language coverage](docs/REPOSITORY_INDEXING_COVERAGE.md).

Provider conversation attachment/resumption, verified test-result ingestion, further language/provider adapters and execution after full app exit remain outside the current release scope. Codex 0.160.0 and later support automatic task submission and hook observation, so Codex updates keep working; `scripts/check_codex_hooks_upstream.py` reports whether a new Codex release changed the hook code Atlas relies on. See the [provider contract](docs/PROVIDER_RELEASE_CONTRACT.md) for tested versions and pending authenticated acceptance. Sample projects and provider activity stay labeled as demos.

## Build and verify

The public Release build targets Apple Silicon and macOS 27.0 or later; the tested host is 27.0.1. Development requires Xcode with Swift 6 and its Metal toolchain, and Rust 1.88+ with Cargo, Clippy, and rustfmt. This checkout was built using Xcode 27.0 and Rust 1.94.1. Intel and older macOS release support are deferred. See the [Release packaging procedure](docs/RELEASE_PACKAGING.md) for Developer ID signing and notarization.

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

The app is `build/Build/Products/Debug/Atlas.app`. Xcode Play uses the same checked-out source with personal derived data under `build/XcodePlay`; `build/Current` is a separate older reviewed bundle. Run affected backend/model checks during development and the matching final backend/migration gate before release. The legacy `scripts/verify.sh` also runs Terminal tests that create AppKit windows; it is not a backend-only command. UI acceptance belongs to the user under the current [worktable](docs/WORKTABLE.md). Its runtime is self-contained; users of the built app do not need Rust or a sibling ISO checkout. Development builds use ad-hoc signing. Public distribution requires the final Release, supported-platform, install/upgrade, signing and notarization gates. Ad-hoc signing does not establish distribution readiness. See [release status](docs/RELEASE_STATUS.md) for actual evidence and remaining checks.

## Documentation

- [Agent instructions and model warnings](AGENTS.md)
- [Product plan and implementation status](docs/PLAN.md)
- [Graph workspace implementation tasks and acceptance checks](docs/GRAPH_WORKSPACE_IMPLEMENTATION.md)
- [Architecture and ownership](docs/ARCHITECTURE.md)
- [Runtime protocol](docs/PROTOCOL.md)
- [ISO integration boundaries](docs/ISO.md)
- [Development, verification, and recovery](docs/DEVELOPMENT.md)
- [Current launch work and resume steps](docs/WORKTABLE.md)
- [Release support, evidence and remaining gates](docs/RELEASE_STATUS.md)
- [Release install, retention, privacy and support guide](docs/RELEASE_USER_GUIDE.md)

Dependencies are locked or vendored. ISO is a vendored snapshot of the existing ISO project with local safety patches and preserved licenses. Its original working directory is untouched. SwiftTerm 1.18.0 supplies terminal rendering from a vendored library snapshot with a documented macOS conceal-rendering patch and preserved MIT license; it does not spawn or own Atlas processes. The verification gate checks SwiftTerm's upstream hashes after reversing the recorded patch.

### First public release

The agreed release targets Apple Silicon and the macOS version currently in use on the development Mac (27.0.1), with future macOS compatibility maintained as versions become available. Claude Code and Codex are the required supported providers; Gemini CLI/OpenCode remain experimental. Distribution will be a signed, notarized direct download. Intel, older macOS versions, the Mac App Store and further feature expansion are deferred. Final provider/version, cleanup, package and user-owned UI acceptance are still pending; the app is not yet release-ready. The [worktable](docs/WORKTABLE.md) gives the short release backlog and [release status](docs/RELEASE_STATUS.md) records what is actually verified. Existing build deployment targets are not a claim of public support for older macOS versions.

Workspace shortcuts: **⌘N** creates a task, **⌘F** finds systems, connections and tasks (including history), **⌘1** focuses the selected terminal, **⌘2** opens its changes, **⌘⇧I** opens searchable attention, **⌘⇧A** shows all tasks, and **⌘⇧W** closes details while sessions keep running.
