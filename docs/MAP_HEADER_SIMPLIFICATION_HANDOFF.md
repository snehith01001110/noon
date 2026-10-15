# Map header simplification — October 14

The user requested a simpler map header, all connections across the whole
repository, and automatic reading without the per-project checkbox.

The task initially paused for the repository model check. Active model and effort
remain unknown; the user explicitly overrode the check with "continue here".
The fresh review uses the standing GPT-6.1 Sol / High review setup with no inherited
conversation; no claim is made about the parent model selection.

## Result

- Header: collapse/back, project breadcrumbs, activity, coverage and status.
  Removed All/Interactions/Dependencies and the context selector. Dependency
  arrows retain their lighter style and connection evidence remains available.
- Initial navigation always uses all connections and no explicit context filter.
  Contexts remain in canonical analysis and evidence; source drill-down is kept.
- Runtime jobs always use the existing measured `everything` v1 profile:
  250,000 files, 8 MiB per file, 512 MiB total text, 120-second deadline.
  Ignore rules, analyzer-specific limits and partial-map reporting stay in force.
- Old saved false settings cannot reduce reading. Legacy settings calls report
  the automatic limits; optional booleans are accepted without effects or new
  jobs. Existing settings files are left intact. Standalone worker profiles stay
  available for historical fixtures and measurement.
- Coverage replaces the checkbox with the active limits and last-run time/memory.
  Too-large messages no longer suggest a setting the app doesn't expose.

## Verification

Commands run in this workspace; logs are under `build/MapHeader/`.

| Command | Result / log |
| --- | --- |
| `cargo test --manifest-path Runtime/Cargo.toml --quiet` | Exit 0: 341 + 1 tests; `rust.log` |
| `cargo clippy --manifest-path Runtime/Cargo.toml --all-targets -- -D warnings` | Exit 0; `clippy.log` |
| `cargo fmt --manifest-path Runtime/Cargo.toml --check` | Exit 0 |
| `cargo build --manifest-path Runtime/Cargo.toml --quiet` | Exit 0; `runtime-build.log` |
| `swift test --package-path Core` | Exit 0: 235 tests; `core.log` |
| `bash scripts/test_architecture_map.sh` | Exit 0; `map.log` |
| `python3 scripts/test_architecture_protocol.py` | Exit 0: 7 tests; `protocol.log` |
| `python3 scripts/test_architecture_refresh.py` | Exit 0: 6 tests; `refresh.log` |
| `python3 scripts/test_architecture_worker.py` | Pending final results; `worker.log` |
| Private ad-hoc Debug `xcodebuild` | Exit 0; `build.log` |

Build command: `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -derivedDataPath build/MapHeader/Debug -destination 'platform=macOS,arch=arm64' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build`.
The build predates comment/whitespace-only edits; its source behavior is equivalent.

The first Core run found six old default-context assertions, corrected by making
context-specific probes explicit and separately checking the whole-repository
default. The first map-controller harness also assumed that clearing context
changed the initial view; its probe is now explicit and passes. The worker suite's
old 51,000-file rejection is being updated to the automatic 250,000-file boundary.
These are test expectation changes following the requested defaults.

The protocol probe covers old saved false settings, repeated compatibility calls
without extra jobs, restart/refresh, removal/re-add, new repositories, unchanged
legacy files and malformed requests. Refresh probes cover concurrency and changes
while sessions run. No app was launched; visual acceptance remains pending.

## Review and integration

Pending a fresh independent source review on the frozen implementation commit.
No push, publication, production launch, user-session interruption or real user
repository operation.
