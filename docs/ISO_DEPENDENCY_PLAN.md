# iso-code as a dependency — plan (IS1–IS5)

**Status (October 16):** IS1, IS2, IS3 and IS5 are done; Atlas pins ISO
commit `f93cdd1`. IS4 (crates.io) is optional. See [ISO.md](ISO.md).

October 16, 2026. The user asked why Atlas carries so much Rust and whether
the copied `iso-code` can leave the repo. Decision: **keep iso-code open
source and make the ISO repository the single source of truth; Atlas depends
on a pinned commit, later on a published 0.2.x.** This file splits that into
tasks another agent session can pick up from the backlog, in order.

## Findings the plan rests on

- `iso-code` 0.1.1 is published on crates.io (182 downloads) and docs.rs;
  repository `https://github.com/snehith01001110/ISO-Framework`, local
  checkout `~/Documents/ISO` (workspace crates `iso-code`, `iso-code-cli`,
  `iso-code-mcp`). Its tip is `81c632c`, the exact commit Atlas copied, plus
  uncommitted `.DS_Store`-status work that Atlas already contains.
- The copy in `Runtime/vendor/iso-code` is **ahead** of the ISO repo:
  - about 770 changed lines in `lock.rs`, `manager.rs`, `adapter.rs`,
    `state.rs`, `adapters/shell_command.rs`, `lib.rs` (generic safety: lock
    identity checks, no deletion after a failed `worktree add`, fsync, the
    setup-environment race fix);
  - `src/restricted.rs` (about 1,500 lines, new) and `Manager::create_atlas`:
    an "owned worktree" profile where a caller records who owns each worktree
    and every change is checked against that record;
  - two new test files (`tests/setup_environment.rs`,
    `tests/setup_process_environment.rs`).
  - Provenance: `Runtime/vendor/provenance/*.patch` and
    `Runtime/vendor/iso-code/ATLAS_PATCHES.md`.
- Everything `restricted.rs` needs from the crate is already `pub`
  (`state::{StateV2, ActiveWorktreeEntry, compute_repo_id, migrate}`,
  `lock::StateLock`, `types::WorktreeState`). Nothing forces the copy.
- Atlas uses: `Manager::create_atlas`, `lock::StateLock`, `error`, `types`,
  and `restricted::*`. Unused: ports, adapters/setup, general GC/delete/
  attach, Windows support, `conflict-detection`, stress tests, examples.
- Atlas builds with `cargo build --locked`; its other dependencies already
  come from crates.io, so a Git dependency keeps builds exactly as
  reproducible (`Cargo.lock` pins the commit). `scripts/generate-notices.py`
  reads `cargo metadata`, so notices keep listing iso-code.

## Rules for every task

- One task per session; fresh light review (blockers and majors) before
  integration, as AGENTS.md requires. Model tag: the user's current
  selection; no tag is imposed.
- The ISO repo is the user's real repository. Commits there are authorized
  by this plan; **pushing it is not** until the user says so (IS2 needs the
  push; ask once, then wait).
- Never change `Runtime/vendor/iso-code` again except to delete it (IS3).
  Until IS3 lands, Atlas keeps building from the vendored copy.
- Verify with the suites that touch ISO: `cargo test` in both crates,
  `scripts/test_runtime.py`, `test_workspace_ownership.py`,
  `test_workspace_reconciliation.py`, `test_workspace_adoption.py`,
  `test_workspace_incomplete.py`, `test_workspace_cleanup_preview.py`,
  `test_workspace_cleanup_commit.py`, `test_workspace_cleanup_full.py`,
  `test_integration.py`, `test_operation_lock.py`, and a Debug app build.
  Inside an Atlas task shell, run them with
  `env -u GIT_TRACE2_EVENT -u GIT_TRACE2_ENV_VARS -u GIT_TRACE2_PARENT_SID -u ATLAS_SESSION_ID PATH="/opt/homebrew/bin:$PATH"`.

## IS1 — bring Atlas's iso-code changes into the ISO repository

- **Result:** `~/Documents/ISO/iso-code` contains everything in
  `Runtime/vendor/iso-code` as reviewed commits; its own tests pass; the
  Atlas-flavoured names are neutral.
- **Steps:**
  1. Commit the existing uncommitted `.DS_Store` work in ISO (guards,
     manager, platform, regression test) as its own commit.
  2. Apply the generic safety changes (`lock.rs`, `manager.rs`, `adapter.rs`,
     `state.rs`, `adapters/shell_command.rs`, `lib.rs`, the two test files)
     by diffing `Runtime/vendor/iso-code` against ISO; one commit per theme,
     with the `ATLAS_PATCHES.md` paragraphs as commit messages.
  3. Add `restricted.rs` and `Manager::create_atlas` as the "owned
     worktrees" profile, renamed: module `owned` (or keep `restricted` and
     document it), `create_atlas` → `create_owned`, `OWNER_KEY` value stays
     as is (it is on disk in users' `.git/atlas-iso/state.json`; changing it
     would orphan existing entries). Keep `OwnerIntent.path =
     <data>/workspaces/<id>` and branch `atlas/<id>` as they are for the same
     reason, but document them as the embedding app's conventions.
  4. Update ISO's README/CHANGELOG; bump to `0.2.0`; tag locally.
- **Checks:** `cargo test`, `cargo clippy -- -D warnings`, `cargo fmt
  --check` in the ISO workspace (all three crates still build); the vendored
  copy's 171 tests all present and passing in ISO.
- **Review:** diff ISO's new HEAD against `Runtime/vendor/iso-code/src`:
  only renames and docs may differ.

## IS2 — point Atlas at the ISO commit (needs the user's push)

- **Result:** Atlas builds and passes with
  `iso-code = { git = "https://github.com/snehith01001110/ISO-Framework", rev = "<IS1 commit>" }`
  and no vendored copy.
- **Blocked on:** the user pushing IS1's commits (ask once; do not push).
  Until then IS2 can be prepared locally with
  `iso-code = { path = "/Users/nayak/Documents/ISO/iso-code" }` in an
  uncommitted `.cargo/config.toml` `[patch]`, never committed.
- **Steps:** change `Runtime/Cargo.toml` (`[dependencies]` and remove
  `vendor/iso-code` from `[workspace].members`); `cargo update -p iso-code`;
  rename call sites for IS1's renames; delete `Runtime/vendor/iso-code` and
  `Runtime/vendor/provenance`; remove `cargo test --locked --manifest-path
  Runtime/vendor/iso-code/Cargo.toml` from `scripts/verify.sh`; regenerate
  `THIRD_PARTY_NOTICES.md` (`scripts/generate-notices.py`) and confirm
  iso-code's MIT/Apache entry stays; update `docs/ISO.md`, `README.md`
  ("vendored snapshot" → "pinned dependency") and `docs/RELEASE_PACKAGING.md`
  if it mentions the vendor path.
- **Checks:** the rule list above, plus `cargo build --locked --offline`
  after one online fetch (proves the lock pins it) and the Debug app build.
- **Review:** a fresh reviewer confirms no behavior change (same test
  results as before IS2) and that no vendored file remains.

## IS3 — day-to-day workflow note

- **Result:** `docs/ISO.md` says how an Atlas change that needs iso-code is
  made: edit ISO, test there, commit, push (user), then in Atlas
  `cargo update -p iso-code` and commit the lock. For local iteration, an
  uncommitted `.cargo/config.toml` `[patch."https://github.com/…"]` entry
  pointing at `~/Documents/ISO/iso-code`. Documentation only.

## IS4 — publish 0.2.0 and depend on the crate (optional, later)

- **Result:** `iso-code = "0.2"` in Atlas once the API is settled; the Git
  dependency goes away. Requires the user to run `cargo publish` (crates.io
  token); the agent prepares the release (CHANGELOG, version, `cargo
  publish --dry-run`).

## IS5 — trim what Atlas never uses (optional, ISO-side)

- Behind features in ISO: `ports`, `adapters`/setup, general GC/delete/
  attach, Windows. Atlas enables only what it calls. Reduces the compiled
  surface, not a release requirement.

## Out of scope

- Making iso-code private: no benefit; the user owns it and the changes are
  generic.
- Depending on upstream 0.1.1 and keeping Atlas's layer in Atlas: not
  possible; `create_atlas` lives inside `Manager` and the safety fixes are in
  core files.
