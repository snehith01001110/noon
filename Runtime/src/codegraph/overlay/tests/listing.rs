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
    let whole = |store: &Store| crate::codegraph::facts::whole(store, "s").unwrap();
    let applied = apply(&mut store, &delta(&plain, &["a.js"], false), 2).unwrap();
    assert!(applied.tracking_limited && !whole(&store));
    let applied = apply(&mut store, &delta(&repo, &[], true), 3).unwrap();
    assert!(!applied.tracking_limited && whole(&store));
}
