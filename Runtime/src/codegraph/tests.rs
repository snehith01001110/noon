//! LM1: the code graph store and its canonical dump.

use super::export::canonical;
use super::ids;
use super::store::*;
use std::fs;
use std::path::Path;

fn folder() -> (tempfile::TempDir, std::path::PathBuf) {
    let temp = tempfile::tempdir().unwrap();
    let project = temp.path().join("project");
    fs::create_dir(&project).unwrap();
    (temp, project)
}

fn open(project: &Path) -> Store {
    let opened = Store::open(project).unwrap();
    assert_eq!(opened.rebuilt, None);
    opened.store
}

fn base() -> BaseMeta {
    BaseMeta {
        extractor: "lm1-test.v1".into(),
        generation: 7,
        head: "a".repeat(40),
        index_sha256: "sha256:index".into(),
        publication_id: "sha256:publication".into(),
    }
}

fn file(path: &str, digest: &str) -> FileRow {
    FileRow {
        path: path.as_bytes().to_vec(),
        owner: Some("structure:dir:src".into()),
        language: Some("typescript".into()),
        size: 120,
        lines: Some(4),
        digest: digest.into(),
        flags: 0,
        status: FileStatus::Extracted,
        stamp: None,
    }
}

fn import(target: &str) -> Edge {
    Edge {
        target: Target::Path(target.as_bytes().to_vec()),
        kind: EdgeKind::Imports,
        count: 1,
        confidence: Confidence::Exact,
        resolver: "web".into(),
        reason: None,
        line: Some(1),
    }
}

fn unresolved(specifier: &str) -> Edge {
    Edge {
        target: Target::Unresolved(specifier.into()),
        confidence: Confidence::Likely,
        reason: Some("no such module".into()),
        ..import("x")
    }
}

fn session(id: &str) -> SessionRow {
    SessionRow {
        session: id.into(),
        worktree: format!("/worktrees/{id}").into_bytes(),
        head: Some("b".repeat(40)),
        merge_base: Some("a".repeat(40)),
        live: true,
        listed_at: Some(1_000),
        tracking_limited: false,
    }
}

fn changed(path: &str, status: OverlayStatus, observed_at: i64) -> OverlayRow {
    OverlayRow {
        path: path.as_bytes().to_vec(),
        base_digest: (status != OverlayStatus::Added).then(|| format!("sha256:base-{path}")),
        digest: (status != OverlayStatus::Deleted).then(|| format!("sha256:new-{path}")),
        status,
        size: (status != OverlayStatus::Deleted).then_some(10),
        language: Some("typescript".into()),
        observed_at,
        extracted_at: Some(observed_at + 5),
        stale: false,
    }
}

fn count(store: &Store, table: &str) -> i64 {
    store
        .conn
        .query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
        .unwrap()
}

#[test]
fn a_new_database_has_its_schema_and_reopens_with_its_content() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    assert_eq!(store.meta().unwrap(), None);
    store.begin_base(&base(), "sha256:listing").unwrap();
    assert_eq!(store.meta().unwrap().unwrap().status, Status::Building);
    let mut batch = store.base_batch().unwrap();
    batch
        .put_file(&file("src/a.ts", "sha256:a"), &[import("src/b.ts")])
        .unwrap();
    batch.put_file(&file("src/b.ts", "sha256:b"), &[]).unwrap();
    batch.commit().unwrap();
    let note = Note {
        code: "partial".into(),
        message: "1 file wasn't read.".into(),
    };
    let meta = store
        .finish_base(Status::Partial, std::slice::from_ref(&note))
        .unwrap();
    assert_eq!((meta.files, meta.edges, meta.notes), (2, 1, vec![note]));
    let dump = canonical(&store).unwrap();
    drop(store);
    let store = open(&project);
    let version: i64 = store
        .conn
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    let journal: String = store
        .conn
        .pragma_query_value(None, "journal_mode", |r| r.get(0))
        .unwrap();
    assert_eq!((version, journal.as_str()), (SCHEMA, "wal"));
    assert_eq!(canonical(&store).unwrap(), dump);
    // The read-only connection and the CLI's view are the same.
    let read_only = Store::open_read_only(&database_path(&project)).unwrap();
    assert_eq!(canonical(&read_only).unwrap(), dump);
}

#[test]
fn links_are_refused_and_left_alone() {
    let (temp, project) = folder();
    // The project folder is a link.
    let linked = temp.path().join("linked");
    std::os::unix::fs::symlink(&project, &linked).unwrap();
    assert!(Store::open(&linked).is_err());
    assert!(
        !project.join(FILE_NAME).exists(),
        "nothing made through the link"
    );
    // The database is a link: refused, the link and its target untouched.
    let target = temp.path().join("elsewhere.sqlite3");
    fs::write(&target, b"not mine").unwrap();
    std::os::unix::fs::symlink(&target, project.join(FILE_NAME)).unwrap();
    assert!(Store::open(&project).is_err());
    assert!(Store::open_read_only(&project.join(FILE_NAME)).is_err());
    assert!(fs::symlink_metadata(project.join(FILE_NAME))
        .unwrap()
        .file_type()
        .is_symlink());
    assert_eq!(fs::read(&target).unwrap(), b"not mine");
    fs::remove_file(project.join(FILE_NAME)).unwrap();
    // A sidecar that isn't a regular file.
    fs::create_dir(project.join(format!("{FILE_NAME}-wal"))).unwrap();
    assert!(Store::open(&project).is_err());
    assert!(project.join(format!("{FILE_NAME}-wal")).is_dir());
}

#[test]
fn an_untrusted_database_is_made_again() {
    let (_temp, project) = folder();
    let path = database_path(&project);
    // Not a database.
    fs::write(&path, vec![7u8; 8192]).unwrap();
    let opened = Store::open(&project).unwrap();
    assert!(opened.rebuilt.is_some());
    assert_eq!(opened.store.meta().unwrap(), None);
    drop(opened);
    // A database, but not a code graph.
    fs::remove_file(&path).unwrap();
    rusqlite::Connection::open(&path)
        .unwrap()
        .execute_batch("CREATE TABLE other(x)")
        .unwrap();
    let opened = Store::open(&project).unwrap();
    assert!(opened
        .rebuilt
        .as_deref()
        .unwrap()
        .contains("without a code graph schema"));
    drop(opened);
    // Another schema version.
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    store.conn.pragma_update(None, "user_version", 99).unwrap();
    drop(store);
    assert!(Store::open_read_only(&path).is_err());
    let opened = Store::open(&project).unwrap();
    assert!(opened.rebuilt.as_deref().unwrap().contains("schema 99"));
    assert_eq!(opened.store.meta().unwrap(), None, "made again, empty");
}

/// The same content written two ways: different orders, batch splits, files
/// written twice, removed and written again, and different times.
fn write(project: &Path, order: bool) -> String {
    let mut store = open(project);
    let mut paths = [
        "src/a.ts",
        "src/b.ts",
        "src/lib/c.ts",
        "README.md",
        "docs/x.md",
    ];
    if !order {
        paths.reverse();
    }
    store.begin_base(&base(), "sha256:listing").unwrap();
    for chunk in paths.chunks(if order { 2 } else { 3 }) {
        let mut batch = store.base_batch().unwrap();
        for path in chunk {
            let edges: Vec<Edge> = match *path {
                "src/a.ts" if order => vec![import("src/b.ts"), unresolved("react")],
                "src/a.ts" => vec![unresolved("react"), import("src/b.ts")],
                "src/lib/c.ts" => vec![import("src/a.ts")],
                _ => vec![],
            };
            batch
                .put_file(&file(path, &format!("sha256:{path}")), &edges)
                .unwrap();
        }
        batch.commit().unwrap();
    }
    if !order {
        // Written, removed and written again; a file removed for good.
        let mut batch = store.base_batch().unwrap();
        batch.remove_file(b"src/b.ts").unwrap();
        batch
            .put_file(&file("gone/old.ts", "sha256:old"), &[import("src/a.ts")])
            .unwrap();
        batch.commit().unwrap();
        let mut batch = store.base_batch().unwrap();
        batch
            .put_file(&file("src/b.ts", "sha256:src/b.ts"), &[])
            .unwrap();
        batch.remove_file(b"gone/old.ts").unwrap();
        batch.commit().unwrap();
    }
    store.finish_base(Status::Complete, &[]).unwrap();
    let sessions = if order { ["t1", "t2"] } else { ["t2", "t1"] };
    for id in sessions {
        store.put_session(&session(id)).unwrap();
    }
    let time = if order { 1_000 } else { 9_000 };
    let mut batch = store.overlay_batch("t1").unwrap();
    if order {
        batch
            .put(
                &changed("src/a.ts", OverlayStatus::Modified, time),
                &[import("src/new.ts")],
            )
            .unwrap();
        batch
            .put(&changed("src/new.ts", OverlayStatus::Added, time), &[])
            .unwrap();
        batch
            .put(&changed("docs/x.md", OverlayStatus::Deleted, time), &[])
            .unwrap();
    } else {
        batch
            .put(&changed("docs/x.md", OverlayStatus::Deleted, time), &[])
            .unwrap();
        batch
            .put(&changed("src/new.ts", OverlayStatus::Added, time), &[])
            .unwrap();
        batch
            .put(&changed("src/a.ts", OverlayStatus::Added, time), &[])
            .unwrap();
        batch
            .put(
                &changed("src/a.ts", OverlayStatus::Modified, time),
                &[import("src/new.ts")],
            )
            .unwrap();
        batch
            .put(
                &changed("src/tmp.ts", OverlayStatus::Added, time),
                &[import("src/a.ts")],
            )
            .unwrap();
        batch.remove(b"src/tmp.ts").unwrap();
    }
    batch.commit().unwrap();
    let mut batch = store.overlay_batch("t2").unwrap();
    batch
        .put(&changed("src/a.ts", OverlayStatus::Modified, time), &[])
        .unwrap();
    batch.commit().unwrap();
    canonical(&store).unwrap()
}

#[test]
fn the_dump_is_the_same_whatever_the_order_of_writes() {
    let (_one, first) = folder();
    let (_two, second) = folder();
    let dump = write(&first, true);
    assert_eq!(write(&second, false), dump);
    assert!(dump.contains("edge /src/a.ts imports ?react count=1 confidence=likely"));
    assert!(dump.contains(
        "overlay t1 /docs/x.md deleted base=sha256:base-docs/x.md language=typescript\n"
    ));
    assert!(!dump.contains("gone"), "{dump}");
    // Different content, a different dump.
    let mut store = open(&first);
    let mut batch = store.base_batch().unwrap();
    batch
        .put_file(&file("src/b.ts", "sha256:changed"), &[])
        .unwrap();
    batch.commit().unwrap();
    assert_ne!(canonical(&store).unwrap(), dump);
}

#[test]
fn a_view_is_the_base_with_its_overlay() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    for path in ["a.ts", "b.ts", "c.ts"] {
        batch
            .put_file(&file(path, &format!("sha256:{path}")), &[])
            .unwrap();
    }
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    store.put_session(&session("t1")).unwrap();
    assert_eq!(store.session("t1").unwrap().unwrap().revision, 0);
    let mut batch = store.overlay_batch("t1").unwrap();
    batch
        .put(
            &changed("b.ts", OverlayStatus::Modified, 1),
            &[import("d.ts")],
        )
        .unwrap();
    batch
        .put(&changed("c.ts", OverlayStatus::Deleted, 1), &[])
        .unwrap();
    batch
        .put(&changed("d.ts", OverlayStatus::Added, 1), &[])
        .unwrap();
    let (revision, digest) = batch.commit().unwrap();
    let view: Vec<(String, Origin)> = store
        .view("t1")
        .unwrap()
        .into_iter()
        .map(|f| (String::from_utf8(f.path).unwrap(), f.origin))
        .collect();
    assert_eq!(
        view,
        [
            ("a.ts".to_owned(), Origin::Base),
            ("b.ts".to_owned(), Origin::Overlay(OverlayStatus::Modified)),
            ("d.ts".to_owned(), Origin::Overlay(OverlayStatus::Added)),
        ]
    );
    assert_eq!(
        store.view("t1").unwrap()[1].digest,
        "sha256:new-b.ts",
        "the overlay's digest"
    );
    // Another session sees the base.
    store.put_session(&session("t2")).unwrap();
    assert_eq!(store.view("t2").unwrap().len(), 3);
    assert_eq!(revision, 1);
    assert_eq!(
        digest,
        ids::overlay_digest([
            (&b"b.ts"[..], Some("sha256:new-b.ts")),
            (&b"c.ts"[..], None),
            (&b"d.ts"[..], Some("sha256:new-d.ts")),
        ])
    );
    // An empty batch keeps the revision; a removal moves it.
    assert_eq!(store.overlay_batch("t1").unwrap().commit().unwrap().0, 1);
    let mut batch = store.overlay_batch("t1").unwrap();
    batch.remove(b"b.ts").unwrap();
    let (revision, after) = batch.commit().unwrap();
    assert_eq!(revision, 2);
    assert_ne!(after, digest);
    assert_eq!(
        count(&store, "overlay_edges"),
        0,
        "the removed file's edges went with it"
    );
    // Updating the session's row keeps its overlay; dropping it removes it.
    store
        .put_session(&SessionRow {
            live: false,
            ..session("t1")
        })
        .unwrap();
    let kept = store.session("t1").unwrap().unwrap();
    assert_eq!(
        (kept.row.live, kept.revision, kept.overlay_digest),
        (false, 2, after)
    );
    store.drop_session("t1").unwrap();
    assert!(store.session("t1").unwrap().is_none());
    assert_eq!(count(&store, "overlays"), 0);
    assert!(store.overlay_batch("t1").is_err(), "no such session");
    // A deleted file can't have edges; a failed write leaves nothing.
    let mut batch = store.overlay_batch("t2").unwrap();
    assert!(batch
        .put(
            &changed("a.ts", OverlayStatus::Deleted, 1),
            &[import("b.ts")]
        )
        .is_err());
    assert!(batch
        .put(
            &changed("a.ts", OverlayStatus::Modified, 1),
            &[import("b.ts"), import("b.ts")]
        )
        .is_err());
    assert_eq!(batch.commit().unwrap().0, 0, "nothing changed");
    assert_eq!(store.view("t2").unwrap().len(), 3);
}

#[test]
fn a_file_s_edges_are_replaced_whole_and_folders_follow_files() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    batch
        .put_file(
            &file("x/y/z.ts", "sha256:z"),
            &[import("a.ts"), import("b.ts")],
        )
        .unwrap();
    batch
        .put_file(&file("x/y/z.ts", "sha256:z2"), &[unresolved("lodash")])
        .unwrap();
    // The same edge twice in one file is a caller's mistake.
    assert!(batch
        .put_file(&file("q.ts", "sha256:q"), &[import("a.ts"), import("a.ts")])
        .is_err());
    batch.commit().unwrap();
    let meta = store.finish_base(Status::Complete, &[]).unwrap();
    assert_eq!((meta.files, meta.edges), (1, 1));
    assert_eq!(count(&store, "folders"), 3, "the root, x and x/y");
    assert!(
        !canonical(&store).unwrap().contains("/q.ts"),
        "the failed write left nothing"
    );
    let mut batch = store.base_batch().unwrap();
    batch.remove_file(b"x/y/z.ts").unwrap();
    batch.put_file(&file("top.ts", "sha256:t"), &[]).unwrap();
    batch.commit().unwrap();
    let meta = store.finish_base(Status::Complete, &[]).unwrap();
    assert_eq!((meta.files, meta.edges), (1, 0));
    assert_eq!(
        count(&store, "folders"),
        1,
        "x and x/y removed with their files"
    );
    assert!(store.finish_base(Status::Building, &[]).is_err());
}

#[test]
fn a_read_only_store_cannot_write() {
    let (_temp, project) = folder();
    drop(open(&project));
    let mut store = Store::open_read_only(&database_path(&project)).unwrap();
    assert!(store.begin_base(&base(), "sha256:listing").is_err());
    assert!(Store::open_read_only(&project.join("missing.sqlite3")).is_err());
}

#[test]
fn the_dump_escapes_paths_and_text() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    let mut row = file("x", "sha256:d");
    row.path = b"caf\xe9 x%.ts".to_vec();
    row.owner = Some("my group".into());
    row.lines = None;
    batch.put_file(&row, &[]).unwrap();
    batch.commit().unwrap();
    let dump = canonical(&store).unwrap();
    assert!(
        dump.contains("file /caf%E9%20x%25.ts id=file:") && dump.contains(" owner=my%20group "),
        "{dump}"
    );
    assert!(!dump.contains("lines="), "absent fields are left out");
    assert!(dump.contains("folder /\n"), "the root");
}

#[test]
fn the_export_command_prints_the_canonical_dump() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    let path = database_path(&project).display().to_string();
    let args = |list: &[&str]| list.iter().map(|a| a.to_string()).collect::<Vec<_>>();
    assert_eq!(
        super::command(&args(&["export", "--canonical", &path])).unwrap(),
        canonical(&store).unwrap()
    );
    assert!(super::command(&args(&["export", &path])).is_err());
    assert!(super::command(&args(&["export", "--canonical", "/nonexistent/db"])).is_err());
}

/// A store with `files` files in `per_folder`-file folders, closed (so the WAL
/// is checkpointed into the main file).
fn filled(project: &Path, files: usize, per_folder: usize) {
    let mut store = open(project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    for n in 0..files {
        let path = format!("f{:05}/file{n:06}.ts", n / per_folder);
        batch
            .put_file(
                &file(&path, &format!("sha256:{n}")),
                &[import("f00000/file000000.ts")],
            )
            .unwrap();
    }
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
}

#[test]
fn a_damaged_database_is_found_at_open_and_made_again() {
    // LM1 review: damage past the header (a b-tree page, interior pages) was
    // never classified, so the project's code graph stayed broken for good.
    for (offset_pages, pages) in [(0usize, 1usize), (3, 4)] {
        let (_temp, project) = folder();
        filled(&project, 2_000, 50);
        let path = database_path(&project);
        assert!(
            !project.join(format!("{FILE_NAME}-wal")).exists()
                || fs::metadata(project.join(format!("{FILE_NAME}-wal")))
                    .unwrap()
                    .len()
                    == 0
        );
        let mut bytes = fs::read(&path).unwrap();
        let page = 4096;
        // Page 1 keeps its 100-byte header; other pages are overwritten whole.
        let start = if offset_pages == 0 {
            100
        } else {
            offset_pages * page
        };
        let end = (offset_pages + pages) * page;
        assert!(bytes.len() > end);
        bytes[start..end].fill(0xA5);
        fs::write(&path, &bytes).unwrap();
        let opened = Store::open(&project).unwrap();
        assert!(opened.rebuilt.is_some(), "pages {offset_pages}+{pages}");
        assert_eq!(opened.store.meta().unwrap(), None, "made again, empty");
    }
    // What a later statement's damage looks like to the caller.
    let corrupt = rusqlite::Error::SqliteFailure(
        rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CORRUPT),
        None,
    );
    assert!(damaged(
        &anyhow::Error::new(corrupt).context("write a batch")
    ));
    let busy =
        rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_BUSY), None);
    assert!(!damaged(&anyhow::Error::new(busy)));
    // `remove` deletes it; the next open starts empty.
    let (_temp, project) = folder();
    filled(&project, 10, 5);
    Store::remove(&project).unwrap();
    assert!(!database_path(&project).exists());
    assert_eq!(open(&project).meta().unwrap(), None);
}

#[test]
fn openers_of_a_new_database_never_delete_each_other_s_work() {
    // LM1 review: two openers of a fresh folder could see each other's schema
    // half made, call it foreign and delete the other's live database.
    for round in 0..60 {
        let (_temp, project) = folder();
        let threads: Vec<_> = ["one", "two"]
            .into_iter()
            .map(|id| {
                let project = project.clone();
                std::thread::spawn(move || {
                    let opened = Store::open(&project).unwrap();
                    assert_eq!(opened.rebuilt, None, "round {round}");
                    let mut store = opened.store;
                    store.put_session(&session(id)).unwrap();
                })
            })
            .collect();
        for thread in threads {
            thread.join().unwrap();
        }
        let store = open(&project);
        assert!(store.session("one").unwrap().is_some(), "round {round}");
        assert!(store.session("two").unwrap().is_some(), "round {round}");
    }
}

#[test]
fn a_dump_is_one_snapshot_while_another_connection_writes() {
    // LM1 review: the dump's statements read different commits.
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    let writer = {
        let project = project.clone();
        std::thread::spawn(move || {
            let mut store = open(&project);
            for n in 0..150 {
                let mut batch = store.base_batch().unwrap();
                batch
                    .put_file(&file(&format!("d/{n:04}.ts"), "sha256:x"), &[])
                    .unwrap();
                // The file and the count in one commit.
                batch
                    .tx
                    .execute("UPDATE meta SET files = files + 1", [])
                    .unwrap();
                batch.commit().unwrap();
            }
        })
    };
    let reader = Store::open_read_only(&database_path(&project)).unwrap();
    let mut dumps = 0;
    while !writer.is_finished() || dumps == 0 {
        let dump = canonical(&reader).unwrap();
        let files = dump.lines().filter(|l| l.starts_with("file ")).count();
        let meta = dump.lines().find(|l| l.starts_with("meta ")).unwrap();
        assert!(
            meta.contains(&format!(" files={files} ")),
            "{meta} with {files} files"
        );
        dumps += 1;
    }
    writer.join().unwrap();
    assert!(dumps > 1);
}

#[test]
fn a_batch_waits_for_another_connection_s_write_instead_of_failing() {
    // LM1 review: a deferred batch that read first failed with BUSY_SNAPSHOT
    // when another connection committed before its first write.
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.put_session(&session("t1")).unwrap();
    let (started, wait) = std::sync::mpsc::channel();
    let other = {
        let project = project.clone();
        std::thread::spawn(move || {
            wait.recv().unwrap();
            let mut store = open(&project);
            store.begin_base(&base(), "sha256:listing").unwrap();
            let mut batch = store.base_batch().unwrap();
            batch.put_file(&file("a.ts", "sha256:a"), &[]).unwrap();
            batch.commit().unwrap();
        })
    };
    let mut batch = store.overlay_batch("t1").unwrap();
    started.send(()).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(150));
    batch
        .put(&changed("b.ts", OverlayStatus::Added, 1), &[])
        .unwrap();
    assert_eq!(batch.commit().unwrap().0, 1);
    other.join().unwrap();
    assert_eq!(store.view("t1").unwrap().len(), 2);
}

#[test]
#[ignore = "timing; run with --release -- --ignored"]
fn removing_many_folders_is_quick() {
    // LM1 review: without an index on folders(parent) each removed folder's
    // foreign key check scanned every folder (13,750 of 27,501: 3.5 s).
    let (_temp, project) = folder();
    filled(&project, 250_000, 9);
    let mut store = open(&project);
    let mut batch = store.base_batch().unwrap();
    for n in (0..250_000).filter(|n| (n / 9) % 2 == 1) {
        batch
            .remove_file(format!("f{:05}/file{n:06}.ts", n / 9).as_bytes())
            .unwrap();
    }
    batch.commit().unwrap();
    let started = std::time::Instant::now();
    store.finish_base(Status::Complete, &[]).unwrap();
    let elapsed = started.elapsed();
    eprintln!("finish_base removing about 13,900 folders: {elapsed:?}");
    assert!(
        elapsed < std::time::Duration::from_millis(500),
        "{elapsed:?}"
    );
}

#[test]
fn an_interrupted_build_of_the_same_listing_resumes_where_it_committed() {
    // LM2: only the batch in flight repeats.
    let (_temp, project) = folder();
    let mut store = open(&project);
    assert_eq!(store.begin_base(&base(), "sha256:one").unwrap(), 0);
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("a.ts", "sha256:a"), &[]).unwrap();
    batch.resume_at(256).unwrap();
    batch.commit().unwrap();
    // A batch that didn't commit moves nothing.
    let mut batch = store.base_batch().unwrap();
    batch.resume_at(512).unwrap();
    drop(batch);
    drop(store);
    let mut store = open(&project);
    assert_eq!(store.begin_base(&base(), "sha256:one").unwrap(), 256);
    // Another listing, or another map, starts over.
    assert_eq!(store.begin_base(&base(), "sha256:two").unwrap(), 0);
    let mut batch = store.base_batch().unwrap();
    batch.resume_at(256).unwrap();
    batch.commit().unwrap();
    let other = BaseMeta {
        generation: 8,
        ..base()
    };
    assert_eq!(store.begin_base(&other, "sha256:two").unwrap(), 0);
    // A finished base doesn't resume.
    store.finish_base(Status::Complete, &[]).unwrap();
    assert_eq!(store.begin_base(&other, "sha256:two").unwrap(), 0);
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

/// LM6: a base of `files` (path, owner) with `edges` (source, target, count).
fn mapped(project: &Path, files: &[(&str, Option<&str>)], edges: &[(&str, &str, u32)]) -> Store {
    let mut store = open(project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    for (path, owner) in files {
        let mut row = file(path, "sha256:x");
        row.owner = owner.map(str::to_owned);
        row.language = path.ends_with(".ts").then(|| "TypeScript".to_owned());
        let out: Vec<Edge> = edges
            .iter()
            .filter(|(s, _, _)| s == path)
            .map(|(_, t, n)| Edge {
                count: *n,
                ..import(t)
            })
            .collect();
        batch.put_file(&row, &out).unwrap();
    }
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    store
}

#[test]
fn map_files_come_in_owner_folder_name_order_as_columns() {
    let (_temp, project) = folder();
    let files = [
        ("web/src/b.ts", Some("pkg:web")),
        ("web/src/a.ts", Some("pkg:web")),
        ("api/main.py", Some("pkg:api")),
        ("api/lib/x.py", Some("pkg:api")),
        ("README.md", Some("repo")),
        ("loose.txt", None),
    ];
    mapped(&project, &files, &[]);
    let page = super::query::files(&project, None).unwrap();
    assert_eq!(page["status"], "complete");
    assert_eq!(page["files_total"], 6);
    assert_eq!(page["next_cursor"], serde_json::Value::Null);
    let owners: Vec<String> = serde_json::from_value(page["owners"].clone()).unwrap();
    let folders: Vec<String> = serde_json::from_value(page["folders"].clone()).unwrap();
    let rows = page["files"].as_array().unwrap();
    let listed: Vec<String> = rows
        .iter()
        .map(|r| {
            let folder = &folders[r[0].as_u64().unwrap() as usize];
            if folder.is_empty() {
                r[1].as_str().unwrap().to_owned()
            } else {
                format!("{folder}/{}", r[1].as_str().unwrap())
            }
        })
        .collect();
    // Owners by id, then folder, then name; files without an owner last.
    assert_eq!(
        listed,
        [
            "api/main.py",
            "api/lib/x.py",
            "web/src/a.ts",
            "web/src/b.ts",
            "README.md",
            "loose.txt"
        ]
    );
    let runs: Vec<(i64, usize, usize)> = serde_json::from_value(page["runs"].clone()).unwrap();
    let named: Vec<(Option<&str>, usize, usize)> = runs
        .iter()
        .map(|(o, first, count)| {
            (
                (*o >= 0).then(|| owners[*o as usize].as_str()),
                *first,
                *count,
            )
        })
        .collect();
    assert_eq!(
        named,
        [
            (Some("pkg:api"), 0, 2),
            (Some("pkg:web"), 2, 2),
            (Some("repo"), 4, 1),
            (None, 5, 1)
        ]
    );
    let languages: Vec<String> = serde_json::from_value(page["languages"].clone()).unwrap();
    assert_eq!(languages, ["TypeScript"]);
    assert_eq!(rows[2][2], 0, "a.ts is TypeScript");
    assert_eq!(rows[0][2], -1, "no language");
}

#[test]
fn map_files_page_by_revision_and_refuse_a_cursor_the_base_moved_past() {
    let (_temp, project) = folder();
    let names: Vec<String> = (0..200).map(|n| format!("src/f{n:03}.ts")).collect();
    let files: Vec<(&str, Option<&str>)> =
        names.iter().map(|n| (n.as_str(), Some("pkg"))).collect();
    let mut store = mapped(&project, &files, &[]);
    let mut seen = Vec::new();
    let mut cursor: Option<String> = None;
    loop {
        let page = super::query::files_within(&project, cursor.as_deref(), 2048).unwrap();
        assert!(serde_json::to_vec(&page).unwrap().len() < 4096);
        let first = page["first"].as_u64().unwrap() as usize;
        assert_eq!(first, seen.len());
        for row in page["files"].as_array().unwrap() {
            seen.push(row[1].as_str().unwrap().to_owned());
        }
        match page["next_cursor"].as_str() {
            Some(next) => cursor = Some(next.to_owned()),
            None => break,
        }
    }
    let expected: Vec<String> = (0..200).map(|n| format!("f{n:03}.ts")).collect();
    assert_eq!(seen, expected);
    // A write moves the revision: an old cursor is refused.
    let page = super::query::files_within(&project, None, 2048).unwrap();
    let cursor = page["next_cursor"].as_str().unwrap().to_owned();
    let mut batch = store.base_batch().unwrap();
    batch
        .put_file(&file("src/new.ts", "sha256:n"), &[])
        .unwrap();
    batch.commit().unwrap();
    assert!(super::query::files_within(&project, Some(&cursor), 2048).is_err());
}

#[test]
fn map_edges_join_two_owners_files_by_index_highest_count_first() {
    let (_temp, project) = folder();
    let files = [
        ("api/a.py", Some("pkg:api")),
        ("api/b.py", Some("pkg:api")),
        ("web/x.ts", Some("pkg:web")),
        ("web/y.ts", Some("pkg:web")),
    ];
    let edges = [
        ("web/x.ts", "api/a.py", 1),
        ("web/y.ts", "api/b.py", 5),
        ("web/x.ts", "web/y.ts", 2),
        ("api/a.py", "api/b.py", 3),
    ];
    let store = mapped(&project, &files, &edges);
    let revision = store.revision().unwrap();
    let between = super::query::edges(&project, revision, "pkg:web", "pkg:api", 10).unwrap();
    // File indexes: api/a.py 0, api/b.py 1, web/x.ts 2, web/y.ts 3.
    assert_eq!(
        between["edges"],
        serde_json::json!([[3, 1, 5, "exact"], [2, 0, 1, "exact"]])
    );
    assert_eq!(between["truncated"], false);
    let within = super::query::edges(&project, revision, "pkg:web", "pkg:web", 10).unwrap();
    assert_eq!(within["edges"], serde_json::json!([[2, 3, 2, "exact"]]));
    let limited = super::query::edges(&project, revision, "pkg:web", "pkg:api", 1).unwrap();
    assert_eq!(
        (
            limited["edges"].as_array().unwrap().len(),
            limited["truncated"].as_bool()
        ),
        (1, Some(true))
    );
    assert!(super::query::edges(&project, revision - 1, "pkg:web", "pkg:api", 10).is_err());
    // LM8d: lists of owners on each side: every edge among them, repeats once.
    let both = [
        "pkg:web".to_owned(),
        "pkg:api".to_owned(),
        "pkg:web".to_owned(),
    ];
    let among = super::query::edges_among(&project, revision, &both, &both, 10).unwrap();
    assert_eq!(
        among["edges"],
        serde_json::json!([
            [3, 1, 5, "exact"],
            [0, 1, 3, "exact"],
            [2, 3, 2, "exact"],
            [2, 0, 1, "exact"]
        ])
    );
    let many: Vec<String> = (0..=super::query::MAX_EDGE_OWNERS)
        .map(|n| format!("pkg:{n}"))
        .collect();
    for (from, to) in [(&many[..], &both[..1]), (&both[..1], &[][..])] {
        let refused = super::query::edges_among(&project, revision, from, to, 10).unwrap_err();
        assert_eq!(
            refused
                .downcast_ref::<crate::architecture::store::MethodError>()
                .map(|m| m.code()),
            Some("invalid_value")
        );
    }
    // No code graph yet: files says so.
    let (_other, empty) = folder();
    assert_eq!(super::query::files(&empty, None).unwrap()["status"], "none");
}

#[test]
fn the_revision_moves_only_when_a_file_or_its_edges_change() {
    // LM6 review: every write moved it, so readers refetched after no-op maps.
    let (_temp, project) = folder();
    let mut store = mapped(
        &project,
        &[("a.ts", Some("pkg")), ("b.ts", Some("pkg"))],
        &[],
    );
    let start = store.revision().unwrap();
    // A new map, a parse result, a resume point, a removal of nothing: no change.
    store
        .begin_base(
            &BaseMeta {
                generation: 9,
                ..base()
            },
            "sha256:two",
        )
        .unwrap();
    let mut batch = store.base_batch().unwrap();
    batch
        .put_parsed(b"a.ts", "js.v1:test", "sha256:x", b"{}")
        .unwrap();
    batch.resume_at(256).unwrap();
    batch.remove_file(b"not-there.ts").unwrap();
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    assert_eq!(store.revision().unwrap(), start);
    // A file, an owner, edges, a removal: each moves it.
    for step in 0..4 {
        let before = store.revision().unwrap();
        let mut batch = store.base_batch().unwrap();
        match step {
            0 => batch.put_file(&file("c.ts", "sha256:c"), &[]).unwrap(),
            1 => batch.set_owner(b"a.ts", Some("other")).unwrap(),
            2 => batch.set_edges(b"a.ts", &[import("b.ts")]).unwrap(),
            _ => batch.remove_file(b"c.ts").unwrap(),
        }
        batch.commit().unwrap();
        assert_eq!(store.revision().unwrap(), before + 1, "step {step}");
    }
}

#[test]
fn a_database_made_again_never_takes_back_an_old_revision() {
    let (_temp, project) = folder();
    let store = mapped(&project, &[("a.ts", Some("pkg"))], &[]);
    let old = store.revision().unwrap();
    let cursor = format!("{old}:1");
    drop(store);
    Store::remove(&project).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(2));
    let store = mapped(
        &project,
        &[("a.ts", Some("pkg")), ("b.ts", Some("pkg"))],
        &[],
    );
    assert!(store.revision().unwrap() > old);
    assert!(
        super::query::files(&project, Some(&cursor)).is_err(),
        "the old cursor is refused"
    );
}

#[test]
fn a_page_s_budget_counts_its_json_bytes() {
    // LM6 review: control characters escape to six bytes in JSON.
    let (_temp, project) = folder();
    let names: Vec<String> = (0..400)
        .map(|n| format!("{}{n:03}.txt", "\u{1}".repeat(40)))
        .collect();
    let files: Vec<(&str, Option<&str>)> =
        names.iter().map(|n| (n.as_str(), Some("pkg"))).collect();
    mapped(&project, &files, &[]);
    let mut cursor: Option<String> = None;
    let mut seen = 0;
    loop {
        let page = super::query::files_within(&project, cursor.as_deref(), 16 * 1024).unwrap();
        assert!(
            serde_json::to_vec(&page).unwrap().len() <= 16 * 1024,
            "within budget"
        );
        seen += page["files"].as_array().unwrap().len();
        assert_eq!(page["files_total"], 400, "the snapshot's own count");
        match page["next_cursor"].as_str() {
            Some(next) => cursor = Some(next.to_owned()),
            None => break,
        }
    }
    assert_eq!(seen, 400);
}

#[test]
fn a_file_read_again_with_the_same_content_changes_nothing() {
    // LM6 review: a re-read rewrote the row and dropped its edges, moving the
    // revision for a map with nothing changed.
    let (_temp, project) = folder();
    let mut store = mapped(
        &project,
        &[("a.ts", Some("pkg")), ("b.ts", Some("pkg"))],
        &[("a.ts", "b.ts", 1)],
    );
    let start = store.revision().unwrap();
    let mut batch = store.base_batch().unwrap();
    let mut row = file("a.ts", "sha256:x");
    row.owner = Some("pkg".into());
    row.language = Some("TypeScript".into());
    row.stamp = Some("new-stamp".into());
    batch.put_row(&row).unwrap();
    batch.commit().unwrap();
    assert_eq!(store.revision().unwrap(), start);
    assert_eq!(store.stamps().unwrap()[b"a.ts".as_slice()].0, "new-stamp");
    assert_eq!(
        store.edges_by_source().unwrap()[b"a.ts".as_slice()].len(),
        1,
        "edges kept"
    );
    // A new digest: the row changes and its old edges go.
    let mut batch = store.base_batch().unwrap();
    row.digest = "sha256:changed".into();
    batch.put_row(&row).unwrap();
    batch.commit().unwrap();
    assert_eq!(store.revision().unwrap(), start + 1);
    assert!(!store
        .edges_by_source()
        .unwrap()
        .contains_key(b"a.ts".as_slice()));
}

#[test]
fn edges_of_a_large_owner_take_linear_time() {
    // LM6 re-review: ranking inside the join made one owner's request grow
    // with the square of its files (8,000 files: 68 s).
    let (_temp, project) = folder();
    let names: Vec<String> = (0..8_000).map(|n| format!("big/f{n:05}.ts")).collect();
    let files: Vec<(&str, Option<&str>)> =
        names.iter().map(|n| (n.as_str(), Some("pkg"))).collect();
    let edges: Vec<(&str, &str, u32)> = (0..8_000)
        .flat_map(|n| (1..=3).map(move |k| (n, (n + k) % 8_000)))
        .map(|(s, t)| (names[s].as_str(), names[t].as_str(), 1))
        .collect();
    let store = mapped(&project, &files, &edges);
    let started = std::time::Instant::now();
    let reply =
        super::query::edges(&project, store.revision().unwrap(), "pkg", "pkg", 2_000).unwrap();
    assert_eq!(reply["edges"].as_array().unwrap().len(), 2_000);
    assert_eq!(reply["truncated"], true);
    assert!(
        started.elapsed() < std::time::Duration::from_secs(5),
        "{:?}",
        started.elapsed()
    );
}

fn found(symbols: Vec<atlas_syntax::symbols::Symbol>) -> atlas_syntax::symbols::Definitions {
    atlas_syntax::symbols::Definitions {
        symbols,
        limit: None,
    }
}

fn symbol(name: &str, line: u32) -> atlas_syntax::symbols::Symbol {
    atlas_syntax::symbols::Symbol {
        container: None,
        name: name.into(),
        kind: "function".into(),
        line,
        end_line: line + 1,
        digest: format!("sha256:{name}"),
    }
}

#[test]
fn a_file_s_symbols_are_replaced_whole_and_go_with_it() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("a.py", "sha256:1"), &[]).unwrap();
    batch
        .set_symbols(b"a.py", "sha256:1", "v", &found(vec![symbol("f", 1)]))
        .unwrap();
    batch.commit().unwrap();
    assert_eq!(store.symbols_of(b"a.py").unwrap(), [symbol("f", 1)]);
    let mut batch = store.base_batch().unwrap();
    batch
        .set_symbols(
            b"a.py",
            "sha256:2",
            "v",
            &found(vec![symbol("h", 3), symbol("g", 2)]),
        )
        .unwrap();
    assert_eq!(
        batch.symbol_sources().unwrap()[b"a.py".as_slice()],
        ("sha256:2".to_owned(), "v".to_owned())
    );
    batch.commit().unwrap();
    // Replaced whole, in line order.
    let names: Vec<String> = store
        .symbols_of(b"a.py")
        .unwrap()
        .into_iter()
        .map(|s| s.name)
        .collect();
    assert_eq!(names, ["g", "h"]);
    assert!(store.symbols_of(b"other.py").unwrap().is_empty());
    // A removed file's symbols go with it.
    let mut batch = store.base_batch().unwrap();
    batch.remove_file(b"a.py").unwrap();
    batch.commit().unwrap();
    assert_eq!(count(&store, "symbols"), 0);
    assert_eq!(count(&store, "symbol_files"), 0);
}

#[test]
fn a_schema_4_code_graph_gains_its_symbol_tables_and_keeps_the_rest() {
    // LM10a review: no rebuild from schema 4 (the parse caches and overlays
    // stay).
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("a.py", "sha256:1"), &[]).unwrap();
    batch.commit().unwrap();
    store
        .conn
        .execute_batch(
            "DROP TABLE overlay_symbol_files; DROP TABLE overlay_symbols; DROP TABLE symbols;
             DROP TABLE symbol_files; ALTER TABLE overlay_sessions DROP COLUMN edges_unresolved;
             PRAGMA user_version = 4;",
        )
        .unwrap();
    drop(store);
    // A reader sees it as it is, with no symbol tables.
    let reader = Store::open_read_only(&crate::codegraph::store::database_path(&project)).unwrap();
    assert!(!reader.has_symbols().unwrap());
    drop(reader);
    let opened = Store::open(&project).unwrap();
    assert_eq!(opened.rebuilt, None);
    let store = opened.store;
    assert!(store.has_symbols().unwrap());
    assert_eq!(store.file_rows().unwrap().len(), 1);
    assert_eq!(store.symbol_source(b"a.py").unwrap(), None);
}

#[test]
fn a_schema_6_code_graph_gains_its_tasks_unresolved_edges_and_keeps_the_rest() {
    // TR1b: the column added in place, none known until a task's next delta.
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("a.py", "sha256:1"), &[]).unwrap();
    batch.commit().unwrap();
    store
        .conn
        .execute_batch(
            "ALTER TABLE overlay_sessions DROP COLUMN edges_unresolved; PRAGMA user_version = 6;",
        )
        .unwrap();
    drop(store);
    let opened = Store::open(&project).unwrap();
    assert_eq!(opened.rebuilt, None);
    let version: i64 = opened
        .store
        .conn
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    assert_eq!(version, crate::codegraph::store::SCHEMA);
    assert_eq!(opened.store.file_rows().unwrap().len(), 1);
    assert!(opened.store.sessions().unwrap().is_empty());
}

#[test]
fn a_schema_5_code_graph_gains_its_containers() {
    // CO6 review: the column added in place; the extraction's version moved,
    // so the symbols are made again.
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("a.py", "sha256:1"), &[]).unwrap();
    batch.commit().unwrap();
    store
        .conn
        .execute_batch(
            "ALTER TABLE symbols DROP COLUMN container; ALTER TABLE overlay_symbols DROP COLUMN container;
             ALTER TABLE overlay_sessions DROP COLUMN edges_unresolved; PRAGMA user_version = 5;",
        )
        .unwrap();
    drop(store);
    let reader = Store::open_read_only(&crate::codegraph::store::database_path(&project)).unwrap();
    assert!(!reader.has_symbols().unwrap(), "read as pending");
    drop(reader);
    let opened = Store::open(&project).unwrap();
    assert_eq!(opened.rebuilt, None);
    let mut store = opened.store;
    let mut batch = store.base_batch().unwrap();
    let mut held = symbol("m", 2);
    held.container = Some("A".into());
    batch
        .set_symbols(b"a.py", "sha256:1", "v", &found(vec![held.clone()]))
        .unwrap();
    batch.commit().unwrap();
    assert_eq!(store.symbols_of(b"a.py").unwrap(), [held]);
}

/// PL26: an update builds the next index beside the one served, and swaps it in whole.
#[test]
fn an_update_serves_the_last_index_until_the_next_one_is_swapped_in_whole() {
    let (_temp, project) = folder();
    filled(&project, 300, 50);
    let old = base();
    let served = || {
        let reader = super::query::open(&project)
            .unwrap()
            .expect("a served index");
        let meta = reader.meta().unwrap().unwrap();
        (meta.base.extractor, count(&reader, "files"))
    };
    assert_eq!(served(), (old.extractor.clone(), 300));
    // The served index is another extractor's and complete: an update.
    assert!(super::base::is_update(
        open(&project).meta().unwrap().as_ref()
    ));
    // The next index is built beside it; part of the way, the old one is still served.
    let updated = BaseMeta {
        extractor: super::base::EXTRACTOR.into(),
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
    assert!(project.join(super::store::NEXT_NAME).exists());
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
    let before = super::query::open(&project).unwrap().unwrap();
    let old_size = std::fs::metadata(super::store::database_path(&project))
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
    assert_eq!(served(), (super::base::EXTRACTOR.to_owned(), 200));
    for leftover in ["", "-wal", "-shm"] {
        assert!(
            !project
                .join(format!("{}{leftover}", super::store::NEXT_NAME))
                .exists(),
            "{leftover}"
        );
    }
    assert!(
        std::fs::metadata(super::store::database_path(&project))
            .unwrap()
            .len()
            < old_size
    );
    assert!(!super::base::is_update(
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
    assert!(project.join(super::store::NEXT_NAME).exists());
    Store::discard_next(&project).unwrap();
    assert!(!project.join(super::store::NEXT_NAME).exists());
    drop(Store::open_next(&project).unwrap());
    Store::remove(&project).unwrap();
    assert!(!project.join(super::store::NEXT_NAME).exists());
    assert!(!super::store::database_path(&project).exists());
    // A building index (an interrupted first build) is no update: it is built in place.
    let mut store = open(&project);
    store.begin_base(&base(), "sha256:listing").unwrap();
    assert!(!super::base::is_update(store.meta().unwrap().as_ref()));
}
