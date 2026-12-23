# Dependency sprint (DP1–DP10)

Approved by the user on December 23, 2026: fewer outside packages, a guard that
notices when one goes bad, and the rest easy to replace. Each ticket gets its own
checks, one fresh review and `scripts/land.sh`. The last one deletes this file and
leaves `docs/DEPENDENCIES.md`.

**The user's answers:** 0.7.0 waits for DP1; replace what we can reasonably own;
decide about ELK from pictures.

| What ships | Outside packages | Goal |
| --- | --- | --- |
| Runtime on the Mac | 111 | about 68 |
| Runtime on a Linux host | 114 | about 73 |
| Phone gateway on the Mac (iroh) | 313 | 313 |
| iPhone app's connection (iroh) | 302 | 302 |
| Push server | 100 | about 63 |
| Retired Swift evidence tool | 3 Swift packages | 0 |

**What stays, since we shouldn't write it:** SQLite (`rusqlite`), tree-sitter and
its grammars, iroh, Sparkle, SwiftTerm (our copy, with our patch), `serde`,
`serde_json`, `anyhow`, `libc`, `base64`, `sha2`, `regex`, `semver`. Kept but each
behind one file: `notify`, `toml`, `yaml-rust2`, `mimalloc`.

## Tickets

- **DP1. SwiftTerm 1.21.0.** Done, before 0.7.0. One more test file waits in the
  main checkout's `build/DP1/` and lands once 0.7.0 is published.
- **DP2. Routine updates,** after 0.7.0. All three Rust lock files together;
  `rusqlite` 0.44; Sparkle once its newest version is two weeks old (2.11.1 came out
  December 23). The migration and upgrade suites.
- **DP3. The guard.**
  - `scripts/dependencies.json`: each direct dependency, why we have it, the one
    file allowed to use it where that applies, and a package limit for each program.
  - `scripts/check_dependencies.py`, offline, in `verify.sh static`: fails on a
    dependency without an entry, a count over its limit (limits only go down, as in
    `check_file_sizes.py`), a new license or source, or use outside the allowed file.
    It shares the crate graph of `generate-notices.py`.
  - `scripts/check_advisories.py`, online: the lock files against OSV, withdrawn
    versions, and the advisory pages of what GitHub's alerts don't see here
    (SwiftTerm, Sparkle, elkjs, iroh). An accepted advisory needs a reason and an end
    date. Weekly on GitHub, and a gate in `pipeline.py` and `iphone.py`.
  - GitHub Actions pinned by commit, Docker images by digest; the `zig` and
    `cargo-zigbuild` versions recorded, and a release refuses others;
    `rust-toolchain.toml` at 1.94.1 (approving the plan answered P0.10 with yes).
- **DP4. Delete the retired Swift evidence tool** (`Tools/SwiftCompilerEvidence`,
  its test, its README row). The runtime still reads attachments made earlier.
- **DP5. Slim ISO** (111 → about 84). In the ISO repository: its general features
  behind options Noon leaves off; free disk space asked of the system instead of
  `sysinfo`; `jwalk`, `rand`, `reflink-copy`, `filesize`, `dunce` and `fd-lock`
  dropped; `chrono` replaced by a small timestamp that reads and writes the same
  text, tested on state files 0.6.0 wrote. The user pushes ISO; then Noon's pin
  moves and the checks in ISO.md run.
- **DP6. Our own terminal launcher:** `Runtime/src/pty.rs` on `libc` in place of
  `portable-pty` (9 packages) in `supervisor.rs`, `shells.rs` and `setup_run.rs`,
  with exactly its behavior: signal reset, new session, controlling terminal, closed
  descriptors, end-of-file when the writer closes. Stop, Resume, killed-runtime and
  short-lived-child suites on macOS and Linux.
- **DP7. Temporary folders and IDs:** small modules in place of `tempfile` in
  shipped code (tests keep it) and `uuid`.
- **DP8. Push server without `reqwest`** (100 → about 63): `apns.rs` talks to Apple
  through the `hyper` it already has. The user installs the new binary; the old one
  stays beside it.
- **DP9. ELK, by pictures:** `scripts/render_map.sh` draws the same opened systems
  with ELK and with `NativeSceneLayout`, side by side, on this repository,
  `excalidraw` and the fixtures. **The user says yes or no.** On yes the
  `atlas-layout` helper, its JavaScript permission, the 1.6 MB bundle and its
  license duty go.
- **DP10. Keep the rest replaceable:** one file each for `notify`, `toml` and
  `mimalloc`; exact pins only where the output depends on them (grammars, iroh); each
  release's dependency sources kept in `build/RC<N>/`; the lasting
  `docs/DEPENDENCIES.md` with the inventory, the rules and the update routine.

## The rules from then on

- **Adding one** needs a reason, a look at what it brings along and an entry in
  `dependencies.json`. If about 200 lines of ours would do, and it isn't encryption,
  storage or parsing a language, we write it.
- **Updating:** a reachable security fix the same week. The rest monthly, all three
  lock files together, and only versions at least two weeks old.
