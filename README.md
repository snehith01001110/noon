# Noon

Noon (codename Atlas, the name this repository's code and docs still
use) is a native macOS app for running coding agents (Claude Code and Codex) on your
Mac projects or Linux projects over SSH. Each task runs in its own Git workspace with a live terminal.
A map of each project's systems shows where every agent is reading and editing.
You review a task's changes and merge them when you're ready.

Noon is available as a signed, notarized direct download. The current release
supports Apple Silicon Macs on macOS 27 (tested on 27.0.1). The build targets
macOS 14, but macOS 14/15 acceptance remains pending on a second Mac. Intel
support is deferred; future macOS versions are checked as they become available.

## What it does

- **Start with a project folder.** Local folders can be existing Git repositories,
  repositories with no commits, or plain folders. Noon reviews version-control
  setup before making the first commit. The latest main/Play build brings that
  setup flow to SSH folders too; published 0.4.0 still requires Git repositories
  in its SSH picker. Setup stays on the folder's computer, adds no Git remote and
  pushes nothing. Access and protected-folder/size limits apply; see
  [folder setup](docs/NOON_HELP.md#folders-without-git).

- **Tasks in isolated workspaces.** Every task gets its own Git worktree and
  `atlas/<uuid>` branch, created through the ISO library (`iso-code`). Your
  checkout is untouched until you merge.
- **Real terminals.** Agents run in PTYs with interactive SwiftTerm views.
  Input, resizing, interrupt and stop all work, and output is kept across
  navigation and relaunch. After Noon quits, an ended Claude Code or Codex
  task can be resumed in its workspace.
- **Agent activity.** Noon reads Claude Code and Codex hook events, the
  terminal output it stores, and the title an agent gives its conversation
  (which it sets on Noon's terminal); nothing else of its prompts or
  conversation. It shows Working, Running in background (a reply
  that left a command running), Needs input, Needs approval and Response
  finished, plus the files each agent reads and edits. When hooks
  aren't available, it shows only the process status and never guesses from
  screen text.
- **A systems map.** Atlas builds each project's map from its files,
  without running any code. The map shows packages, services, apps, routes
  and the connections between them, each with cited evidence. It covers
  npm, Python, Cargo, SwiftPM and Xcode, Compose, Dockerfiles, Kubernetes,
  Skaffold and Kustomize, Next.js, Express and Fastify, FastAPI, gRPC in Go,
  Cloudflare Workers and Supabase. The whole map, the default view, draws
  every file as a tile in its system with the imports between them. The map
  refreshes when files change. Each agent is a numbered, colored token on
  the file it last touched, and files two tasks changed are ringed in amber. See the
  [map guide](docs/MAP_GUIDE.md) and
  [what the map understands](docs/MAP_SUPPORT_MATRIX.md).
- **Review and merge.** The Changes tab reads like `git status` against the
  project's branch. A merge check runs on its own, and Merge… runs a real
  `git merge --no-ff` with your hooks.
- **Cleanup.** Workspace Cleanup shows how much space finished tasks use and
  frees it with one confirmation. It removes the workspace, its Git
  registration and its merged branch. Running, unmerged and uncommitted work
  is refused. Remove All Noon Data uninstalls everything Noon created.

Gemini CLI, OpenCode and custom commands can run as plain terminals. Closing
the window leaves tasks running; Quit asks first.

## Build

Requirements: Xcode 27 with Swift 6 and the Metal toolchain
(`xcodebuild -downloadComponent MetalToolchain`), and Rust 1.88 or later with
Cargo, Clippy and rustfmt.

Open `atlas.xcodeproj`, choose **atlas → My Mac** and Run. Xcode builds and
embeds the Rust runtime and the layout helper. From the command line:

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

The app is `build/Build/Products/Debug/Noon.app`. To run a test build beside
your real Noon, use a separate bundle identifier or, in Debug, an absolute
`ATLAS_TEST_DATA_DIR`. See [development](docs/DEVELOPMENT.md).

## Test

```sh
cargo test --manifest-path Runtime/Cargo.toml   # runtime
swift test --package-path Core                   # Swift model and protocol
bash scripts/verify.sh fast                      # static checks and Rust (CI)
bash scripts/verify.sh                           # full regression
```

The Python suites in `scripts/` run against a built `atlas-runtime` using
disposable repositories and private data.
[Development](docs/DEVELOPMENT.md#automated-checks) lists the environment
variables they use.

## Layout

| Path | What it is |
| --- | --- |
| `Atlas/` | The SwiftUI app: `AtlasStore`, views, map controller. |
| `Core/` | `AtlasCore`, a Foundation-only package: protocol types, runtime client, map projection and layout, presentation models. |
| `Terminal/` | `AtlasTerminal`: terminal views and registry over vendored SwiftTerm 1.18.0. |
| `Runtime/` | `atlas-runtime` (Rust): SQLite storage, workspaces, PTY supervisors, provider hooks, Git review and merge, map analysis. Depends on `iso-code` at a pinned ISO repository commit. |
| `Helpers/AtlasLayout/` | `atlas-layout`, the signed helper that runs ELK in JavaScriptCore. |
| `Tools/SwiftCompilerEvidence/` | An optional command-line tool for Swift compiler evidence. |
| `scripts/` | Build scripts, test suites, oracle and measurement tools. |

## Documentation

- [Worktable](docs/WORKTABLE.md): release scope, state, next steps.
- [Agent instructions](AGENTS.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Runtime protocol](docs/PROTOCOL.md)
- [Development and verification](docs/DEVELOPMENT.md)
- [ISO integration](docs/ISO.md)
- [Provider contract](docs/PROVIDER_RELEASE_CONTRACT.md): Claude Code and
  Codex versions, hooks and known gaps.
- [Map support matrix](docs/MAP_SUPPORT_MATRIX.md) and the
  [layout engine decision](docs/LAYOUT_ENGINE_DECISION.md)
- [Release packaging](docs/RELEASE_PACKAGING.md),
  [install guide and release notes](docs/RELEASE_USER_GUIDE.md)
- [UI acceptance checklist](docs/UI_ACCEPTANCE_CHECKLIST.md)
- Help documents, bundled and opened from the Help menu in your text
  editor: [Noon Help](docs/NOON_HELP.md) and the
  [map guide](docs/MAP_GUIDE.md)

Dependencies are locked or vendored; `iso-code` comes from the ISO
repository at a pinned commit ([docs/ISO.md](docs/ISO.md)). Licenses are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), generated by
`scripts/generate-notices.py`. Noon itself is free to use, all rights
reserved: [LICENSE](LICENSE). Releases are published at
[thenoonlight.com](https://thenoonlight.com).
