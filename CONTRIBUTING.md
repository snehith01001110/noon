# Contributing to Noon

Thank you for helping. Noon is a macOS app (Swift and SwiftUI) over a Rust
runtime. The runtime owns every task's workspace, terminal and Git
operation. The code still uses Noon's codename, Atlas.

## Before you start

- **Bugs and ideas** go to the
  [issue tracker](https://github.com/snehith01001110/noon-releases/issues),
  which is shared with Noon's downloads. Include your Noon, macOS and agent
  versions. In the app, Help → Report an Issue opens it with them filled
  in.
- **Vulnerabilities** are reported privately, never in an issue. See
  [SECURITY.md](SECURITY.md).
- **For a large change, open an issue first.** A new feature, a protocol
  change or anything touching workspaces, Git, persistence or process
  ownership counts as large. [The maintainer's issues](https://github.com/snehith01001110/noon/issues)
  show what is planned, and [Scope and decisions](docs/DECISIONS.md) what was
  decided against.
- **Small fixes** can go straight to a pull request.

## Set up

Follow [Build from source](README.md#build-from-source). Then read
[Development](docs/DEVELOPMENT.md) for the toolchains, the Linux host
runtimes and the environment variables the checks use. Read
[Architecture](docs/ARCHITECTURE.md) before changing how the parts work
together.

Keep a build you're testing away from your own Noon data. Give it a bundle
identifier of its own, such as `dev.thenoonlight.atlas.dev` (README, "Build
from source"); `ATLAS_TEST_DATA_DIR` then chooses its data folder. Run probes
in disposable repositories, never in a real project.

## What a change needs

1. **One observable result**, stated before you write the code, with the
   checks that show it.
2. **The checks that cover it**, each passing:
   - `bash scripts/verify.sh static` for every change: generated files,
     file sizes, wording and formatting, in a few seconds;
   - `bash scripts/verify.sh fast` when the runtime changes. CI runs it on
     every pull request;
   - the Python suites in `scripts/` that cover what you changed. They're
     listed in `scripts/runtime_suites.txt`, and `verify.sh runtime` runs
     them all;
   - `swift test --package-path Core` when `Core/` changes;
   - a Debug build of the app (`xcodebuild …`, as in the README) when
     Swift or the Xcode project changes.

   Changes to Git operations, persistence or process lifecycle also need
   tests for data preservation, concurrency, and interruption and restart.
3. **Docs that still tell the truth.** When behaviour changes, update
   [ARCHITECTURE](docs/ARCHITECTURE.md), the
   [protocol](docs/PROTOCOL.md) or the
   [provider contract](docs/PROVIDER_RELEASE_CONTRACT.md).

A few house rules:

- **File size limits.** Rust and Swift files over 1,000 lines have limits
  in `scripts/file_sizes.txt`. Split a file instead of raising its limit.
- **New Swift files** under `Atlas/Models` or `Atlas/Views` need no Xcode
  project entry, because both are synchronized folders.
- **UI changes:** attach off-screen renders before and after:
  `scripts/render_screens.sh` for the screens and `scripts/render_map.sh`
  for the map. Both draw made-up data.
- **Never break the application's foundation:**
  - navigating, focusing a project or opening the inspector never stops or
    interrupts a session;
  - workspaces, session identities, creation baselines, provider
    permissions and process ownership are preserved;
  - sample graphs and provider activity stay labeled as demos.

## Pull requests

- **One change per pull request.** Say what changed, why, and which checks
  you ran, with their exit status. The template asks for these.
- **CI** runs the fast tier on pull requests that change code. A
  contributor's run waits for the maintainer's approval.
- **Review.** The maintainer, as code owner, reviews and merges every change
  to `main`. Expect questions; reviews look for blockers and major problems
  first.

### Coding agents

You're welcome to use a coding agent. [AGENTS.md](AGENTS.md) holds the
maintainer's rules for agents. Its **How to work** and **Preserve the
application foundation** sections apply to your change too. Its other
sections apply only to the maintainer's own sessions. You are responsible
for what your agent submits: read the diff, run the checks, and make sure
you have the right to contribute it.

## License

Noon is licensed under the [Apache License 2.0](LICENSE). By sending a
contribution, you agree that it's licensed under the same terms, as the
license's section 5 says. There is no separate contributor agreement.
Submit only work that you have the right to license this way.
