//! OG1: who landed in a move of the branch, on real repositories: the project's
//! checkout on `main` and each task a worktree on `atlas/<name>`, as Noon makes them.
use super::*;
use base64::Engine;
use std::path::{Path, PathBuf};
use std::process::Command;

pub(super) struct Project {
    _dir: tempfile::TempDir,
    pub(super) root: PathBuf,
    seen: BTreeMap<String, String>,
    pub(super) recorded: HashSet<(String, String)>,
    /// The recorded moves.
    pub(super) db: rusqlite::Connection,
    tasks: Vec<Task>,
}

pub(super) fn git(dir: &Path, args: &[&str]) -> String {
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

impl Project {
    pub(super) fn new() -> Project {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap().join("project");
        std::fs::create_dir(&root).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        std::fs::write(root.join("base.txt"), "base\n").unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "base"]);
        let db = rusqlite::Connection::open_in_memory().unwrap();
        db.execute_batch(
            "CREATE TABLE projects(id TEXT PRIMARY KEY); INSERT INTO projects VALUES('p');",
        )
        .unwrap();
        crate::branch_moves::migrate(&db).unwrap();
        let mut project = Project {
            _dir: dir,
            root,
            seen: BTreeMap::new(),
            recorded: HashSet::new(),
            db,
            tasks: Vec::new(),
        };
        project.observe();
        project
    }

    pub(super) fn task_dir(&self, name: &str) -> PathBuf {
        self.root.parent().unwrap().join(name)
    }

    /// A task as Noon starts one: a worktree on `atlas/<name>` from main.
    pub(super) fn start(&mut self, name: &str, live: bool) {
        let dir = self.task_dir(name);
        git(
            &self.root,
            &[
                "worktree",
                "add",
                "-q",
                "-b",
                &format!("atlas/{name}"),
                dir.to_str().unwrap(),
                "main",
            ],
        );
        self.tasks.push(Task {
            id: name.into(),
            branch: format!("atlas/{name}"),
            base_commit: Some(git(&self.root, &["rev-parse", "main"])),
            live,
        });
    }

    pub(super) fn commit_in(&self, dir: &Path, file: &str) -> String {
        std::fs::write(dir.join(file), format!("{file}\n")).unwrap();
        git(dir, &["add", "-A"]);
        git(dir, &["commit", "-qm", file]);
        git(dir, &["rev-parse", "HEAD"])
    }

    pub(super) fn work(&self, name: &str, file: &str) -> String {
        self.commit_in(&self.task_dir(name), file)
    }

    fn look(&self) -> Found {
        let common = self.root.join(".git");
        look(Look {
            project: "p".into(),
            repository: crate::repository_identity::Repository::capture(&self.root, &common)
                .unwrap(),
            seen: self.seen.clone(),
            tasks: self.tasks.clone(),
            recorded: self.recorded.clone(),
            told: crate::branch_moves::told(&self.db, "p").unwrap(),
        })
    }

    /// A look as the runtime makes it: what landed is recorded, the commit seen.
    fn observe(&mut self) -> Vec<Landing> {
        self.observed().landed
    }

    pub(super) fn observed(&mut self) -> Found {
        let found = self.look();
        assert_eq!(found.error, None);
        if let Some((reference, commit)) = found.now.clone() {
            self.seen.insert(reference, commit);
        }
        for (rows, dropped) in [(&found.moves.dropped, true), (&found.moves.back, false)] {
            crate::branch_moves::set_aside(&self.db, "p", rows, dropped).unwrap();
        }
        for moved in &found.moves.gained {
            crate::branch_moves::record(&self.db, "p", moved, 1).unwrap();
        }
        for landing in &found.landed {
            self.recorded
                .insert((landing.session.clone(), landing.tip.clone()));
        }
        found
    }

    fn who(&mut self) -> Vec<String> {
        self.observe().into_iter().map(|l| l.session).collect()
    }
}

fn paths(landing: &Landing) -> Vec<(String, String)> {
    landing
        .paths
        .iter()
        .map(|(status, path)| {
            let raw = base64::engine::general_purpose::STANDARD
                .decode(path)
                .unwrap();
            (status.clone(), String::from_utf8(raw).unwrap())
        })
        .collect()
}

#[test]
fn a_fast_forward_lands_its_task_with_its_files_and_the_tasks_behind_it() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    p.start("idle", false);
    let tip = p.work("a", "a.txt");
    let before = p.seen["refs/heads/main"].clone();
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    let landed = p.observe();
    assert_eq!(landed.len(), 1, "{landed:?}");
    let landing = &landed[0];
    assert_eq!(
        (
            landing.session.as_str(),
            landing.target_ref.as_str(),
            landing.tip.as_str()
        ),
        ("a", "refs/heads/main", tip.as_str())
    );
    assert_eq!(
        (landing.before.as_str(), landing.after.as_str()),
        (before.as_str(), tip.as_str())
    );
    assert_eq!(
        paths(landing),
        vec![("added".to_owned(), "a.txt".to_owned())]
    );
    // Told: the running task behind; not the landed one, nor one that isn't running.
    assert_eq!(landing.live, vec!["b".to_owned()]);
    // Looking again changes nothing.
    assert!(p.who().is_empty());
}

#[test]
fn a_merge_commit_lands_its_task() {
    let mut p = Project::new();
    p.start("a", true);
    p.work("a", "a.txt");
    p.commit_in(&p.root.clone(), "main-only.txt");
    p.observe();
    git(
        &p.root,
        &["merge", "-q", "--no-ff", "-m", "merge a", "atlas/a"],
    );
    let landed = p.observe();
    assert_eq!(
        landed
            .iter()
            .map(|l| l.session.as_str())
            .collect::<Vec<_>>(),
        ["a"]
    );
    // Only the task's own change, not main's commit it didn't have.
    assert_eq!(
        paths(&landed[0]),
        vec![("added".to_owned(), "a.txt".to_owned())]
    );
}

#[test]
fn the_users_own_commit_a_squash_and_a_reset_land_no_task() {
    let mut p = Project::new();
    p.start("a", true);
    p.work("a", "a.txt");
    p.commit_in(&p.root.clone(), "mine.txt");
    assert!(p.who().is_empty(), "the user's own commit");
    git(&p.root, &["merge", "-q", "--squash", "atlas/a"]);
    git(&p.root, &["commit", "-qm", "squashed a"]);
    assert!(p.who().is_empty(), "a squash isn't recognised");
    git(&p.root, &["reset", "-q", "--hard", "HEAD~2"]);
    assert!(p.who().is_empty(), "a reset");
    // The reset is what was seen last: a landing after it counts.
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    assert_eq!(p.who(), ["a"]);
}

#[test]
fn a_task_that_took_the_branch_landed_nothing() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    p.work("a", "a.txt");
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    // b fast-forwards to main before Noon looks (a restart, a slow look).
    git(&p.task_dir("b"), &["merge", "-q", "--ff-only", "main"]);
    let landed = p.observe();
    assert_eq!(
        landed
            .iter()
            .map(|l| l.session.as_str())
            .collect::<Vec<_>>(),
        ["a"]
    );
    // b has `after` already: it isn't told.
    assert!(landed[0].live.is_empty(), "{landed:?}");
}

#[test]
fn a_pull_that_brings_a_task_lands_it_but_not_a_task_that_took_it() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    let tip = p.work("a", "a.txt");
    // As a pull of a merged pull request writes it: the reflog names no task.
    git(
        &p.root,
        &[
            "update-ref",
            "-m",
            "pull: Fast-forward",
            "refs/heads/main",
            &tip,
        ],
    );
    git(&p.root, &["reset", "-q", "--hard"]);
    git(&p.task_dir("b"), &["merge", "-q", "--ff-only", "main"]);
    assert_eq!(p.who(), ["a"]);
}

#[test]
fn a_task_with_no_commits_never_lands() {
    let mut p = Project::new();
    p.commit_in(&p.root.clone(), "mine.txt");
    // Started on the moved branch before Noon looked: its tip is in the move.
    p.start("empty", true);
    assert!(p.who().is_empty());
}

#[test]
fn two_tasks_in_one_move_each_land_with_their_own_files() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("d", true);
    p.work("a", "a.txt");
    p.work("d", "d.txt");
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    git(
        &p.root,
        &["merge", "-q", "--no-ff", "-m", "merge d", "atlas/d"],
    );
    let landed = p.observe();
    let mut who: Vec<_> = landed
        .iter()
        .map(|l| (l.session.clone(), paths(l)))
        .collect();
    who.sort();
    assert_eq!(
        who,
        vec![
            (
                "a".to_owned(),
                vec![("added".to_owned(), "a.txt".to_owned())]
            ),
            (
                "d".to_owned(),
                vec![("added".to_owned(), "d.txt".to_owned())]
            ),
        ]
    );
}

#[test]
fn a_landing_recorded_already_isnt_again_and_each_later_landing_is() {
    let mut p = Project::new();
    p.start("a", true);
    let first = p.work("a", "one.txt");
    // Noon's own merge recorded it (the row's source is the task's tip).
    p.recorded.insert(("a".into(), first.clone()));
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    assert!(p.who().is_empty(), "already recorded");
    let second = p.work("a", "two.txt");
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    let landed = p.observe();
    assert_eq!(
        landed.iter().map(|l| l.tip.as_str()).collect::<Vec<_>>(),
        [second.as_str()]
    );
    assert_eq!(
        paths(&landed[0]),
        vec![("added".to_owned(), "two.txt".to_owned())]
    );
    let third = p.work("a", "three.txt");
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    assert_eq!(p.observe()[0].tip, third);
}

#[test]
fn first_sight_another_branch_and_a_detached_head_record_nothing() {
    let mut p = Project::new();
    p.start("a", true);
    p.work("a", "a.txt");
    p.seen.clear();
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    assert!(p.who().is_empty(), "first sight");
    git(&p.root, &["switch", "-q", "-c", "other"]);
    assert!(p.who().is_empty(), "another branch, first seen");
    git(&p.root, &["switch", "-q", "--detach", "main"]);
    let found = p.look();
    assert_eq!(
        (found.now, found.landed, found.error),
        (None, Vec::new(), None)
    );
    // Back on main after a landing made while detached: it is told.
    git(&p.root, &["switch", "-q", "main"]);
    let tip = p.work("a", "later.txt");
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    assert_eq!(
        p.observe()
            .iter()
            .map(|l| l.tip.clone())
            .collect::<Vec<_>>(),
        [tip]
    );
}

#[test]
fn a_task_that_only_caught_up_with_the_branch_landed_nothing() {
    // The review's three cases: a task with no commits of its own reaching the
    // branch's new commit before Noon looks.
    for catch_up in [
        &["rebase", "-q", "main"][..],
        &["checkout", "-q", "-B", "atlas/d", "main"][..],
        &["reset", "-q", "--hard", "main"][..],
    ] {
        let mut p = Project::new();
        p.start("d", true);
        p.commit_in(&p.root.clone(), "mine.txt");
        git(&p.task_dir("d"), catch_up);
        assert!(p.who().is_empty(), "{catch_up:?}");
    }
    // After Noon's own merge (by commit id, recorded), a task that rebased onto it.
    let mut p = Project::new();
    p.start("a", true);
    p.start("d", true);
    let tip = p.work("a", "a.txt");
    p.recorded.insert(("a".into(), tip.clone()));
    git(&p.root, &["merge", "-q", "--no-ff", "-m", "merge a", &tip]);
    git(&p.task_dir("d"), &["rebase", "-q", "main"]);
    assert!(p.who().is_empty());
}

#[test]
fn a_task_that_rebased_its_own_commits_and_landed_by_a_pull_counts() {
    let mut p = Project::new();
    p.start("d", true);
    p.work("d", "d.txt");
    p.commit_in(&p.root.clone(), "mine.txt");
    p.observe();
    git(&p.task_dir("d"), &["rebase", "-q", "main"]);
    let tip = git(&p.task_dir("d"), &["rev-parse", "HEAD"]);
    // A pull that brings it (the reflog names no task).
    git(
        &p.root,
        &[
            "update-ref",
            "-m",
            "pull: Fast-forward",
            "refs/heads/main",
            &tip,
        ],
    );
    git(&p.root, &["reset", "-q", "--hard"]);
    assert_eq!(p.who(), ["d"]);
}

#[test]
fn a_commit_seen_that_no_longer_exists_is_as_a_reset() {
    let mut p = Project::new();
    p.start("a", true);
    p.work("a", "a.txt");
    p.seen.insert("refs/heads/main".into(), "1".repeat(40));
    git(&p.root, &["merge", "-q", "--ff-only", "atlas/a"]);
    let found = p.look();
    assert_eq!((found.error, found.landed.len()), (None, 0));
    assert!(found.now.is_some(), "the new commit is remembered");
}

#[test]
fn a_pull_request_merged_on_github_lands_its_task_when_main_is_pulled() {
    // OG8: the task's branch pushed, merged on GitHub with a merge commit and fetched;
    // the project's main reads it only once pulled, and then the task landed.
    let mut p = Project::new();
    let top = p.root.parent().unwrap().to_path_buf();
    git(&top, &["init", "-q", "--bare", "-b", "main", "origin.git"]);
    let origin = top.join("origin.git");
    git(
        &p.root,
        &["remote", "add", "origin", origin.to_str().unwrap()],
    );
    git(&p.root, &["push", "-q", "-u", "origin", "main"]);
    git(&top, &["clone", "-q", origin.to_str().unwrap(), "github"]);
    let github = top.join("github");
    p.start("a", true);
    p.start("b", true);
    p.work("a", "a.txt");
    git(&p.root, &["push", "-q", "origin", "atlas/a"]);
    git(&github, &["fetch", "-q", "origin"]);
    git(
        &github,
        &[
            "merge",
            "-q",
            "--no-ff",
            "-m",
            "Merge pull request #1",
            "origin/atlas/a",
        ],
    );
    git(&github, &["push", "-q", "origin", "main"]);
    git(&p.root, &["fetch", "-q", "origin"]);
    assert!(p.who().is_empty());
    git(&p.root, &["pull", "-q", "--ff-only"]);
    assert_eq!(p.who(), ["a"]);
}
