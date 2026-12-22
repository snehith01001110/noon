//! MG7: what a move of the branch brought that no landing did, and to whom it is news.
use super::tests::{git, Project};
use base64::Engine;

type News = (usize, Vec<String>, Vec<String>);

impl Project {
    /// The next look's move: how many commits, the files, who is told.
    fn moved(&mut self) -> Option<News> {
        let found = self.observed();
        found.moved.map(|m| {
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
    assert_eq!((found.landed.len(), found.moved), (1, None));
    // Landed with a merge commit, and one of the user's own commits beside it: the
    // task that landed lacks that one too.
    p.work("b", "b.txt");
    p.commit_in(&root, "mine.txt");
    git(&root, &["merge", "-q", "--no-ff", "-m", "b", "atlas/b"]);
    let found = p.observed();
    assert_eq!(found.landed.len(), 1);
    let moved = found.moved.unwrap();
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

#[test]
fn a_rewrite_tells_nothing_and_takes_back_what_it_dropped() {
    let mut p = Project::new();
    p.start("a", true);
    let root = p.root.clone();
    let mine = p.commit_in(&root, "mine.txt");
    assert!(p.moved().is_some());
    git(&root, &["commit", "-q", "--amend", "-m", "other words"]);
    let found = p.observed();
    assert_eq!((found.moved, found.landed.len()), (None, 0));
    assert_eq!(found.gone.into_iter().collect::<Vec<_>>(), [mine]);
}
