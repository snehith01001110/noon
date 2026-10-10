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
- An evidence-backed source diagram with grouping provenance, editable logical areas, static relationships, coverage details and session-linked changes.
- Resizable, hideable and restorable workspace panes, focus controls, search and saved layout.
- Explicit review, merge and retained recovery controls for committed workspace changes.
- Claude task submission and conservative observed working/input/approval/response-finished states through a session-only local plugin; a version-scoped Codex activity adapter.
- Global attention for observed provider events, errors, unsuccessful exits, and interruptions. Closing the window leaves sessions running; Quit offers keeping Atlas running or stopping sessions.

Add a Git repository with an initial commit. For Claude Code, use **New task → Run with Claude** to send the instructions directly into an isolated session. Existing installations, authentication, and permission settings are reused. Respond to questions and approvals in the embedded terminal. Optional target areas are saved context; they do not restrict file access or establish observed edits. Other providers and custom commands use **Save draft → Run…**; activity detail depends on the supported provider and version, with process status retained when observation is unavailable.

Use the map to browse source groups and logical areas, select a connection to inspect its evidence, and open associated sessions. Use a session’s changes view to review its entire delta from creation, including committed changes. Explicit merge controls recheck the selected commits before writing. Renames currently appear as deletion/addition pairs, ignored new files are excluded, and previews are limited to 256 KiB with an explicit notice. Binary changes are listed without a text preview.

Use **Layout** to show, resize, focus and restore panes or reset the saved layout. These presentation controls preserve running sessions. Removing a session retains its history and workspace files; restoring it does not restart its process. Finished-workspace filesystem cleanup and its native confirmation remain separate unfinished campaign work.

Claude observation applies to newly launched observed sessions. Existing terminal sessions cannot gain hooks without a new launch. `Response finished` means a turn ended, not that tests passed or the task is complete. When hooks are unavailable or disabled by provider policy, inspect the terminal; Atlas does not guess status from screen text. Generic terminals display `Terminal open` while the process lives.

Static connections describe the supported observed source inputs, not runtime calls or verified deployment architecture. JS/TS/web, Python, Swift, Go and Rust each have bounded static subsets; other languages remain inspectable through inventory and grouping. See [language coverage](docs/REPOSITORY_INDEXING_COVERAGE.md).

Provider conversation attachment/resumption, verified test-result ingestion, further language/provider adapters and execution after full app exit remain outside the current release scope. Installed Codex 0.162.0 currently uses terminal-only fallback; structured activity remains pinned to its tested contract. Sample projects and provider activity stay labeled as demos.

## Build and verify

Requires macOS 14+, Xcode with Swift 6 and its Metal toolchain, and Rust 1.88+ with Cargo, Clippy, and rustfmt. This checkout was verified using Xcode 27.0 and Rust 1.94.1. Universal Release builds also require the `x86_64-apple-darwin` and `aarch64-apple-darwin` Rust targets.

```sh
./scripts/verify.sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

The app is `build/Build/Products/Debug/Atlas.app`. Its runtime is self-contained; users of the built app do not need Rust or a sibling ISO checkout. Development builds use ad-hoc signing. Public distribution is a campaign goal with separate Release, supported-platform, install/upgrade, signing and notarization gates. Ad-hoc signing does not establish distribution readiness. See [release status](docs/RELEASE_STATUS.md) for actual evidence and remaining checks.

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

Dependencies are locked or vendored. ISO is a vendored snapshot of the existing ISO project with local safety patches and preserved licenses. Its original working directory is untouched. SwiftTerm 1.18.0 supplies terminal rendering from a vendored library snapshot with a documented macOS conceal-rendering patch and preserved MIT license; it does not spawn or own Atlas processes. The verification gate checks SwiftTerm's upstream hashes after reversing the recorded patch.

### Current launch campaign

The source-diagram and configurable-UI slices have independent reviews and bounded native acceptance. ISO lifecycle and recovery fixes are accepted for their recorded contracts; safe finished-workspace cleanup is still in progress. Release isolation, final native/provider/accessibility/performance checks and distribution acceptance remain unfinished. The [worktable](docs/WORKTABLE.md) identifies the latest reviewed development checkpoint and the active candidate without treating test counts as public-release sign-off.

Workspace shortcuts: **⌘N** creates a task, **⌘P/⌘F** searches areas and sessions (including history), **⌘1** focuses the selected terminal, **⌘2** opens its changes, **⌘⇧I** opens searchable attention, **⌘⇧A** shows all tasks, and **⌘⇧W** closes details while sessions keep running.
