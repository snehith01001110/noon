# ISO dependency status and remaining work (IS1–IS5)

**Status (October 16, 2026):** IS1, IS2, IS3 and IS5 are done. Atlas depends
on open-source `iso-code` 0.2.0 from the ISO repository, pinned to commit
`f93cdd1`, with default features off. The vendored copy and provenance patches
have been removed. [ISO.md](ISO.md) describes ownership, safety guarantees
and the workflow for future changes; [the worktable](WORKTABLE.md) holds the
release gates.

| Task | State |
| --- | --- |
| IS1 — move Atlas's safety fixes and owned-worktree profile upstream | Done in ISO 0.2.0. |
| IS2 — depend on the pinned ISO commit and remove the copy | Done; manifest and lock point to `f93cdd1`. |
| IS3 — document the development workflow | Done in [ISO.md](ISO.md#changing-iso-code). |
| IS4 — publish to crates.io and use a registry dependency | Optional, after release; see below. |
| IS5 — exclude ISO APIs Atlas never uses | Done; Atlas sets `default-features = false`. |

The user requested the ISO push on October 16. Merging
`owned-worktrees-0.2.0` into ISO's `main` remains user-owned; use a merge commit
or fast-forward so Atlas's pinned commit stays reachable. Publication and
further remote pushes require explicit instructions. Work in the user's ISO
checkout also requires authorization under [AGENTS.md](../AGENTS.md).

## Checks when changing the ISO dependency

Run ISO's workspace tests, Clippy and formatting in an authorized ISO checkout.
In Atlas, run the following against disposable repositories and private app data:

- `cargo test --locked --manifest-path Runtime/Cargo.toml` and a locked build.
- `scripts/test_runtime.py`, `test_workspace_ownership.py`,
  `test_workspace_reconciliation.py`, `test_workspace_adoption.py`,
  `test_workspace_incomplete.py`, `test_workspace_cleanup_preview.py`,
  `test_workspace_cleanup_commit.py`, `test_workspace_cleanup_full.py`,
  `test_integration.py` and `test_operation_lock.py` (all under `scripts/`).
- `cargo build --locked --offline --manifest-path Runtime/Cargo.toml` after
  one online fetch, to check the pinned dependency builds from cache.
- `python3 scripts/generate-notices.py --check` and a private Debug app build.
- One fresh review before integration, as AGENTS.md requires.

Inside an Atlas task shell, unset `GIT_TRACE2_EVENT`, `GIT_TRACE2_ENV_VARS`,
`GIT_TRACE2_PARENT_SID` and `ATLAS_SESSION_ID`, and put `/opt/homebrew/bin`
first on `PATH` for the Python suites. See [development](DEVELOPMENT.md).

## IS4 — publish 0.2.x and depend on the crate (optional)

**Result:** Atlas uses `iso-code = { version = "0.2", default-features = false }`
once the API is settled and an equivalent version is published. This is not a
release blocker.

Prepare the ISO release notes, version and `cargo publish --dry-run` in an
authorized checkout. The user runs `cargo publish` with their crates.io token.
Then update Atlas's manifest and lock together, regenerate notices, run the
checks above and get the fresh review. Keep the Git pin until the published
crate contains the owned-worktree API and safety fixes Atlas uses.
