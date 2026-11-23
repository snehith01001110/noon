//! OG8: `session.changes`' `target_upstream`, on real repositories: a bare origin
//! standing for GitHub, the project's clone on `main` tracking `origin/main`, a second
//! clone where pull requests are merged, and the task a worktree on `atlas/t`, as Noon
//! makes one.
use crate::review::Review;
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::process::Command;

fn git(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "T")
        .env("GIT_AUTHOR_EMAIL", "t@example.invalid")
        .env("GIT_COMMITTER_NAME", "T")
        .env("GIT_COMMITTER_EMAIL", "t@example.invalid")
        .env_remove("GIT_TRACE2_EVENT")
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8(out.stdout).unwrap().trim().to_owned()
}

struct Fixture {
    _dir: tempfile::TempDir,
    /// The project's folder: a clone of origin on `main`.
    root: PathBuf,
    /// Where pull requests are merged and pushed ("GitHub").
    github: PathBuf,
    /// The task's workspace, on `atlas/t`.
    task: PathBuf,
    base: String,
}

fn commit(dir: &Path, file: &str) -> String {
    std::fs::write(dir.join(file), format!("{file}\n")).unwrap();
    git(dir, &["add", "-A"]);
    git(dir, &["commit", "-qm", file]);
    git(dir, &["rev-parse", "HEAD"])
}

impl Fixture {
    fn new() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let top = dir.path().canonicalize().unwrap();
        let (origin, root, github, task) = (
            top.join("origin.git"),
            top.join("project"),
            top.join("github"),
            top.join("task"),
        );
        git(&top, &["init", "-q", "--bare", "-b", "main", "origin.git"]);
        git(&top, &["clone", "-q", origin.to_str().unwrap(), "project"]);
        git(&root, &["checkout", "-q", "-b", "main"]);
        commit(&root, "base.txt");
        git(&root, &["push", "-q", "-u", "origin", "main"]);
        git(&top, &["clone", "-q", origin.to_str().unwrap(), "github"]);
        let base = git(&root, &["rev-parse", "main"]);
        git(
            &root,
            &[
                "worktree",
                "add",
                "-q",
                "-b",
                "atlas/t",
                task.to_str().unwrap(),
                "main",
            ],
        );
        Fixture {
            _dir: dir,
            root,
            github,
            task,
            base,
        }
    }

    /// The task's branch pushed and merged on GitHub with a merge commit, as a pull
    /// request's Merge button does; the project fetches but doesn't pull.
    fn merge_on_github(&self) {
        git(&self.root, &["push", "-q", "origin", "atlas/t"]);
        git(&self.github, &["fetch", "-q", "origin"]);
        git(
            &self.github,
            &[
                "merge",
                "-q",
                "--no-ff",
                "-m",
                "Merge pull request #1",
                "origin/atlas/t",
            ],
        );
        git(&self.github, &["push", "-q", "origin", "main"]);
        git(&self.root, &["fetch", "-q", "origin"]);
    }

    fn summary(&self) -> Value {
        let session: crate::database::Session = serde_json::from_value(serde_json::json!({
            "id": "t", "project_id": "p", "title": "t", "provider": "test", "program": "true",
            "args": [], "workspace": self.task.to_str().unwrap(), "branch": "atlas/t",
            "state": "running", "created_at": 0, "exit_code": null, "error": null,
            "attention": false, "base_commit": self.base,
        }))
        .unwrap();
        Review::new(session, &self.root.join(".git"), &self.root)
            .unwrap()
            .summary()
            .unwrap()
    }
}

#[test]
fn a_task_merged_on_github_is_in_the_upstream_while_main_is_behind_it() {
    let f = Fixture::new();
    commit(&f.task, "one.txt");
    let head = commit(&f.task, "two.txt");
    f.merge_on_github();
    let s = f.summary();
    // What Merge merges into keeps its meaning: the local main, two behind the task.
    assert_eq!(s["target_ref"], "refs/heads/main");
    assert_eq!(
        (s["ahead"].as_u64(), s["behind"].as_u64()),
        (Some(2), Some(0))
    );
    let up = &s["target_upstream"];
    assert_eq!(up["ref"], "refs/remotes/origin/main");
    assert_eq!(up["name"], "origin/main");
    assert_eq!(up["commit"], git(&f.root, &["rev-parse", "origin/main"]));
    // The two commits and the merge commit.
    assert_eq!(up["target_behind"], 3);
    assert_eq!(up["contains_head"], true);
    assert_eq!(up["contains_own"], true);
    assert_eq!(s["head_commit"], head);
}

#[test]
fn an_upstream_ahead_without_the_task_doesnt_contain_it() {
    let f = Fixture::new();
    commit(&f.task, "mine.txt");
    commit(&f.github, "theirs.txt");
    git(&f.github, &["push", "-q", "origin", "main"]);
    git(&f.root, &["fetch", "-q", "origin"]);
    let up = &f.summary()["target_upstream"];
    assert_eq!(up["target_behind"], 1);
    assert_eq!(up["contains_head"], false);
    assert_eq!(up["contains_own"], false);
}

#[test]
fn no_upstream_and_a_gone_one_read_null() {
    let f = Fixture::new();
    commit(&f.task, "mine.txt");
    f.merge_on_github();
    // Gone: still configured, its remote-tracking branch deleted (a prune).
    git(&f.root, &["update-ref", "-d", "refs/remotes/origin/main"]);
    let s = f.summary();
    assert!(s["target_upstream"].is_null(), "{s}");
    assert_eq!(s["ahead"], 1);
    // None configured.
    git(&f.root, &["fetch", "-q", "origin"]);
    git(&f.root, &["branch", "-q", "--unset-upstream", "main"]);
    assert!(f.summary()["target_upstream"].is_null());
    // A local upstream (`remote = .`) isn't a remote's branch.
    git(&f.root, &["branch", "-q", "other", "main"]);
    git(
        &f.root,
        &["branch", "-q", "--set-upstream-to", "other", "main"],
    );
    assert!(f.summary()["target_upstream"].is_null());
}

#[test]
fn a_diverged_target_counts_only_what_the_upstream_has_and_it_lacks() {
    let f = Fixture::new();
    commit(&f.task, "mine.txt");
    f.merge_on_github();
    // The user's own commit on main, never pushed.
    commit(&f.root, "local.txt");
    let s = f.summary();
    assert_eq!(
        (s["ahead"].as_u64(), s["behind"].as_u64()),
        (Some(1), Some(1))
    );
    let up = &s["target_upstream"];
    assert_eq!(up["target_behind"], 2);
    assert_eq!(up["contains_head"], true);
    assert_eq!(up["contains_own"], true);
}

#[test]
fn a_task_with_no_commits_of_its_own_is_contained_but_not_ahead() {
    // The app reads "In origin/main" only for a task ahead of main with commits of its
    // own; one at its base is trivially in the upstream.
    let f = Fixture::new();
    commit(&f.github, "theirs.txt");
    git(&f.github, &["push", "-q", "origin", "main"]);
    git(&f.root, &["fetch", "-q", "origin"]);
    let s = f.summary();
    assert_eq!(s["ahead"], 0);
    assert_eq!(s["head_commit"], f.base);
    assert_eq!(s["target_upstream"]["contains_head"], true);
    assert_eq!(s["target_upstream"]["contains_own"], false);
    assert_eq!(s["target_upstream"]["target_behind"], 1);
}

#[test]
fn uncommitted_files_are_listed_beside_a_contained_head() {
    let f = Fixture::new();
    commit(&f.task, "mine.txt");
    f.merge_on_github();
    std::fs::write(f.task.join("mine.txt"), "edited\n").unwrap();
    std::fs::write(f.task.join("new.txt"), "new\n").unwrap();
    let s = f.summary();
    assert_eq!(s["target_upstream"]["contains_head"], true);
    assert_eq!(s["target_upstream"]["contains_own"], true);
    let files = s["files"].as_array().unwrap();
    assert!(
        files
            .iter()
            .any(|f| f["path"] == "new.txt" && f["status"] == "?"),
        "{s}"
    );
    assert!(
        files
            .iter()
            .any(|f| f["path"] == "mine.txt" && !f["worktree_status"].is_null()),
        "{s}"
    );
}

#[test]
fn after_the_pull_the_task_is_in_main_and_the_upstream_has_nothing_more() {
    let f = Fixture::new();
    commit(&f.task, "mine.txt");
    f.merge_on_github();
    git(&f.root, &["pull", "-q", "--ff-only"]);
    let s = f.summary();
    assert_eq!(s["ahead"], 0);
    assert_eq!(s["target_upstream"]["target_behind"], 0);
    assert_eq!(s["target_upstream"]["contains_head"], true);
    assert_eq!(s["target_upstream"]["contains_own"], false);
}

#[test]
fn a_task_that_only_caught_up_with_the_upstream_has_no_work_of_its_own_there() {
    // Review: the agent synced its branch with origin/main before working. Its HEAD is
    // past main and in origin/main, but it made nothing: no "In origin/main".
    let f = Fixture::new();
    commit(&f.github, "theirs.txt");
    git(&f.github, &["push", "-q", "origin", "main"]);
    git(&f.root, &["fetch", "-q", "origin"]);
    git(&f.task, &["merge", "-q", "--ff-only", "origin/main"]);
    let s = f.summary();
    assert_eq!(s["ahead"], 1);
    assert_ne!(s["head_commit"], f.base);
    assert_eq!(s["target_upstream"]["contains_head"], true);
    assert_eq!(s["target_upstream"]["contains_own"], false);
    // Then its own commit, merged on GitHub, is its own work there.
    commit(&f.task, "mine.txt");
    f.merge_on_github();
    let s = f.summary();
    assert_eq!(s["target_upstream"]["contains_head"], true);
    assert_eq!(s["target_upstream"]["contains_own"], true);
}
