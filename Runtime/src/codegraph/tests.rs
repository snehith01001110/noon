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
    store.begin_base(&base()).unwrap();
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
    store.begin_base(&base()).unwrap();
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
    store.begin_base(&base()).unwrap();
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
    store.begin_base(&base()).unwrap();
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
    store.begin_base(&base()).unwrap();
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
    assert!(store.begin_base(&base()).is_err());
    assert!(Store::open_read_only(&project.join("missing.sqlite3")).is_err());
}

#[test]
fn the_dump_escapes_paths_and_text() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    store.begin_base(&base()).unwrap();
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
    store.begin_base(&base()).unwrap();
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
