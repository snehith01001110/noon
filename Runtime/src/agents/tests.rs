//! AC1: the facts' unit tests (the stores' equalities and timings are
//! `scripts/test_agent_facts.py`'s, on a real runtime).

use super::facts::{self, Facts, Known, NOT_INDEXED};
use crate::database::{Database, Session};
use serde_json::json;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

fn session(
    id: &str,
    project: &str,
    provider: &str,
    state: &str,
    created_at: i64,
    title: &str,
) -> Session {
    serde_json::from_value(json!({
        "id": id, "project_id": project, "title": title, "provider": provider,
        "program": "/bin/sh", "args": [], "workspace": format!("/fixture/{id}"),
        "branch": format!("atlas/{id}"), "state": state, "created_at": created_at, "attention": false
    }))
    .unwrap()
}

/// A data folder: project p with this task (`me`), a live Claude task named
/// in the app's file, an ended Codex task without a name, an archived task;
/// project q with a live task. Returns the writer, kept open as the runtime
/// keeps it.
fn fixture(data: &Path) -> Database {
    let db = Database::open(&data.join("atlas.sqlite3")).unwrap();
    for (id, path) in [("p", "/fixture/p"), ("q", "/fixture/q")] {
        db.0.execute(
            "INSERT INTO projects VALUES(?1, ?1, ?2, ?3)",
            [id, path, &format!("{path}/.git")],
        )
        .unwrap();
    }
    let mut archived = session("old", "p", "Claude Code", "exited", 4, "Old work");
    archived.archived = true;
    for record in [
        session("me", "p", "Claude Code", "running", 10, "My task"),
        session(
            "live",
            "p",
            "Claude Code",
            "running",
            5,
            "Rename the parser\nand its tests",
        ),
        session("ended", "p", "Codex", "exited", 20, &"x".repeat(80)),
        archived,
        session("elsewhere", "q", "Codex", "running", 30, "Another project"),
    ] {
        // Saved through the transitions a task goes through.
        let target = record.state.clone();
        let mut step = record;
        for state in ["preparing", "running", "exited"] {
            step.state = state.into();
            db.save_session(&step).unwrap();
            if state == target {
                break;
            }
        }
    }
    std::fs::write(
        data.join("agent-identities-v1.json"),
        json!({"schemaVersion": 1, "agents": [
            {"sessionID": "live", "slot": 3},
            {"sessionID": "me", "slot": 1, "name": "Mine"},
            {"sessionID": "elsewhere", "slot": 2, "name": "Other project"}
        ]})
        .to_string(),
    )
    .unwrap();
    db
}

#[test]
fn titles_are_their_first_line_cut_at_sixty_characters() {
    assert_eq!(
        facts::short_title("Rename the parser\nand its tests"),
        "Rename the parser"
    );
    assert_eq!(facts::short_title("\n  \n  Fix it  \nmore"), "Fix it");
    let long = "word ".repeat(20);
    let cut = facts::short_title(&long);
    assert_eq!(cut.chars().count(), 60, "{cut}");
    assert!(cut.ends_with('…'), "{cut}");
    assert_eq!(facts::short_title(&"é".repeat(60)), "é".repeat(60));
    assert_eq!(facts::short_title(""), "");
}

#[test]
fn others_name_this_project_s_tasks_live_first_and_say_there_is_no_index() {
    let dir = tempfile::tempdir().unwrap();
    let _writer = fixture(dir.path());
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let others = facts.others().unwrap();
    let ids: Vec<&str> = others
        .tasks
        .iter()
        .map(|t| t.task.session.as_str())
        .collect();
    // Live first, then newest; not this task, the archived one or project q's.
    assert_eq!(ids, ["live", "ended"]);
    assert_eq!(others.total, 2);
    let live = &others.tasks[0];
    assert_eq!(live.task.name, "Agent 3");
    assert_eq!(live.task.title, "Rename the parser");
    assert_eq!((live.state, live.live), ("working", true));
    let ended = &others.tasks[1];
    assert!(
        ended.task.name.starts_with("the Codex task started at "),
        "{}",
        ended.task.name
    );
    assert_eq!(ended.task.title.chars().count(), 60);
    assert_eq!((ended.state, ended.live), ("ended", false));
    assert_eq!(others.behind.as_deref(), Some(NOT_INDEXED));
    assert!(others.as_of > 0);
}

#[test]
fn without_an_index_file_shared_and_find_answer_empty_and_say_so() {
    let dir = tempfile::tempdir().unwrap();
    let _writer = fixture(dir.path());
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let file = facts.file("src/lib.rs").unwrap();
    assert!(file.changed_by.is_empty() && file.near.is_empty() && file.conflicts.is_empty());
    assert_eq!(file.behind.as_deref(), Some(NOT_INDEXED));
    let shared = facts.shared().unwrap();
    assert!(shared.with.is_empty() && shared.merge_order.is_none());
    assert_eq!(shared.target.result, "pending");
    assert_eq!(shared.behind.as_deref(), Some(NOT_INDEXED));
    let found = facts.find("lib", 10).unwrap();
    assert!(found.files.is_empty() && found.systems.is_empty());
    assert_eq!(found.behind.as_deref(), Some(NOT_INDEXED));
    // Nothing known: the live task is new, nothing shared.
    let delta = facts.since(&Known::default()).unwrap();
    assert_eq!(
        delta
            .started
            .iter()
            .map(|t| t.session.as_str())
            .collect::<Vec<_>>(),
        ["live"]
    );
    assert!(delta.ended.is_empty() && delta.shared.is_empty() && delta.conflicts.is_empty());
    let told = delta.known.clone();
    assert!(facts.since(&told).unwrap().is_empty());
    // A task that was told about and is gone now has ended.
    let mut told = told;
    told.tasks.insert("ended".into(), "working".into());
    assert_eq!(facts.since(&told).unwrap().ended[0].session, "ended");
}

#[test]
fn a_task_of_another_project_is_refused_and_names_fall_back() {
    let dir = tempfile::tempdir().unwrap();
    let _writer = fixture(dir.path());
    assert!(Facts::open(dir.path(), "p", "elsewhere").is_err());
    assert!(Facts::open(dir.path(), "p", "missing").is_err());
    // An unreadable or oversized names file gives no names, never an error.
    std::fs::write(dir.path().join("agent-identities-v1.json"), "{not json").unwrap();
    assert!(facts::agent_names(dir.path()).is_empty());
    std::fs::write(
        dir.path().join("agent-identities-v1.json"),
        vec![b' '; 300 * 1024],
    )
    .unwrap();
    assert!(facts::agent_names(dir.path()).is_empty());
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let others = facts.others().unwrap();
    assert!(others.tasks[0]
        .task
        .name
        .starts_with("the Claude Code task started at "));
}

#[test]
fn a_read_only_data_folder_answers_and_nothing_is_written() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir(&data).unwrap();
    let writer = fixture(&data);
    let listing = |path: &Path| {
        let mut names: Vec<(String, u64)> = std::fs::read_dir(path)
            .unwrap()
            .map(|e| {
                let e = e.unwrap();
                (
                    e.file_name().to_string_lossy().into_owned(),
                    e.metadata().unwrap().len(),
                )
            })
            .collect();
        names.sort();
        names
    };
    let before = listing(&data);
    std::fs::set_permissions(&data, std::fs::Permissions::from_mode(0o500)).unwrap();
    let result = std::panic::catch_unwind(|| {
        let facts = Facts::open(&data, "p", "me").unwrap();
        facts.others().unwrap();
        facts.file("a.txt").unwrap();
        facts.shared().unwrap();
        facts.find("a", 5).unwrap();
        // The read-only connection refuses a write.
        let reader = Database::open_read_only(&data.join("atlas.sqlite3")).unwrap();
        assert!(reader.0.execute("DELETE FROM sessions", []).is_err());
    });
    std::fs::set_permissions(&data, std::fs::Permissions::from_mode(0o700)).unwrap();
    result.unwrap();
    assert_eq!(listing(&data), before);
    assert_eq!(writer.sessions().unwrap().len(), 5);
}

#[test]
fn the_read_only_opener_refuses_what_isn_t_a_database() {
    let dir = tempfile::tempdir().unwrap();
    assert!(Database::open_read_only(&dir.path().join("missing.sqlite3")).is_err());
    std::fs::write(dir.path().join("empty.sqlite3"), b"").unwrap();
    assert!(Database::open_read_only(&dir.path().join("empty.sqlite3")).is_err());
    std::fs::write(dir.path().join("text.sqlite3"), b"not a database at all, padded past one hundred bytes ........................................").unwrap();
    assert!(Database::open_read_only(&dir.path().join("text.sqlite3")).is_err());
    std::os::unix::fs::symlink(
        dir.path().join("text.sqlite3"),
        dir.path().join("link.sqlite3"),
    )
    .unwrap();
    assert!(Database::open_read_only(&dir.path().join("link.sqlite3")).is_err());
}

/// The bars' store: 20,000 base files in 20 systems, each importing two
/// others; ten live tasks each changing 5,000 files (overlapping their
/// neighbours'), with their own edges; this task changing 100.
fn large(data: &Path) -> Database {
    use crate::codegraph::store::{
        BaseMeta, Confidence, Edge, EdgeKind, FileRow, FileStatus, OverlayRow, OverlayStatus,
        SessionRow, Status, Store, Target,
    };
    let db = Database::open(&data.join("atlas.sqlite3")).unwrap();
    db.0.execute(
        "INSERT INTO projects VALUES('p','p','/fixture/p','/fixture/p/.git')",
        [],
    )
    .unwrap();
    let tasks: Vec<String> = std::iter::once("me".to_owned())
        .chain((0..10).map(|k| format!("t{k:02}")))
        .collect();
    for (n, id) in tasks.iter().enumerate() {
        let mut record = session(
            id,
            "p",
            if n % 2 == 0 { "Claude Code" } else { "Codex" },
            "preparing",
            n as i64,
            "Work",
        );
        db.save_session(&record).unwrap();
        record.state = "running".into();
        db.save_session(&record).unwrap();
    }
    let project = crate::architecture::jobs::project_directory(data, "p");
    std::fs::create_dir_all(&project).unwrap();
    let path = |n: usize| format!("src/s{:02}/f{n:05}.ts", n % 20);
    let edge = |n: usize| Edge {
        target: Target::Path(path(n % 20_000).into_bytes()),
        kind: EdgeKind::Imports,
        count: 1,
        confidence: Confidence::Exact,
        resolver: "test".into(),
        reason: None,
        line: Some(1),
    };
    let mut store: Store = Store::open(&project).unwrap().store;
    store
        .begin_base(
            &BaseMeta {
                extractor: "test".into(),
                generation: 1,
                head: String::new(),
                index_sha256: String::new(),
                publication_id: "sha256:p".into(),
            },
            "sha256:listing",
        )
        .unwrap();
    let mut files: Vec<usize> = (0..20_000).collect();
    files.sort_by_key(|n| path(*n));
    let mut batch = store.base_batch().unwrap();
    for n in files {
        batch
            .put_file(
                &FileRow {
                    path: path(n).into_bytes(),
                    owner: Some(format!("o{:02}", n % 20)),
                    language: Some("typescript".into()),
                    size: 1,
                    lines: Some(1),
                    digest: format!("sha256:{n}"),
                    flags: 0,
                    status: FileStatus::Extracted,
                    stamp: None,
                },
                &[edge(n + 1), edge(n + 7)],
            )
            .unwrap();
    }
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    for (k, id) in tasks.iter().enumerate() {
        store
            .put_session(&SessionRow {
                session: id.clone(),
                worktree: format!("/w/{id}").into_bytes(),
                head: None,
                merge_base: None,
                live: true,
                listed_at: Some(1_000 + k as i64),
                tracking_limited: false,
            })
            .unwrap();
        let changed: Vec<usize> = if k == 0 {
            (0..100).collect()
        } else {
            ((k - 1) * 1_500..(k - 1) * 1_500 + 5_000).collect()
        };
        let mut batch = store.overlay_batch(id).unwrap();
        for n in changed {
            batch
                .put(
                    &OverlayRow {
                        path: path(n % 20_000).into_bytes(),
                        base_digest: Some(format!("sha256:{n}")),
                        digest: Some(format!("sha256:{id}{n}")),
                        status: OverlayStatus::Modified,
                        size: Some(1),
                        language: Some("typescript".into()),
                        observed_at: 2_000,
                        extracted_at: Some(2_000),
                        stale: false,
                    },
                    &[edge(n + 1), edge(n + 3)],
                )
                .unwrap();
        }
        // AC1 review: tasks add files too, grouped by their folder's system:
        // 200 a task in new folders under each system's.
        for n in 0..200 {
            let added = format!("src/s{:02}/new/{id}-{n}.ts", n % 20);
            batch
                .put(
                    &OverlayRow {
                        path: added.clone().into_bytes(),
                        base_digest: None,
                        digest: Some(format!("sha256:{added}")),
                        status: OverlayStatus::Added,
                        size: Some(1),
                        language: Some("typescript".into()),
                        observed_at: 2_000,
                        extracted_at: Some(2_000),
                        stale: false,
                    },
                    &[edge(1)],
                )
                .unwrap();
        }
        batch.commit().unwrap();
    }
    let names: serde_json::Map<String, serde_json::Value> = (0..20)
        .map(|k| (format!("o{k:02}"), json!(format!("System {k}"))))
        .collect();
    std::fs::write(
        project.join("owners.json"),
        json!({"publication_id": "sha256:p", "names": names}).to_string(),
    )
    .unwrap();
    db
}

#[test]
#[ignore]
fn bench_facts_on_ten_tasks_of_five_thousand_files() {
    // AC1's bars, release build: `cargo test --release -- --ignored bench_facts --nocapture`.
    let dir = tempfile::tempdir().unwrap();
    let _writer = large(dir.path());
    let p95 = |mut runs: Vec<std::time::Duration>| {
        runs.sort();
        runs[runs.len() * 95 / 100 - 1]
    };
    let time = |what: &dyn Fn(&Facts)| {
        (0..20)
            .map(|_| {
                let started = std::time::Instant::now();
                what(&Facts::open(dir.path(), "p", "me").unwrap());
                started.elapsed()
            })
            .collect::<Vec<_>>()
    };
    let others = p95(time(&|f| assert_eq!(f.others().unwrap().tasks.len(), 8)));
    let file = p95(time(&|f| {
        assert!(!f.file("src/s01/f00001.ts").unwrap().changed_by.is_empty())
    }));
    let shared = p95(time(&|f| assert!(!f.shared().unwrap().with.is_empty())));
    let find = p95(time(&|f| {
        assert!(!f.find("f0000", 10).unwrap().files.is_empty())
    }));
    let near = p95(time(&|f| {
        f.file("src/s00/f00000.ts").unwrap();
    }));
    eprintln!("p95 of 20 (open included): others {others:?}, file {file:?}, shared {shared:?}, find {find:?}, near {near:?}");
    assert!(
        others.as_millis() <= 20 && file.as_millis() <= 20 && shared.as_millis() <= 20,
        "the 20 ms bars"
    );
    assert!(
        find.as_millis() <= 50 && near.as_millis() <= 300,
        "find 50 ms, near 300 ms"
    );
}

#[test]
fn forecast_json_reads_back_and_stays_under_its_bound() {
    use crate::coordination::forecast::{
        file_json, from_file_json, Outcome, ProjectForecast, FILE_BYTES,
    };
    let mut forecast = ProjectForecast {
        revision: 4,
        serial: 2,
        computed_at: 1_000,
        target: Some(("refs/heads/main".into(), "abc".into())),
        ..Default::default()
    };
    forecast.pairs.insert(
        ("a".into(), "b".into()),
        Outcome::Conflicts {
            count: 1,
            paths: vec![(b"shared.py".to_vec(), vec!["contents".into()])],
            truncated: false,
        },
    );
    forecast
        .pairs
        .insert(("a".into(), "c".into()), Outcome::Clean);
    forecast
        .targets
        .insert("a".into(), Outcome::Unavailable("merge_driver".into()));
    let value = file_json(&forecast);
    assert_eq!(value["truncated"], json!(false));
    let back = from_file_json(&value).unwrap();
    assert_eq!(
        (back.revision, back.serial, back.computed_at, &back.target),
        (4, 2, 1_000, &forecast.target)
    );
    assert_eq!(back.pairs, forecast.pairs);
    assert_eq!(back.targets, forecast.targets);
    // Many pairs with long paths: paths go first, then pairs, under 64 KiB.
    for n in 0..2_000 {
        forecast.pairs.insert(
            (
                format!("task-{n:05}-with-a-long-identity"),
                format!("other-{n:05}-with-a-long-identity"),
            ),
            Outcome::Conflicts {
                count: 16,
                paths: (0..16)
                    .map(|k| {
                        (
                            format!("src/a/long/path/{n}/{k}.py").into_bytes(),
                            vec!["contents".into()],
                        )
                    })
                    .collect(),
                truncated: false,
            },
        );
    }
    let value = file_json(&forecast);
    assert_eq!(value["truncated"], json!(true));
    assert!(serde_json::to_vec(&value).unwrap().len() <= FILE_BYTES);
    assert!(value["pairs"]
        .as_array()
        .unwrap()
        .iter()
        .all(|p| p.get("paths").is_none()));
    assert!(from_file_json(&value).is_some());
    assert!(from_file_json(&json!({"serial": 1})).is_none());
}

/// A small project: live tasks `me`, `a` and `b` in the database, a code
/// graph whose base holds `base` (path, owner, imports) and overlays
/// (session, path, status, imports). Returns the writer and the store.
fn small(
    data: &Path,
    base: &[(&str, &str, &[&str])],
    overlays: &[(&str, &str, crate::codegraph::store::OverlayStatus, &[&str])],
) -> (Database, crate::codegraph::store::Store) {
    use crate::codegraph::store::{
        BaseMeta, Confidence, Edge, EdgeKind, FileRow, FileStatus, SessionRow, Status, Store,
        Target,
    };
    let db = Database::open(&data.join("atlas.sqlite3")).unwrap();
    db.0.execute(
        "INSERT INTO projects VALUES('p','p','/fixture/p','/fixture/p/.git')",
        [],
    )
    .unwrap();
    for (n, id) in ["me", "a", "b"].iter().enumerate() {
        let mut record = session(
            id,
            "p",
            "Codex",
            "preparing",
            n as i64,
            &format!("Task {id}"),
        );
        db.save_session(&record).unwrap();
        record.state = "running".into();
        db.save_session(&record).unwrap();
    }
    let project = crate::architecture::jobs::project_directory(data, "p");
    std::fs::create_dir_all(&project).unwrap();
    let edges = |targets: &[&str]| -> Vec<Edge> {
        targets
            .iter()
            .map(|t| Edge {
                target: Target::Path(t.as_bytes().to_vec()),
                kind: EdgeKind::Imports,
                count: 1,
                confidence: Confidence::Exact,
                resolver: "test".into(),
                reason: None,
                line: Some(1),
            })
            .collect()
    };
    let mut store: Store = Store::open(&project).unwrap().store;
    store
        .begin_base(
            &BaseMeta {
                extractor: "test".into(),
                generation: 1,
                head: String::new(),
                index_sha256: String::new(),
                publication_id: "sha256:p".into(),
            },
            "sha256:listing",
        )
        .unwrap();
    let mut sorted = base.to_vec();
    sorted.sort_by_key(|f| f.0);
    let mut batch = store.base_batch().unwrap();
    for (path, owner, imports) in sorted {
        batch
            .put_file(
                &FileRow {
                    path: path.as_bytes().to_vec(),
                    owner: Some(owner.to_string()),
                    language: Some("typescript".into()),
                    size: 1,
                    lines: Some(1),
                    digest: format!("sha256:{path}"),
                    flags: 0,
                    status: FileStatus::Extracted,
                    stamp: None,
                },
                &edges(imports),
            )
            .unwrap();
    }
    batch.commit().unwrap();
    store.finish_base(Status::Complete, &[]).unwrap();
    for id in ["me", "a", "b"] {
        store
            .put_session(&SessionRow {
                session: id.into(),
                worktree: format!("/w/{id}").into_bytes(),
                head: None,
                merge_base: None,
                live: true,
                listed_at: Some(1_000),
                tracking_limited: false,
            })
            .unwrap();
    }
    put(&mut store, overlays);
    (db, store)
}

/// Writes overlay rows into a test store.
fn put(
    store: &mut crate::codegraph::store::Store,
    rows: &[(&str, &str, crate::codegraph::store::OverlayStatus, &[&str])],
) {
    use crate::codegraph::store::{Confidence, Edge, EdgeKind, OverlayRow, OverlayStatus, Target};
    for (session, path, status, imports) in rows {
        let edges: Vec<Edge> = imports
            .iter()
            .map(|t| Edge {
                target: Target::Path(t.as_bytes().to_vec()),
                kind: EdgeKind::Imports,
                count: 1,
                confidence: Confidence::Exact,
                resolver: "test".into(),
                reason: None,
                line: Some(1),
            })
            .collect();
        let mut batch = store.overlay_batch(session).unwrap();
        batch
            .put(
                &OverlayRow {
                    path: path.as_bytes().to_vec(),
                    base_digest: (*status != OverlayStatus::Added)
                        .then(|| format!("sha256:{path}")),
                    digest: (*status != OverlayStatus::Deleted)
                        .then(|| format!("sha256:{session}{path}")),
                    status: *status,
                    size: Some(1),
                    language: Some("typescript".into()),
                    observed_at: 2_000,
                    extracted_at: Some(2_000),
                    stale: false,
                },
                if *status == OverlayStatus::Deleted {
                    &[]
                } else {
                    &edges
                },
            )
            .unwrap();
        batch.commit().unwrap();
    }
}

#[test]
fn since_names_each_newly_shared_path_with_each_task() {
    // AC1 review: the 17th shared path, and a second task on a told path.
    use crate::codegraph::store::OverlayStatus::Modified;
    let dir = tempfile::tempdir().unwrap();
    let names: Vec<String> = (1..=17).map(|n| format!("src/a{n:02}.ts")).collect();
    let base: Vec<(&str, &str, &[&str])> =
        names.iter().map(|n| (n.as_str(), "o", &[][..])).collect();
    let mut rows = Vec::new();
    for name in &names[..16] {
        rows.push(("me", name.as_str(), Modified, &[][..]));
        rows.push(("a", name.as_str(), Modified, &[][..]));
    }
    let (_db, mut store) = small(dir.path(), &base, &rows);
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let told = facts.since(&Known::default()).unwrap().known;
    assert_eq!(told.shared["a"].len(), 16);
    assert!(facts.since(&told).unwrap().is_empty());
    // A and this task both change a 17th path (past the first 16 in order is
    // what the pair's `top` would cut), and B changes a path already told.
    put(
        &mut store,
        &[
            ("me", "src/a17.ts", Modified, &[]),
            ("a", "src/a17.ts", Modified, &[]),
            ("b", "src/a01.ts", Modified, &[]),
        ],
    );
    let delta = facts.since(&told).unwrap();
    let mut newly: Vec<(String, String)> = delta
        .shared
        .iter()
        .map(|s| (s.path.clone(), s.with.session.clone()))
        .collect();
    newly.sort();
    assert_eq!(
        newly,
        [
            ("src/a01.ts".into(), "b".into()),
            ("src/a17.ts".into(), "a".into())
        ]
    );
    // Told now: nothing repeats.
    assert!(facts.since(&delta.known).unwrap().shared.is_empty());
}

#[test]
fn near_names_an_import_another_task_deleted() {
    // AC1 review: CO2 counts a changed file "deleted or not".
    use crate::codegraph::store::OverlayStatus::{Deleted, Modified};
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store) = small(
        dir.path(),
        &[
            ("src/app.ts", "o", &["src/util.ts"]),
            ("src/util.ts", "o", &[]),
            ("src/use.ts", "o", &[]),
        ],
        &[
            ("a", "src/util.ts", Deleted, &[]),
            ("b", "src/use.ts", Modified, &["src/app.ts"]),
        ],
    );
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let near: Vec<(String, String, String, &str)> = facts
        .file("src/app.ts")
        .unwrap()
        .near
        .into_iter()
        .map(|n| (n.path, n.by.session, n.status, n.direction))
        .collect();
    assert_eq!(
        near,
        [
            (
                "src/util.ts".into(),
                "a".into(),
                "deleted".into(),
                "imports"
            ),
            (
                "src/use.ts".into(),
                "b".into(),
                "modified".into(),
                "imported_by"
            ),
        ]
    );
}

#[test]
fn others_group_added_files_by_their_folder_as_the_footprint_does() {
    // AC1 review: a task that added files is grouped without the footprint,
    // and the same as the footprint.
    use crate::codegraph::store::OverlayStatus::{Added, Deleted, Modified};
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store) = small(
        dir.path(),
        &[
            ("src/x/a.ts", "ox", &[]),
            ("src/x/b.ts", "ox", &[]),
            ("src/y/c.ts", "oy", &[]),
            ("top.ts", "oz", &[]),
        ],
        &[
            ("a", "src/x/a.ts", Modified, &[]),
            ("a", "src/x/new.ts", Added, &[]),
            ("a", "src/x/deep/er/new.ts", Added, &[]),
            ("a", "src/y/c.ts", Deleted, &[]),
            ("a", "src/other/new.ts", Added, &[]),
            ("a", "brand/new.ts", Added, &[]),
        ],
    );
    let project = crate::architecture::jobs::project_directory(dir.path(), "p");
    let store = crate::codegraph::facts::open(&project, std::time::Duration::from_secs(1))
        .unwrap()
        .unwrap();
    let grouped =
        crate::codegraph::facts::systems(&store, "a", 50, &mut Default::default()).unwrap();
    let known: std::collections::BTreeSet<String> = ["me", "a", "b"].map(String::from).into();
    let footprint = crate::codegraph::query::footprint(&project, "a", &known, None).unwrap();
    let expected: Vec<(Option<String>, usize)> = footprint["systems"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| {
            let files = ["added", "modified", "deleted"]
                .iter()
                .map(|k| s[*k].as_u64().unwrap() as usize)
                .sum();
            (s["owner"].as_str().map(str::to_owned), files)
        })
        .collect();
    assert_eq!(grouped, expected);
    assert_eq!(grouped[0], (Some("ox".into()), 3));
}
