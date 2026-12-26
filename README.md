# Noon

Noon is a native macOS app for running coding agents (Claude Code and Codex)
side by side, on your Mac's projects or on Linux projects over SSH. Each task
runs in its own Git workspace with a live terminal. A map of each project's
systems shows where every agent is reading and editing. You review a task's
changes and merge them when you're ready.

**[Download Noon for Mac](https://github.com/snehith01001110/noon-releases/releases/latest/download/Noon.zip)**
· [thenoonlight.com](https://thenoonlight.com)
· [releases](https://github.com/snehith01001110/noon-releases/releases)
· [report a bug](https://github.com/snehith01001110/noon-releases/issues)

Noon is free and open source under the [Apache License 2.0](LICENSE). Its
codename is Atlas, which the code, the Xcode project and the docs still
use. The signed, notarized release supports Apple Silicon Macs on macOS 27
(tested on 27.0.1). The build targets macOS 14, but acceptance on macOS 14
and 15 is still pending. Intel support is deferred.

## What it does

- **Start with a project folder.** Local and SSH folders can be existing Git
  repositories, repositories with no commits, or plain folders. Noon reviews
  version-control setup before making the first commit. Setup stays on the
  folder's computer, adds no Git remote and pushes nothing. Access, protected
  folders and size limits apply; see
  [folder setup](docs/NOON_HELP.md#folders-without-git).
- **Tasks in isolated workspaces.** Every task gets its own Git worktree and
  `atlas/<uuid>` branch, created through the ISO library
  ([`iso-code`](https://github.com/snehith01001110/ISO-Framework)). Your
  checkout is untouched until you merge.
- **Real terminals.** Agents run in PTYs with interactive SwiftTerm views.
  Input, resizing, interrupt and stop all work, and output is kept across
  navigation and relaunch. After Noon quits, an ended Claude Code or Codex
  task can be resumed in its workspace.
- **Agent activity.** Noon reads three things:
  - Claude Code's and Codex's hook events;
  - the terminal output it stores;
  - the title an agent gives its conversation.

  Nothing else of an agent's prompts or conversation is read, but for whether a
  prompt is another session's message and which one sent it. A task shows
  Working, Running in background, Needs input, Needs approval or Response
  finished, plus the files its agent reads and edits. Without hooks, a task
  shows only its process status: Noon never guesses from screen text.
- **A systems map.** Noon builds each project's map from its files, without
  running any code. The map shows:
  - packages, services, apps and routes;
  - the connections between them, each with cited evidence;
  - every file as a tile in its system, with the imports between files.

  It covers npm, Python, Cargo, SwiftPM and Xcode, Compose, Dockerfiles,
  Kubernetes, Skaffold and Kustomize, Next.js, Express and Fastify, FastAPI,
  gRPC in Go, Cloudflare Workers and Supabase. Each agent is a colored token
  on the file it last touched, and files that two tasks changed are ringed in
  amber. See the [map guide](docs/MAP_GUIDE.md) and
  [what the map understands](docs/MAP_SUPPORT_MATRIX.md).
- **Agents that know about each other.** Noon tells each agent, through
  the hooks it already has, what the others are doing and which files they
  share. Agents can also ask Noon about each other through a read-only MCP
  server. See [the provider contract](docs/PROVIDER_RELEASE_CONTRACT.md).
- **Review and merge.** The Changes tab reads like `git status` against the
  project's branch. A merge check runs on its own, and Merge… runs a real
  `git merge --no-ff` with your hooks.
- **Cleanup.** A finished task's workspace is deleted by itself once its work is
  merged. Noon asks before it deletes work that isn't anywhere else, in one list:
  Workspace Cleanup. Remove All Noon Data uninstalls everything Noon created.

Gemini CLI, OpenCode and custom commands can run as plain terminals.

## Build from source

You need:

- macOS on Apple Silicon;
- Xcode 27 with Swift 6, and its Metal toolchain
  (`xcodebuild -downloadComponent MetalToolchain`);
- Rust 1.88 or later, with Cargo, Clippy and rustfmt;
- Python 3, for the checks in `scripts/`.

Open `atlas.xcodeproj`, choose **atlas → My Mac** and Run. Xcode builds the
Rust runtime and the layout helper and embeds them in the app. Your build is
signed ad hoc, so no Apple developer account is needed. From the command
line:

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
```

The app is `build/Build/Products/Debug/Noon.app`. A Debug build never checks
for updates.

A build keeps its data under its bundle identifier. Built as it is, with
Noon's own identifier, it opens an installed Noon's data, and a newer build
can upgrade that data past what your installed Noon reads. If you use Noon
itself, give your build an identifier of its own by adding this to the
`xcodebuild` line:

```sh
PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.dev
```

To put that build's data in a folder you choose, also set an absolute
`ATLAS_TEST_DATA_DIR` when you run it. The variable works only with an
identifier like this one.

A Release build also needs zig and `cargo-zigbuild`, because the app
carries the runtimes for Linux hosts. [Development](docs/DEVELOPMENT.md)
covers all of this.

## Test

```sh
bash scripts/verify.sh static                    # static checks, seconds
bash scripts/verify.sh fast                      # static checks and the Rust crate (CI)
cargo test --manifest-path Runtime/Cargo.toml   # the runtime alone
swift test --package-path Core                   # Swift model and protocol
bash scripts/verify.sh                           # full regression
```

The Python suites in `scripts/` run against a built `atlas-runtime`, using
disposable repositories and private data.
[Development](docs/DEVELOPMENT.md#automated-checks) lists the environment
variables they use.

## Contributing

Bug reports and ideas go to the
[issue tracker](https://github.com/snehith01001110/noon-releases/issues).
Pull requests are welcome: [CONTRIBUTING.md](CONTRIBUTING.md) explains the
checks a change needs and how it's reviewed. Report vulnerabilities
privately, as [SECURITY.md](SECURITY.md) says. Everyone taking part follows
the [Code of Conduct](CODE_OF_CONDUCT.md).

This repository is also worked on by coding agents. [AGENTS.md](AGENTS.md)
holds their rules, [the issues here](https://github.com/snehith01001110/noon/issues)
what is planned, and [Scope and decisions](docs/DECISIONS.md) what was settled.

## Layout

| Path | What it is |
| --- | --- |
| `Atlas/` | The SwiftUI app: `AtlasStore`, views, map controller. |
| `Core/` | `AtlasCore`, a Foundation-only package: protocol types, runtime client, map projection and layout, presentation models. |
| `Terminal/` | `AtlasTerminal`: terminal views and registry over vendored SwiftTerm 1.21.0. |
| `Runtime/` | `atlas-runtime` (Rust): SQLite storage, workspaces, PTY supervisors, provider hooks, Git review and merge, map analysis. Depends on `iso-code` at a pinned commit. |
| `Helpers/AtlasLayout/` | `atlas-layout`, the helper that runs ELK in JavaScriptCore. |
| `scripts/` | Build scripts, test suites, oracle and measurement tools. |

## Documentation

- [Architecture](docs/ARCHITECTURE.md) and the
  [runtime protocol](docs/PROTOCOL.md)
- [Development and verification](docs/DEVELOPMENT.md)
- [ISO integration](docs/ISO.md)
- [Provider contract](docs/PROVIDER_RELEASE_CONTRACT.md): Claude Code and
  Codex versions, hooks and known gaps
- [Map support matrix](docs/MAP_SUPPORT_MATRIX.md) and the
  [layout engine decision](docs/LAYOUT_ENGINE_DECISION.md)
- [Release packaging](docs/RELEASE_PACKAGING.md), the
  [install guide and release notes](docs/RELEASE_USER_GUIDE.md)
- [UI acceptance checklist](docs/UI_ACCEPTANCE_CHECKLIST.md)
- Help documents, bundled and opened from the Help menu:
  [Noon Help](docs/NOON_HELP.md) and the [map guide](docs/MAP_GUIDE.md)

## Building your own copy

The Apache License lets you change Noon and share your changes. It grants
no right to the Noon name or logo as trademarks (section 6). A build you
distribute must go by another name, with another icon. The updater is tied
to Noon's own identity, so a build you distribute also needs these changes:

- **Its own bundle identifier:** `PRODUCT_BUNDLE_IDENTIFIER` in the Xcode
  project, and `productionBundleIdentifier` in
  `Core/Sources/AtlasCore/AtlasLaunchConfiguration.swift`. Sparkle starts
  only in a Release build whose identifier equals that one.
- **Its own update feed and key:** `SUFeedURL` and `SUPublicEDKey` in
  `Atlas/Info.plist`, with a key from Sparkle's `generate_keys`, plus
  `KEY_ACCOUNT`, `BUNDLE_ID` and `RELEASES_REPO` in
  `scripts/make-appcast.sh`.

## License

Noon is licensed under the [Apache License 2.0](LICENSE); see also
[NOTICE](NOTICE). Its dependencies are locked or vendored. Their licenses are
listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), generated by
`scripts/generate-notices.py`, and shown in the app under Help → Third-Party
Notices.

The same license covers Noon's own code in the commits from before it was open
source (November 30, 2026, `42c0d20e`), though they carry an older LICENSE file.
