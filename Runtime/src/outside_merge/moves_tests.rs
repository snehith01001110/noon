//! MG7: what a move of the branch brought that no landing did, and to whom it is news.
use super::tests::{git, Project};
use base64::Engine;

type News = (usize, Vec<String>, Vec<String>);

impl Project {
    /// The next look's move: how many commits, the files, who is told.
    fn moved(&mut self) -> Option<News> {
        let mut gained = self.observed().moves.gained;
        assert!(gained.len() < 2, "{gained:?}");
        gained.pop().map(|m| {
            let path = |p: &str| {
                let raw = base64::engine::general_purpose::STANDARD.decode(p).unwrap();
                String::from_utf8(raw).unwrap()
            };
            let paths = m.paths.iter().map(|(_, p)| path(p)).collect();
            (m.commits, paths, m.live)
        })
    }
}

fn news(commits: usize, paths: &[&str], live: &[&str]) -> Option<News> {
    let owned = |v: &[&str]| v.iter().map(|s| s.to_string()).collect();
    Some((commits, owned(paths), owned(live)))
}

#[test]
fn the_users_commits_are_news_to_the_running_tasks_only() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("ended", false);
    let root = p.root.clone();
    p.commit_in(&root, "one.txt");
    p.commit_in(&root, "two.txt");
    assert_eq!(p.moved(), news(2, &["one.txt", "two.txt"], &["a"]));
    assert_eq!(p.moved(), None, "seen");
    // A file added and removed again shows nowhere.
    p.commit_in(&root, "gone.txt");
    git(&root, &["revert", "--no-edit", "HEAD"]);
    assert_eq!(p.moved(), None);
}

#[test]
fn another_branch_is_news_but_not_to_a_task_that_has_it() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("has", true);
    let root = p.root.clone();
    git(&root, &["switch", "-q", "-c", "side"]);
    p.commit_in(&root, "side.txt");
    git(&root, &["switch", "-q", "main"]);
    git(&p.task_dir("has"), &["merge", "-q", "side"]);
    git(&root, &["merge", "-q", "--no-ff", "-m", "side", "side"]);
    // The merge commit itself isn't counted.
    assert_eq!(p.moved(), news(1, &["side.txt"], &["a"]));
}

#[test]
fn a_landing_isnt_a_move_too_and_a_move_with_one_names_the_rest() {
    let mut p = Project::new();
    for name in ["a", "b", "c"] {
        p.start(name, true);
    }
    let root = p.root.clone();
    p.work("a", "a.txt");
    git(&root, &["merge", "-q", "--ff-only", "atlas/a"]);
    let found = p.observed();
    assert_eq!((found.landed.len(), found.moves.gained.len()), (1, 0));
    // Landed with a merge commit, and one of the user's own commits beside it: the
    // task that landed lacks that one too.
    p.work("b", "b.txt");
    p.commit_in(&root, "mine.txt");
    git(&root, &["merge", "-q", "--no-ff", "-m", "b", "atlas/b"]);
    let found = p.observed();
    assert_eq!(found.landed.len(), 1);
    let moved = &found.moves.gained[0];
    assert_eq!((moved.commits, moved.paths.len()), (1, 1));
    assert_eq!(moved.live, ["a", "b", "c"]);
}

#[test]
fn a_recorded_tip_isnt_news_even_once_its_commit_is_gone() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    let root = p.root.clone();
    // Noon's own merge: its row holds the task's tip.
    let tip = p.work("a", "a.txt");
    git(&root, &["merge", "-q", "--no-ff", "-m", "a", "atlas/a"]);
    p.recorded.insert(("a".into(), tip));
    p.recorded.insert(("x".into(), "1".repeat(40)));
    assert_eq!(p.moved(), None);
    p.commit_in(&root, "mine.txt");
    assert_eq!(p.moved(), news(1, &["mine.txt"], &["a", "b"]));
}

#[test]
fn a_squash_is_news_but_not_to_the_task_it_squashed() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    p.work("a", "a.txt");
    p.work("a", "more.txt");
    let root = p.root.clone();
    git(&root, &["merge", "-q", "--squash", "atlas/a"]);
    git(&root, &["commit", "-qm", "squashed a"]);
    assert_eq!(p.moved(), news(1, &["a.txt", "more.txt"], &["b"]));
}

/// What the rows say now: (branch, task, whether it still holds).
fn rows(p: &Project) -> Vec<(String, String, bool)> {
    let sql = "SELECT target_ref, live_sessions, dropped FROM branch_moves ORDER BY rowid";
    let mut statement = p.db.prepare(sql).unwrap();
    let rows = statement
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, !r.get::<_, bool>(2)?)))
        .unwrap();
    rows.map(|r| r.unwrap()).collect()
}

#[test]
fn a_rewrite_tells_nothing_and_takes_back_what_it_dropped() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    p.commit_in(&root, "mine.txt");
    assert!(p.moved().is_some());
    git(&root, &["commit", "-q", "--amend", "-m", "other words"]);
    let found = p.observed();
    assert_eq!((found.moves.gained.len(), found.landed.len()), (0, 0));
    assert!(!rows(&p)[0].2);
}

/// Review, major 2: a reset undone brings the same news back, not more of it.
#[test]
fn commits_back_after_a_reset_arent_news_again() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    let start = git(&root, &["rev-parse", "HEAD"]);
    for file in ["one.txt", "two.txt"] {
        p.commit_in(&root, file);
        assert_eq!(p.moved(), news(1, &[file], &["a"]));
    }
    git(&root, &["reset", "-q", "--hard", &start]);
    assert_eq!(p.moved(), None);
    assert!(rows(&p).iter().all(|r| !r.2));
    // Back, with one commit more, and to a task started meanwhile all of them are news.
    p.start("late", true);
    git(&root, &["reset", "-q", "--hard", "ORIG_HEAD"]);
    p.commit_in(&root, "three.txt");
    let found = p.observed().moves.gained;
    let told: Vec<_> = found.iter().map(|m| (m.commits, m.live.clone())).collect();
    assert_eq!(
        told,
        [(3, vec!["late".to_owned()]), (1, vec!["a".to_owned()])]
    );
    assert_ne!(found[0].request, found[1].request);
    assert!(rows(&p).iter().all(|r| r.2) && rows(&p).len() == 4);
}

/// Review, majors 2 and 3: the same commits on a second branch are news only to a task
/// that wasn't told of them on the first.
#[test]
fn commits_seen_on_a_side_branch_arent_told_again_on_main() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    git(&root, &["switch", "-q", "-c", "side"]);
    assert_eq!(p.moved(), None);
    p.commit_in(&root, "s1.txt");
    assert_eq!(p.moved(), news(1, &["s1.txt"], &["a"]));
    git(&root, &["switch", "-q", "main"]);
    assert_eq!(p.moved(), None);
    p.start("c", true);
    git(&root, &["merge", "-q", "--ff-only", "side"]);
    assert_eq!(p.moved(), news(1, &["s1.txt"], &["c"]));
    // The first names the side branch while there is one, then main, which has them.
    let row = |branch: &str, task: &str| {
        (
            format!("refs/heads/{branch}"),
            format!("[\"{task}\"]"),
            true,
        )
    };
    assert_eq!(rows(&p), [row("side", "a"), row("main", "c")]);
    git(&root, &["branch", "-q", "-D", "side"]);
    assert_eq!(p.moved(), None);
    assert_eq!(rows(&p), [row("main", "a"), row("main", "c")]);
    // Only what is new since is told to both.
    p.commit_in(&root, "s2.txt");
    assert_eq!(p.moved(), news(1, &["s2.txt"], &["a", "c"]));
}

/// Its second pass: only what a row told is left out, not all that led to it.
#[test]
fn commits_never_told_of_are_news_beside_those_that_were() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    git(&root, &["switch", "-q", "-c", "side"]);
    p.commit_in(&root, "before.txt");
    assert_eq!(p.moved(), None, "first sight of the branch");
    p.commit_in(&root, "seen.txt");
    assert_eq!(p.moved(), news(1, &["seen.txt"], &["a"]));
    git(&root, &["switch", "-q", "main"]);
    git(&root, &["merge", "-q", "--ff-only", "side"]);
    assert_eq!(p.moved(), news(1, &["before.txt"], &["a"]));
}

/// The same move again names the tasks that began meanwhile too.
#[test]
fn a_task_begun_during_a_reset_hears_of_the_same_commits() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    p.commit_in(&root, "one.txt");
    assert!(p.moved().is_some());
    git(&root, &["reset", "-q", "--hard", "HEAD~1"]);
    assert_eq!(p.moved(), None);
    p.start("c", true);
    git(&root, &["reset", "-q", "--hard", "ORIG_HEAD"]);
    assert_eq!(p.moved(), news(1, &["one.txt"], &["c"]));
    let both = "[\"a\",\"c\"]".to_owned();
    assert_eq!(rows(&p), [("refs/heads/main".to_owned(), both, true)]);
}

/// Its third pass: another branch that takes main doesn't take main's news.
#[test]
fn news_of_main_stays_mains_when_another_branch_takes_it() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    git(&root, &["switch", "-q", "-c", "feature"]);
    assert_eq!(p.moved(), None);
    git(&root, &["switch", "-q", "main"]);
    p.commit_in(&root, "fix.txt");
    assert!(p.moved().is_some());
    let main = [("refs/heads/main".to_owned(), "[\"a\"]".to_owned(), true)];
    git(&root, &["switch", "-q", "feature"]);
    git(&root, &["merge", "-q", "--ff-only", "main"]);
    assert_eq!(p.moved(), None);
    assert_eq!(rows(&p), main);
    git(&root, &["switch", "-q", "main"]);
    git(&root, &["branch", "-q", "-D", "feature"]);
    assert_eq!(p.moved(), None);
    assert_eq!(rows(&p), main);
}

/// Review, major 1: a list of files too long to read is cut; the next landing is seen.
#[test]
fn a_huge_change_is_told_and_doesnt_stop_the_looks() {
    let mut p = Project::new();
    p.start("a", true);
    p.start("b", true);
    let root = p.root.clone();
    std::fs::write(p.root.parent().unwrap().join("blob"), "x").unwrap();
    let blob = git(&root, &["hash-object", "-w", "../blob"]);
    let list: String = (0..70_000)
        .map(|i| {
            format!(
                "100644 {blob}\tvendor/{}/{i}-{}.js\n",
                "folder".repeat(6),
                i / 200
            )
        })
        .collect();
    let mut index = std::process::Command::new("git")
        .arg("-C")
        .arg(&root)
        .args(["update-index", "--index-info"])
        .stdin(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    std::io::Write::write_all(&mut index.stdin.take().unwrap(), list.as_bytes()).unwrap();
    assert!(index.wait().unwrap().success());
    git(&root, &["commit", "-qm", "vendor"]);
    let found = p.observed().moves.gained;
    assert_eq!((found.len(), found[0].live.len()), (1, 2));
    assert_eq!(found[0].paths.len(), crate::merge_news::MAX_PATHS + 1);
    p.work("a", "a.txt");
    git(&root, &["read-tree", "HEAD"]);
    git(&root, &["merge", "-q", "--no-ff", "-m", "a", "atlas/a"]);
    let found = p.observed();
    assert_eq!((found.landed.len(), found.moves.gained.len()), (1, 0));
}
