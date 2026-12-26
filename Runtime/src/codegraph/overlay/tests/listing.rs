//! A listing that failed (LM5a review), and when the overlay is whole again (MP4).

use super::*;

#[test]
fn a_listing_that_fails_still_applies_the_named_paths() {
    let (temp, repo, mut store) = based(&[("a.js", "a\n")]);
    // A folder that is no repository: Git can't list it.
    let plain = temp.path().join("plain");
    fs::create_dir(&plain).unwrap();
    fs::write(plain.join("a.js"), "changed\n").unwrap();
    let applied = apply(&mut store, &delta(&plain, &["a.js"], true), 1).unwrap();
    assert!(applied.listing_failed.is_some() && applied.tracking_limited);
    assert_eq!(overlay(&store), [("a.js".into(), "modified")]);
    // MP4: still incomplete after a change named to it; whole once a listing works.
    let whole = |store: &Store| crate::codegraph::facts::whole(store, "s").unwrap() == Some(true);
    let applied = apply(&mut store, &delta(&plain, &["a.js"], false), 2).unwrap();
    assert!(applied.tracking_limited && !whole(&store));
    let applied = apply(&mut store, &delta(&repo, &[], true), 3).unwrap();
    assert!(!applied.tracking_limited && whole(&store));
}

#[test]
fn a_listing_that_cant_find_the_commits_isnt_whole() {
    // MP4 review: what the task committed would be missing without a word.
    let (_temp, repo, mut store) = based(&[("a.js", "a\n")]);
    fs::write(repo.join("a.js"), "changed\n").unwrap();
    git(&repo, &["commit", "-qam", "task"]);
    let head = git(&repo, &["rev-parse", "HEAD~1"]);
    assert!(listed(&repo, &"1".repeat(40)).is_err());
    let found = listed(&repo, &head).unwrap();
    assert_eq!(found.merge_base, Some(head));
    assert_eq!(found.paths, [b"a.js".to_vec()].into());
    // No common ancestor is an answer, not a failure.
    git(&repo, &["checkout", "-q", "--orphan", "other"]);
    assert!(listed(&repo, "").unwrap().head.is_none());
    git(&repo, &["commit", "-qm", "other"]);
    let applied = apply(&mut store, &delta(&repo, &[], true), 1).unwrap();
    assert!(applied.listing_failed.is_none() && !applied.tracking_limited);
}
