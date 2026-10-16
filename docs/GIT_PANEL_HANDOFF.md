# Git panel (the Changes tab) — handoff

October 16. After main was pushed, the user asked:
- "if you pushed to main, why does the git panel show i still have changes?";
- the panel is "too wordy. simply use 'git' language";
- "i shouldnt have to refresh anything manually, it should refresh on its own";
- make it "very simple whats going on … use git terminology, dont introduce
  any new terms or wording."

**Why it happened:** the Changes tab listed everything the task had changed
since its starting commit, so work already merged into main still looked
pending. Refresh and Check Merge were manual buttons.

**Model check:** the session first reported Claude Fable 5.1; the user chose
"Continue (override)". It later switched to Opus 5.5 (effort not reported),
which carried the work through review. The plan's tag is Opus 5.5 / High.

## What changed

**Runtime (`session.changes`, `Runtime/src/review.rs`):**
- `target_ref` and `target_commit`: the local branch checked out in the
  project root, as `git status` compares with it.
- `ahead` and `behind`: `git rev-list --left-right --count HEAD...<target>`.
- `compare_commit`: what the files are listed against. It is the merge base
  with the target when that descends from the starting commit, as in
  `git diff <target>...HEAD`. Merged work isn't listed again. Without a target
  it is the starting commit, as before.
- Per file: `head_status` (`git diff <compare> HEAD`), `index_status`
  (`git diff --cached`) and `worktree_status` (`git diff`).
- If the project's branch can't be read (detached, a remote ref, the task's
  own branch, no shared history, a moved folder), the four comparison fields
  are null and the review still succeeds.
- `base_commit` is unchanged: still the exact starting commit.
- Documented in [PROTOCOL.md](PROTOCOL.md).

**The panel (`LiveChangesView.swift`):**
- At the top, in git's own words:
  - "On branch atlas/…";
  - "Your branch is ahead of 'main' by 2 commits." (or up to date, behind,
    diverged);
  - the merge line;
  - "nothing to commit, working tree clean".
- **Files** are grouped under git status's headings with its short codes
  (`M `, ` M`, `??`, `UU`):
  - Unmerged paths;
  - Changes to be committed;
  - Changes not staged for commit;
  - Untracked files;
  - then "Ahead of 'main'": the commits main lacks.
- **Removed:**
  - the Refresh and Check Merge / Check Again buttons;
  - the "from <commit>" line;
  - the commit-guidance paragraph;
  - the read-only provenance line;
  - the overlap paragraph. A shared file now says "also changed by Agent 2"
    on its row.
- **The merge sheet** is titled `git merge atlas/…`, and the toggle reads
  "--no-verify (skip hooks)".
- **Counts:** the Changes count, the Tasks row's "files changed" and the
  stopped-task banner count only listed files. A merged task shows none.

**The merge check runs by itself** (`InspectionCoordinator.scheduleMergeCheck`):
- **When:** while the selected task's Changes tab is visible and its branch is
  ahead of the target.
- **How often:** once per HEAD and target pair. A moved branch on either side
  is checked again; unchanged commits are not, because `merge-tree` writes
  unreachable objects.
- **Retries:** with no answer for the pair (a merge attempt cleared it, or the
  cache evicted it), it runs again at once. A failed or stale check is
  retried after 10 s.
- **Merge…** still requires a current clean check, and the runtime re-checks
  the exact commits.

## Checks

| Check | Result |
| --- | --- |
| `cargo test --release` (Runtime) | 358 + 1 pass; clippy and fmt clean |
| `scripts/test_runtime.py` | 57 OK. The review case adds statuses, ahead/behind, project moves, a merge into the project (nothing listed again, preview without merged lines), one more commit, and detached |
| `scripts/test_integration.py` | OK (2 skips) |
| `swift test --package-path Core` | 257 pass, including the new `GitStatusTests` (git's sentences, section order, merged case, older runtimes) |
| `scripts/test_inspection_coordinator.sh` | pass, including the new automatic check case: Changes tab only, once per pair, again on a moved target, none when merged, again when cleared, failures retried after the delay |
| `scripts/test_session_inspector.sh` | 6 pass |
| Private Debug `xcodebuild` (`build/GitPanel/Debug`) | `BUILD SUCCEEDED`, no Atlas warnings; codesign OK |

Logs: `build/GitPanel/`.

## Review

One fresh reviewer, kept light:
- **Round 1: FAIL, 2 majors.**
  - The commits section listed every file since the task started.
  - The automatic check never reran after being cleared, evicted or failing,
    leaving an endless spinner.
- **Both were repaired in `79eb0c0`:** files are listed against the merge
  base, and the check reruns.
- **Confirmation: PASS,** with no new blocker or major. Its probe on this
  task listed 11 files (what main lacks) instead of 39.
- **Minor notes, not applied:**
  - while a recheck after a moved target runs, the previous clean check's
    Merge… can still show (the runtime refuses moved commits);
  - a failure that keeps recurring retries every 10 s, with no growing
    backoff.
- **Files:** `build/GitPanel/review-1/` (`review.md`, `confirmation.md`).

## Limits

- **Older runtimes:** a runtime without these fields (one still running from
  before an upgrade) shows one "Changes" list as before, without branch lines.
- **A different target:** with the project root on another branch, the panel
  compares with that branch, as the merge check does.

## User-owned acceptance

"Changes and merging" in [the UI checklist](UI_ACCEPTANCE_CHECKLIST.md).
