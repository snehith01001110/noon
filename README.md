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
- A live project inventory grouped by source/package folders, with changed-file badges linked to sessions.
- Claude task submission and observed working/input/approval/response-finished states through a session-only local plugin.
- Global attention for observed provider events, errors, unsuccessful exits, and interruptions. Closing the window leaves sessions running; Quit offers keeping Atlas running or stopping sessions.

Add a Git repository with an initial commit. For Claude Code, use **New task → Run with Claude** to send the instructions directly into an isolated session. Existing installations, authentication, and permission settings are reused. Respond to questions and approvals in the embedded terminal. Optional target areas are saved context; they do not restrict file access or establish observed edits. Other providers and custom commands use **Save draft → Run…**; advanced launches report process status only.

Use **Code map** to browse actual source/package folders and open associated agent sessions. Use **Changes** to select a workspace and review its entire delta from creation, including changes an agent has committed. Updates are read-only; the original checkout stays separate. Renames currently appear as deletion/addition pairs, ignored new files are excluded, and previews are limited to 256 KiB with an explicit notice. Binary changes are listed without a text preview.

Claude observation applies to newly launched observed sessions. Existing terminal sessions cannot gain hooks without a new launch. `Response finished` means a turn ended, not that tests passed or the task is complete. When hooks are unavailable or disabled by provider policy, inspect the terminal; Atlas does not guess status from screen text. Generic terminals display `Terminal open` while the process lives.

Editable logical grouping, semantic dependency links, other providers’ structured adapters, conversation resumption, verified test results, and merging remain planned. The payments project remains a labeled demo.

## Build and verify

Requires macOS 14+, Xcode with Swift 6 and its Metal toolchain, and Rust 1.88+ with Cargo, Clippy, and rustfmt. This checkout was verified using Xcode 27.0 and Rust 1.94.1. Universal Release builds also require the `x86_64-apple-darwin` and `aarch64-apple-darwin` Rust targets.

```sh
./scripts/verify.sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

The app is `build/Build/Products/Debug/Atlas.app`. Its runtime is self-contained; users of the built app do not need Rust or a sibling ISO checkout. Development builds use ad-hoc signing. Distribution/notarization remains deferred.

## Documentation

- [Agent instructions and model warnings](AGENTS.md)
- [Product plan and implementation status](docs/PLAN.md)
- [Graph workspace implementation tasks and acceptance checks](docs/GRAPH_WORKSPACE_IMPLEMENTATION.md)
- [Architecture and ownership](docs/ARCHITECTURE.md)
- [Runtime protocol](docs/PROTOCOL.md)
- [ISO integration boundaries](docs/ISO.md)
- [Development, verification, and recovery](docs/DEVELOPMENT.md)

Dependencies are locked or vendored. ISO is a vendored snapshot of the existing ISO project with local safety patches and preserved licenses. Its original working directory is untouched. SwiftTerm 1.18.0 supplies terminal rendering from a vendored library snapshot with a documented macOS conceal-rendering patch and preserved MIT license; it does not spawn or own Atlas processes. The verification gate checks SwiftTerm's upstream hashes after reversing the recorded patch.

### Latest graph stage

G10-B adds discovered source subsystems with folder context and editable logical areas/primary membership. Area edits persist with revision conflict checks; unresolved paths remain available for repair. PixelPane's current read-only inventory exposes 16 areas across 193 files. The final isolated Debug build and 404-check verification pass are recorded in [the execution guide](docs/GRAPH_WORKSPACE_IMPLEMENTATION.md#G10-B-implementation-and-review-handoff--2026-10-02). Swift dependency evidence is the next scoped task (G10-C); observed activity and Git workspace cards remain later tasks.


Workspace shortcuts: **⌘N** creates a task, **⌘P/⌘F** searches areas and sessions (including history), **⌘1** focuses the selected terminal, **⌘2** opens its changes, **⌘⇧I** opens searchable attention, **⌘⇧A** shows all tasks, and **⌘⇧W** closes details while sessions keep running.
