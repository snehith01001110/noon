//! PL26: an update builds the next index beside the one served (split from tests.rs, N9).
use super::*;

/// PL26: an update builds the next index beside the one served, and copies it in whole.
#[test]
fn an_update_serves_the_last_index_until_the_next_one_is_copied_in_whole() {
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
    // A task's overlay, written into the served index during the update.
    let mut served_store = open(&project);
    served_store.put_session(&session("t1")).unwrap();
    let mut batch = served_store.overlay_batch("t1").unwrap();
    batch
        .put(
            &changed("g/file0001.ts", OverlayStatus::Modified, 1),
            &[import("g/file0002.ts")],
        )
        .unwrap();
    batch.commit().unwrap();
    // A reader in the middle of a read across the swap keeps its snapshot of the
    // old index; one opened before it and reading after sees the new one whole.
    let during = crate::codegraph::query::open(&project).unwrap().unwrap();
    during.conn.execute_batch("BEGIN").unwrap();
    assert_eq!(count(&during, "files"), 300);
    let before = crate::codegraph::query::open(&project).unwrap().unwrap();
    Store::adopt_next(&project, &mut served_store, next).unwrap();
    assert_eq!(
        count(&during, "files"),
        300,
        "a read under way keeps its snapshot"
    );
    during.conn.execute_batch("COMMIT").unwrap();
    assert_eq!(count(&during, "files"), 200);
    assert_eq!(count(&before, "files"), 200);
    let check: String = before
        .conn
        .query_row("PRAGMA quick_check", [], |r| r.get(0))
        .unwrap();
    assert_eq!(check, "ok");
    drop((during, before));
    assert_eq!(
        served(),
        (crate::codegraph::base::EXTRACTOR.to_owned(), 200)
    );
    // The task's overlay came over, stale until its relist checks it.
    let stale: (i64, i64) = served_store
        .conn
        .query_row(
            "SELECT count(*), sum(stale) FROM overlays WHERE session = 't1'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(stale, (1, 1));
    assert_eq!(count(&served_store, "overlay_edges"), 1);
    // Nothing of the next index is left.
    for leftover in ["", "-wal", "-shm"] {
        assert!(
            !project
                .join(format!("{}{leftover}", crate::codegraph::store::NEXT_NAME))
                .exists(),
            "{leftover}"
        );
    }
    assert!(!crate::codegraph::base::is_update(
        served_store.meta().unwrap().as_ref()
    ));
    // Still written to in WAL mode, and opened again whole.
    let mode: String = served_store
        .conn
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "wal");
    drop(served_store);
    let reopened = Store::open(&project).unwrap();
    assert_eq!(reopened.rebuilt, None);
    assert_eq!(count(&reopened.store, "files"), 200);
}

/// PL26 review: an update interrupted between batches never leaves a mix; the old
/// index stays served whole until the copy commits.
#[test]
fn an_update_left_before_its_copy_leaves_the_last_index_served() {
    let (_temp, project) = folder();
    filled(&project, 50, 10);
    let updated = BaseMeta {
        extractor: crate::codegraph::base::EXTRACTOR.into(),
        ..base()
    };
    let mut next = Store::open_next(&project).unwrap();
    next.begin_base(&updated, "sha256:listing").unwrap();
    let mut batch = next.base_batch().unwrap();
    batch
        .put_file(&file("only.ts", "sha256:only"), &[])
        .unwrap();
    batch.commit().unwrap();
    next.finish_base(Status::Complete, &[]).unwrap();
    // The runtime ends here (the copy never ran): the old index is served, its
    // log is its own, and it opens without being made again.
    drop(next);
    let opened = Store::open(&project).unwrap();
    assert_eq!(opened.rebuilt, None);
    assert_eq!(count(&opened.store, "files"), 50);
    assert!(project.join(crate::codegraph::store::NEXT_NAME).exists());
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

/// PL26 review: a served index made at an older schema has the columns a migration
/// added last (`overlay_symbols.container`, schema 5); its overlays are copied by
/// column name.
#[test]
fn overlays_of_an_index_migrated_from_an_older_schema_are_carried_by_name() {
    let (_temp, project) = folder();
    filled(&project, 20, 5);
    let mut served = open(&project);
    served.put_session(&session("t1")).unwrap();
    let mut batch = served.overlay_batch("t1").unwrap();
    batch
        .put(&changed("g/file0001.ts", OverlayStatus::Modified, 1), &[])
        .unwrap();
    batch.commit().unwrap();
    // The table as a schema 5 index migrated forward has it: `container` last.
    served
        .conn
        .execute_batch(
            "PRAGMA foreign_keys = OFF;
             DROP TABLE overlay_symbols;
             CREATE TABLE overlay_symbols(
                 session TEXT NOT NULL, path BLOB NOT NULL, name TEXT NOT NULL,
                 kind TEXT NOT NULL, line INTEGER NOT NULL, end_line INTEGER NOT NULL,
                 digest TEXT NOT NULL,
                 FOREIGN KEY (session, path) REFERENCES overlays(session, path) ON DELETE CASCADE
             );
             ALTER TABLE overlay_symbols ADD COLUMN container TEXT;
             INSERT INTO overlay_symbols VALUES
                 ('t1', CAST('g/file0001.ts' AS BLOB), 'value', 'constant', 1, 1, 'sha256:d', NULL);
             PRAGMA foreign_keys = ON;",
        )
        .unwrap();
    let updated = BaseMeta {
        extractor: crate::codegraph::base::EXTRACTOR.into(),
        ..base()
    };
    let mut next = Store::open_next(&project).unwrap();
    next.begin_base(&updated, "sha256:listing").unwrap();
    next.finish_base(Status::Complete, &[]).unwrap();
    Store::adopt_next(&project, &mut served, next).unwrap();
    let carried: (String, Option<String>, String) = served
        .conn
        .query_row(
            "SELECT name, container, digest FROM overlay_symbols WHERE session = 't1'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .unwrap();
    assert_eq!(carried, ("value".into(), None, "sha256:d".into()));
}
