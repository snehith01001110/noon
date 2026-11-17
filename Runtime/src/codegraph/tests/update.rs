//! PL26: an update builds the next index beside the one served (split from tests.rs, N9).
use super::*;

/// PL26: an update builds the next index beside the one served, and swaps it in whole.
#[test]
fn an_update_serves_the_last_index_until_the_next_one_is_swapped_in_whole() {
    let (_temp, project) = folder();
    filled(&project, 300, 50);
    let old = base();
    let served = || {
        let reader = crate::codegraph::query::open(&project)
            .unwrap()
            .expect("a served index");
        let meta = reader.meta().unwrap().unwrap();
        (meta.base.extractor, count(&reader, "files"))
    };
    assert_eq!(served(), (old.extractor.clone(), 300));
    // The served index is another extractor's and complete: an update.
    assert!(crate::codegraph::base::is_update(
        open(&project).meta().unwrap().as_ref()
    ));
    // The next index is built beside it; part of the way, the old one is still served.
    let updated = BaseMeta {
        extractor: crate::codegraph::base::EXTRACTOR.into(),
        ..old.clone()
    };
    {
        let mut next = Store::open_next(&project).unwrap();
        next.begin_base(&updated, "sha256:listing").unwrap();
        let mut batch = next.base_batch().unwrap();
        for n in 0..120 {
            batch
                .put_file(
                    &file(&format!("g/file{n:04}.ts"), &format!("sha256:{n}")),
                    &[],
                )
                .unwrap();
        }
        batch.resume_at(120).unwrap();
        batch.commit().unwrap();
        // Killed here: the next index is left; the old one is still whole and served.
    }
    assert_eq!(served(), (old.extractor.clone(), 300));
    assert!(project.join(crate::codegraph::store::NEXT_NAME).exists());
    // Started again: the update goes on from its last batch, then is swapped in.
    let mut next = Store::open_next(&project).unwrap();
    assert_eq!(next.begin_base(&updated, "sha256:listing").unwrap(), 120);
    let mut batch = next.base_batch().unwrap();
    for n in 120..200 {
        batch
            .put_file(
                &file(&format!("g/file{n:04}.ts"), &format!("sha256:{n}")),
                &[],
            )
            .unwrap();
    }
    batch.commit().unwrap();
    next.finish_base(Status::Complete, &[]).unwrap();
    // A reader of the old index, open across the swap, keeps reading it whole.
    let before = crate::codegraph::query::open(&project).unwrap().unwrap();
    let old_size = std::fs::metadata(crate::codegraph::store::database_path(&project))
        .unwrap()
        .len();
    let promoted = Store::promote_next(&project, next).unwrap();
    assert_eq!(promoted.rebuilt, None);
    assert_eq!(
        count(&before, "files"),
        300,
        "an open reader keeps the old index"
    );
    drop(before);
    // One step: the served name is the new index; nothing of the next is left, and
    // the old index's space went with its name.
    assert_eq!(
        served(),
        (crate::codegraph::base::EXTRACTOR.to_owned(), 200)
    );
    for leftover in ["", "-wal", "-shm"] {
        assert!(
            !project
                .join(format!("{}{leftover}", crate::codegraph::store::NEXT_NAME))
                .exists(),
            "{leftover}"
        );
    }
    assert!(
        std::fs::metadata(crate::codegraph::store::database_path(&project))
            .unwrap()
            .len()
            < old_size
    );
    assert!(!crate::codegraph::base::is_update(
        promoted.store.meta().unwrap().as_ref()
    ));
    // Written to again in WAL mode, as before.
    let mode: String = promoted
        .store
        .conn
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "wal");
}

#[test]
fn a_next_index_is_removed_with_the_project_or_when_moot() {
    let (_temp, project) = folder();
    filled(&project, 10, 5);
    drop(Store::open_next(&project).unwrap());
    assert!(project.join(crate::codegraph::store::NEXT_NAME).exists());
    Store::discard_next(&project).unwrap();
    assert!(!project.join(crate::codegraph::store::NEXT_NAME).exists());
    drop(Store::open_next(&project).unwrap());
    Store::remove(&project).unwrap();
    assert!(!project.join(crate::codegraph::store::NEXT_NAME).exists());
    assert!(!crate::codegraph::store::database_path(&project).exists());
    // A building index (an interrupted first build) is no update: it is built in place.
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    assert!(!crate::codegraph::base::is_update(
        store.meta().unwrap().as_ref()
    ));
}

#[test]
fn rows_another_extractor_made_are_never_trusted_by_their_stamps() {
    // LM3a review: a build interrupted after an extractor bump left the old
    // rows' stamps trusted by the next build, so they were never read again.
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:one").unwrap();
    let mut batch = store.base_batch().unwrap();
    let mut row = file("a.ts", "sha256:a");
    row.stamp = Some("1:2:3:4:5.6:7.8".into());
    batch.put_file(&row, &[]).unwrap();
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    assert_eq!(store.stamps().unwrap().len(), 1);
    // The same extractor, a new map: stamps kept.
    let next = BaseMeta {
        generation: 8,
        ..base()
    };
    store.begin_base(&next, "sha256:two").unwrap();
    assert_eq!(store.stamps().unwrap().len(), 1);
    // Another extractor: every stamp cleared before any batch.
    let bumped = BaseMeta {
        extractor: "lm3-test.v2".into(),
        ..next
    };
    store.begin_base(&bumped, "sha256:two").unwrap();
    assert!(store.stamps().unwrap().is_empty());
    // A row the new extractor wrote keeps its stamp when that build resumes.
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&row, &[]).unwrap();
    batch.resume_at(256).unwrap();
    batch.commit().unwrap();
    assert_eq!(store.begin_base(&bumped, "sha256:two").unwrap(), 256);
    assert_eq!(store.stamps().unwrap().len(), 1);
}
