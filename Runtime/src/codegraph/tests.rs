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
