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

/// A data folder: project p with this task (`me`), a live Claude task,
/// an ended Codex task, an archived task;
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
    assert_eq!(live.task.name, "“Rename the parser”");
    assert_eq!((live.state, live.live), ("working", true));
    let ended = &others.tasks[1];
    // A long first line is cut to 60 characters, inside its quotes.
    assert_eq!(ended.task.name.chars().count(), 62);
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
fn a_task_of_another_project_is_refused_and_a_task_goes_by_one_name() {
    let dir = tempfile::tempdir().unwrap();
    let writer = fixture(dir.path());
    assert!(Facts::open(dir.path(), "p", "elsewhere").is_err());
    assert!(Facts::open(dir.path(), "p", "missing").is_err());
    // The app's identities file is never read for names: an unreadable one changes nothing.
    std::fs::write(dir.path().join("agent-identities-v1.json"), "{not json").unwrap();
    let name = || {
        let facts = Facts::open(dir.path(), "p", "me").unwrap();
        facts.others().unwrap().tasks[0].task.name.clone()
    };
    // Its instructions' first line, then the title its agent gave the
    // conversation, then the user's own name for it.
    assert_eq!(name(), "“Rename the parser”");
    let mut live = writer.session("live").unwrap();
    live.agent_title = Some("Parser rename".into());
    writer.save_session(&live).unwrap();
    assert_eq!(name(), "“Parser rename”");
    live.user_title = Some("Mine to watch".into());
    writer.save_session(&live).unwrap();
    assert_eq!(name(), "“Mine to watch”");
    // Without any of them it is told by its provider and start.
    live.user_title = None;
    live.agent_title = None;
    live.title = String::new();
    writer.save_session(&live).unwrap();
    assert!(name().starts_with("the Claude Code task started at "));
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

// AC2: what the hooks tell.

use super::facts::{
    FileCounts, Forecast, LastTouch, OtherTask, Others, Shared, SharedPaths, SharedWith, System,
    TaskRef,
};
use super::hooks::{self, Context, Moment};
use super::text;

/// A task by its one name, quoted as the facts give it (the second argument is
/// what it was called when agents had numbers; unused).
fn task(session: &str, _was: &str, provider: &str, title: &str) -> TaskRef {
    TaskRef {
        session: session.into(),
        name: format!("“{title}”"),
        provider: provider.into(),
    }
}

fn other(t: TaskRef, files: usize, system: &str, live: bool, edit_at: Option<i64>) -> OtherTask {
    OtherTask {
        task: t,
        state: if live { "working" } else { "ended" },
        files: FileCounts {
            added: 0,
            modified: files,
            deleted: 0,
        },
        systems: if system.is_empty() {
            vec![]
        } else {
            vec![System {
                name: system.into(),
                files,
            }]
        },
        last_touch: edit_at.map(|at| LastTouch {
            path: "src/a.ts".into(),
            kind: "edit".into(),
            at,
        }),
        live,
    }
}

fn no_shared() -> Shared {
    Shared {
        with: vec![],
        target: Forecast {
            result: "pending".into(),
            count: None,
            paths: vec![],
            reason: None,
        },
        merge_order: None,
        as_of: 0,
        behind: None,
    }
}

#[test]
fn the_brief_names_the_live_tasks_what_is_shared_and_how_to_ask() {
    let now = 10_000_000;
    let alone = Others {
        tasks: vec![other(
            task("x", "Agent 2", "Codex", "Old"),
            3,
            "Core",
            false,
            None,
        )],
        total: 1,
        as_of: now,
        behind: None,
    };
    assert_eq!(text::brief(&alone, &no_shared(), true, now), None);
    let one = Others {
        tasks: vec![other(
            task("a", "Agent 2", "Codex", "Rename the parser"),
            3,
            "Runtime",
            true,
            Some(now - 240_000),
        )],
        total: 1,
        as_of: now,
        behind: None,
    };
    assert_eq!(
        text::brief(&one, &no_shared(), false, now).unwrap(),
        "Noon: 1 other task runs on this project. “Rename the parser” (Codex): 3 files in Runtime (last edit 4 min ago)."
    );
    let mut shared = no_shared();
    shared.with.push(SharedWith {
        task: task("a", "Agent 2", "Codex", "Rename the parser"),
        paths: SharedPaths {
            count: 3,
            top: vec!["src/a.ts".into(), "src/b.ts".into(), "src/c.ts".into()],
        },
        delete_modify: 0,
        forecast: Forecast {
            result: "conflicts".into(),
            count: Some(1),
            paths: vec![],
            reason: None,
        },
    });
    let three = Others {
        tasks: vec![
            other(
                task("a", "Agent 2", "Codex", "Rename the parser"),
                3,
                "Runtime",
                true,
                None,
            ),
            other(
                task("b", "Reviewer", "Claude Code", "Review the map"),
                0,
                "",
                true,
                None,
            ),
            other(
                task("c", "Agent 4", "Codex", "Fix tests"),
                1,
                "",
                true,
                None,
            ),
            other(task("d", "Agent 5", "Codex", "More"), 1, "Core", true, None),
        ],
        total: 4,
        as_of: now,
        behind: Some(super::facts::REBUILDING.into()),
    };
    let brief = text::brief(&three, &shared, true, now).unwrap();
    assert_eq!(
        brief,
        "Noon: 4 other tasks run on this project (Noon's index is being rebuilt). \
         “Rename the parser” (Codex): 3 files in Runtime. \
         “Review the map” (Claude Code): no changes listed yet, still working. \
         “Fix tests” (Codex): 1 file. \
         You share 3 files with “Rename the parser”: src/a.ts, src/b.ts (forecast: conflicts). \
         Ask noon_status, noon_file or noon_find before editing files others changed."
    );
    assert!(brief.chars().count() <= text::BRIEF_CHARS);
    // Long titles are cut at 60 characters by the facts; a brief never passes 600.
    let many = Others {
        tasks: (0..3)
            .map(|n| {
                other(
                    task(
                        &format!("t{n}"),
                        &"N".repeat(60),
                        "Claude Code",
                        &"T".repeat(60),
                    ),
                    9,
                    &"S".repeat(60),
                    true,
                    Some(now),
                )
            })
            .collect(),
        total: 3,
        as_of: now,
        behind: None,
    };
    assert!(
        text::brief(&many, &no_shared(), true, now)
            .unwrap()
            .chars()
            .count()
            <= text::BRIEF_CHARS
    );
}

#[test]
fn a_delta_says_each_change_and_nothing_when_nothing_changed() {
    use super::facts::{Delta, Known, NewlyShared};
    let empty = Delta {
        started: vec![],
        ended: vec![],
        shared: vec![],
        conflicts: vec![],
        known: Known::default(),
        as_of: 0,
        behind: None,
    };
    assert_eq!(text::delta(&empty), None);
    let delta = Delta {
        started: vec![task("b", "Agent 3", "Claude Code", "Add the cache")],
        ended: vec![task("c", "Agent 4", "Codex", "x")],
        shared: vec![NewlyShared {
            path: "src/cache.rs".into(),
            with: task("b", "Agent 3", "Claude Code", "Add the cache"),
        }],
        conflicts: vec![task("a", "Agent 2", "Codex", "y")],
        known: Known::default(),
        as_of: 0,
        behind: None,
    };
    assert_eq!(
        text::delta(&delta).unwrap(),
        "Noon: “Add the cache” (Claude Code) started. Noon: “x” ended. \
         Noon: you now share src/cache.rs with “Add the cache”. Noon: the merge forecast with “y” turned to conflicts."
    );
}

#[test]
fn a_note_names_who_changed_the_file_and_when() {
    let now = 10_000_000;
    let a = text::Touch {
        task: task("a", "Agent 2", "Codex", "Rename the parser"),
        verb: "modified".into(),
        at: now - 120_000,
    };
    assert_eq!(
        text::note(std::slice::from_ref(&a), false, false, now, None).unwrap(),
        "Noon: “Rename the parser” (Codex) modified this file 2 min ago."
    );
    assert_eq!(
        text::note(std::slice::from_ref(&a), true, true, now, None).unwrap(),
        "Noon: “Rename the parser” (Codex) modified this file 2 min ago; a merge is predicted to conflict in it. noon_file has the details."
    );
    let b = text::Touch {
        task: task("b", "Agent 3", "Claude Code", "z"),
        verb: "last touched".into(),
        at: now - 2_000,
    };
    assert_eq!(
        text::note(&[a.clone(), b], false, false, now, None).unwrap(),
        "Noon: “Rename the parser” and “z” changed this file, the latest just now."
    );
    let long = text::Touch {
        task: task("a", &"N".repeat(100), "Codex", &"T".repeat(60)),
        verb: "added".into(),
        at: now,
    };
    let note = text::note(
        &[long],
        true,
        true,
        now,
        Some("some changes aren't indexed yet"),
    )
    .unwrap();
    assert!(note.chars().count() <= text::NOTE_CHARS, "{note}");
    assert_eq!(text::ago(now, now - 7_200_000), "2 h ago");
    assert_eq!(text::note(&[], false, false, now, None), None);
}

#[test]
fn hook_moments_come_from_each_agent_s_payload() {
    let dir = tempfile::tempdir().unwrap();
    let workspace = dir.path().join("w");
    std::fs::create_dir_all(workspace.join("src")).unwrap();
    std::fs::write(workspace.join("src/a.ts"), "").unwrap();
    let w = workspace.canonicalize().unwrap();
    let claude = |event: &str, tool: &str, input: serde_json::Value| {
        hooks::claude_moment(
            &json!({"hook_event_name": event, "tool_name": tool, "tool_input": input, "cwd": w}),
            &workspace,
        )
    };
    assert_eq!(claude("SessionStart", "", json!({})), Some(Moment::Start));
    assert_eq!(
        claude("UserPromptSubmit", "", json!({})),
        Some(Moment::Prompt)
    );
    assert_eq!(
        claude(
            "PostToolUse",
            "Read",
            json!({"file_path": w.join("src/a.ts")})
        ),
        Some(Moment::Read(vec!["src/a.ts".into()]))
    );
    // A file about to be written need not exist; one outside the workspace is ignored.
    assert_eq!(
        claude(
            "PreToolUse",
            "Write",
            json!({"file_path": w.join("src/new/b.ts")})
        ),
        Some(Moment::Edit(vec!["src/new/b.ts".into()]))
    );
    assert_eq!(
        claude("PreToolUse", "Edit", json!({"file_path": "/etc/hosts"})),
        Some(Moment::Edit(vec![]))
    );
    assert_eq!(
        claude(
            "PreToolUse",
            "Edit",
            json!({"file_path": w.join("../w/../x/a.ts")})
        ),
        Some(Moment::Edit(vec![]))
    );
    assert_eq!(claude("PreToolUse", "Bash", json!({"command": "ls"})), None);
    // AF1: shell edits are edits; files outside the workspace aren't named.
    assert_eq!(
        claude(
            "PreToolUse",
            "Bash",
            json!({"command": "sed -i '' 's/a/b/' src/a.ts && cat > notes.md <<'EOF'\nx > y\nEOF\necho x > /etc/x"})
        ),
        Some(Moment::Edit(vec!["src/a.ts".into(), "notes.md".into()]))
    );
    assert_eq!(
        claude(
            "PreToolUse",
            "Bash",
            json!({"command": "echo x > ../outside.txt"})
        ),
        None
    );
    // Codex: the recorded payload of a patch through the shell (Codex 0.166,
    // `scripts` capture, paths made the fixture's), with its cwd made this workspace.
    let mut fixture: serde_json::Value =
        serde_json::from_str(include_str!("fixtures/codex_apply_patch_pre_tool_use.json")).unwrap();
    assert_eq!(
        hooks::patch_paths(&fixture["tool_input"]),
        ["README.md", "docs/new.md"]
    );
    fixture["cwd"] = json!(w);
    assert_eq!(
        hooks::codex_moment(&fixture, &workspace),
        Some(Moment::Edit(vec!["README.md".into(), "docs/new.md".into()]))
    );
    // Codex's own apply_patch tool, its input the patch.
    let tool = json!({"hook_event_name": "PreToolUse", "tool_name": "apply_patch", "cwd": w,
        "tool_input": {"input": "*** Begin Patch\n*** Update File: src/a.ts\n*** Move to: src/b.ts\n*** Delete File: ../outside.ts\n*** End Patch"}});
    assert_eq!(
        hooks::codex_moment(&tool, &workspace),
        Some(Moment::Edit(vec!["src/a.ts".into(), "src/b.ts".into()]))
    );
    assert_eq!(
        hooks::codex_moment(
            &json!({"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": "ls"}}),
            &workspace
        ),
        None
    );
    assert_eq!(
        hooks::codex_moment(
            &json!({"hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": w,
                "tool_input": {"command": "perl -pi -e 's/a/b/' src/a.ts"}}),
            &workspace
        ),
        Some(Moment::Edit(vec!["src/a.ts".into()]))
    );
    assert_eq!(
        hooks::codex_moment(&json!({"hook_event_name": "SessionStart"}), &workspace),
        Some(Moment::Start)
    );
}

#[test]
fn notes_off_or_an_older_runtime_s_task_says_nothing() {
    let folder = Path::new("/fixture");
    let vars = |notes: &'static str| {
        move |name: &str| match name {
            "ATLAS_AGENT_NOTES" => Some(notes.to_owned()),
            "ATLAS_DATA_DIR" => Some("/data".into()),
            "ATLAS_PROJECT_ID" => Some("p".into()),
            _ => None,
        }
    };
    assert!(Context::from_vars("s", folder, vars("1")).is_some());
    assert!(Context::from_vars("s", folder, vars("0")).is_none());
    assert!(Context::from_vars("s", folder, |_| None).is_none());
    assert!(!Context::from_vars("s", folder, vars("1")).unwrap().tools);
}

/// `hooks::answer`, keeping what a reply told as its hook does once printed.
pub(super) fn told_answer(
    event: &str,
    moment: Moment,
    context: &Context,
    started: std::time::Instant,
    now: i64,
) -> anyhow::Result<Option<hooks::Reply>> {
    let reply = hooks::answer(event, moment, context, started, now)?;
    if let Some(reply) = &reply {
        hooks::remember(context, reply);
    }
    Ok(reply)
}

/// A project where task `a` modified `src/a.ts` and `me` is the hook's task.
pub(super) fn noted(dir: &Path) -> (Database, crate::codegraph::store::Store, Context) {
    use crate::codegraph::store::OverlayStatus::Modified;
    let (db, store) = small(
        dir,
        &[("src/a.ts", "o", &[]), ("src/b.ts", "o", &[])],
        &[("a", "src/a.ts", Modified, &[])],
    );
    std::fs::write(
        dir.join("agent-identities-v1.json"),
        json!({"schemaVersion": 1, "agents": [{"sessionID": "a", "slot": 2}, {"sessionID": "b", "slot": 3}]}).to_string(),
    )
    .unwrap();
    let folder = dir.join("hooks");
    std::fs::create_dir(&folder).unwrap();
    let context = Context {
        data: dir.to_path_buf(),
        project: "p".into(),
        session: "me".into(),
        folder,
        tools: false,
    };
    (db, store, context)
}

#[test]
fn a_note_repeats_after_ten_minutes_or_when_its_fact_changes() {
    use crate::codegraph::store::OverlayStatus::Modified;
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, context) = noted(dir.path());
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let read = |at: i64| {
        told_answer(
            "PostToolUse",
            Moment::Read(vec!["src/a.ts".into(), "src/b.ts".into()]),
            &context,
            std::time::Instant::now(),
            at,
        )
        .unwrap()
    };
    let first = read(now).unwrap();
    assert_eq!(first.advice.len(), 1);
    assert_eq!(first.advice[0].kind, "note");
    assert_eq!(first.advice[0].path.as_deref(), Some("src/a.ts"));
    assert!(
        first.advice[0]
            .text
            .starts_with("Noon: “Task a” (Codex) modified this file "),
        "{}",
        first.advice[0].text
    );
    let output: serde_json::Value = serde_json::from_str(&first.output).unwrap();
    assert_eq!(
        output,
        json!({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": first.advice[0].text}})
    );
    assert!(!first.output.contains('\n'));
    // Within ten minutes, the same fact: nothing.
    assert!(read(now + 60_000).is_none());
    // The fact changes (B changes it too): at once.
    put(&mut store, &[("b", "src/a.ts", Modified, &[])]);
    let changed = read(now + 120_000).unwrap();
    assert!(
        changed.advice[0]
            .text
            .starts_with("Noon: “Task a” and “Task b” changed this file"),
        "{}",
        changed.advice[0].text
    );
    assert!(read(now + 180_000).is_none());
    // Ten minutes later: again; and notes older than an hour are forgotten.
    assert!(read(now + 120_000 + hooks::REPEAT_MS).is_some());
    let mut told = hooks::read_told(&context.folder);
    assert_eq!(told.notes.len(), 1);
    hooks::write_told(
        &context.folder,
        &mut told,
        now + 120_000 + hooks::REPEAT_MS + hooks::FORGET_MS,
    );
    assert!(hooks::read_told(&context.folder).notes.is_empty());
    // A corrupt told.json is replaced.
    std::fs::write(context.folder.join(hooks::TOLD), "{nope").unwrap();
    assert!(read(now).is_some());
    assert!(hooks::read_told(&context.folder)
        .notes
        .contains_key("src/a.ts"));
}

/// AF1: an edit in the activity journal that the change list doesn't show
/// yet gets a note and is in `noon_file`; one past `RECENT_EDIT_MS` doesn't.
#[test]
fn a_journal_edit_the_change_list_lacks_gets_a_note() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = noted(dir.path());
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let journal = |session: &str, path: &str, at: i64| {
        let data = json!({"session_id": session, "project_id": "p", "at": at,
            "source": "workspace_watch", "kind": "edit", "value": "modified",
            "file_id": crate::agents::facts::encode_path(path)})
        .to_string();
        db.0.execute(
            "INSERT INTO activity(session_id,data,bytes) VALUES(?1,?2,?3)",
            rusqlite::params![session, data, data.len() as i64],
        )
        .unwrap();
    };
    journal("b", "src/b.ts", now - 2_000);
    journal(
        "a",
        "src/b.ts",
        now - crate::agents::facts::RECENT_EDIT_MS - 5_000,
    );
    let reply = told_answer(
        "PreToolUse",
        Moment::Edit(vec!["src/b.ts".into()]),
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap()
    .unwrap();
    assert_eq!(reply.advice.len(), 1);
    assert!(
        reply.advice[0]
            .text
            .starts_with("Noon: “Task b” (Codex) edited this file "),
        "{}",
        reply.advice[0].text
    );
    let facts = crate::agents::facts::Facts::open(dir.path(), "p", "me").unwrap();
    let file = facts.file("src/b.ts").unwrap();
    assert_eq!(file.edited_by.len(), 1, "{:?}", file.edited_by);
    let said = text::file(&file, now);
    assert!(
        said.starts_with("“Task b” (Codex) edited src/b.ts ")
            && said.contains("its change list hasn't caught up yet"),
        "{said}"
    );
    // Listed in the change list: said once, as the change.
    let listed = facts.file("src/a.ts").unwrap();
    assert!(listed.edited_by.is_empty());
}

/// AF1: two hooks that read `told.json` together and write in turn keep
/// both notes, and an older `known` doesn't replace a newer one.
#[test]
fn parallel_hooks_merge_what_they_told() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path();
    let mut first = hooks::read_told(folder);
    let mut second = hooks::read_told(folder);
    first.notes.insert(
        "a.ts".into(),
        hooks::Noted {
            at: 100,
            fact: "x".into(),
        },
    );
    second.notes.insert(
        "b.ts".into(),
        hooks::Noted {
            at: 110,
            fact: "y".into(),
        },
    );
    second.known_at = 200;
    second.brief_at = Some(200);
    hooks::write_told(folder, &mut second, 300);
    first.known_at = 150;
    hooks::write_told(folder, &mut first, 300);
    let told = hooks::read_told(folder);
    assert_eq!(
        told.notes.keys().map(String::as_str).collect::<Vec<_>>(),
        ["a.ts", "b.ts"]
    );
    assert_eq!((told.known_at, told.brief_at), (200, Some(200)));
}

#[test]
fn the_brief_and_delta_follow_told_json() {
    use crate::codegraph::store::OverlayStatus::Modified;
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, context) = noted(dir.path());
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let brief = told_answer(
        "SessionStart",
        Moment::Start,
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap()
    .unwrap();
    assert_eq!(brief.advice[0].kind, "brief");
    assert!(
        brief.advice[0]
            .text
            .starts_with("Noon: 2 other tasks run on this project."),
        "{}",
        brief.advice[0].text
    );
    // Nothing changed: a prompt says nothing.
    assert!(told_answer(
        "UserPromptSubmit",
        Moment::Prompt,
        &context,
        std::time::Instant::now(),
        now
    )
    .unwrap()
    .is_none());
    // This task and B now share a file: the next prompt says so, once.
    put(
        &mut store,
        &[
            ("me", "src/b.ts", Modified, &[]),
            ("b", "src/b.ts", Modified, &[]),
        ],
    );
    let delta = told_answer(
        "UserPromptSubmit",
        Moment::Prompt,
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap()
    .unwrap();
    assert_eq!(
        delta.advice[0].text,
        "Noon: you now share src/b.ts with “Task b”."
    );
    assert!(told_answer(
        "UserPromptSubmit",
        Moment::Prompt,
        &context,
        std::time::Instant::now(),
        now
    )
    .unwrap()
    .is_none());
}

#[test]
fn a_hook_past_its_deadline_or_failing_says_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store, context) = noted(dir.path());
    let late = std::time::Instant::now() - hooks::DEADLINE - std::time::Duration::from_millis(1);
    // AC2 review: a late answer keeps nothing, so the next hook tells it.
    assert!(hooks::answer("SessionStart", Moment::Start, &context, late, 0).is_err());
    assert!(!context.folder.join(hooks::TOLD).exists());
    assert!(told_answer(
        "PostToolUse",
        Moment::Read(vec!["src/a.ts".into()]),
        &context,
        late,
        0
    )
    .is_err());
    // A data folder that isn't one: no reply, no panic.
    let missing = Context {
        data: dir.path().join("missing"),
        ..context.clone()
    };
    assert!(hooks::reply("SessionStart", Moment::Start, &missing).is_none());
    // The real thing within its deadline.
    assert!(hooks::reply(
        "PostToolUse",
        Moment::Read(vec!["src/a.ts".into()]),
        &context
    )
    .is_some());
}

#[test]
#[ignore]
fn bench_hooks_on_ten_tasks_of_five_thousand_files() {
    // AC2's bar (a hook adds at most 30 ms at p95), release build:
    // `cargo test --release -- --ignored bench_hooks --nocapture`.
    let dir = tempfile::tempdir().unwrap();
    let _writer = large(dir.path());
    let folder = dir.path().join("hooks");
    std::fs::create_dir(&folder).unwrap();
    let context = Context {
        data: dir.path().to_path_buf(),
        project: "p".into(),
        session: "me".into(),
        folder,
        tools: true,
    };
    let p95 = |event: &str, moment: Moment| {
        let mut runs: Vec<std::time::Duration> = (0..40)
            .map(|n| {
                let now = 100_000_000 + n as i64 * hooks::REPEAT_MS; // every note is due again
                let started = std::time::Instant::now();
                let reply = told_answer(event, moment.clone(), &context, started, now).unwrap();
                let took = started.elapsed();
                assert!(
                    matches!(moment, Moment::Prompt) || reply.is_some(),
                    "{event} said nothing"
                );
                took
            })
            .collect();
        runs.sort();
        runs[runs.len() * 95 / 100 - 1]
    };
    let read = p95(
        "PostToolUse",
        Moment::Read(vec!["src/s01/f00001.ts".into()]),
    );
    let edit = p95(
        "PreToolUse",
        Moment::Edit(vec!["src/s02/f01502.ts".into(), "src/s03/f03003.ts".into()]),
    );
    let prompt = p95("UserPromptSubmit", Moment::Prompt);
    let start = p95("SessionStart", Moment::Start);
    eprintln!("hook p95 of 40 (facts opened each call): read {read:?}, edit {edit:?}, prompt {prompt:?}, start {start:?}");
    for (what, took) in [("read", read), ("edit", edit), ("prompt", prompt)] {
        assert!(
            took.as_secs_f64() * 1000.0 <= 30.0,
            "{what} {took:?} past 30 ms"
        );
    }
}

// AC3: the MCP server.

use super::{mcp, tools};

fn server(dir: &Path) -> mcp::Server {
    mcp::Server {
        data: dir.to_path_buf(),
        project: "p".into(),
        session: "me".into(),
        events: None,
        agent: mcp::Agent::Claude,
    }
}

fn call(server: &mcp::Server, name: &str, arguments: serde_json::Value) -> serde_json::Value {
    mcp::answer(server, &json!({"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": name, "arguments": arguments}}))
        .unwrap()["result"]
        .clone()
}

#[test]
fn the_tool_table_is_small_and_its_instructions_one_paragraph() {
    let listed = serde_json::to_string(&tools::list()).unwrap();
    assert!(listed.chars().count() <= 1_800, "{}", listed.len());
    assert!(tools::INSTRUCTIONS.chars().count() <= 300);
    assert!(!tools::INSTRUCTIONS.contains("\n\n"));
    let names: Vec<&str> = tools::TOOLS.iter().map(|t| t.name).collect();
    assert_eq!(names, ["noon_status", "noon_file", "noon_find"]);
    for tool in tools::list()["tools"].as_array().unwrap() {
        assert_eq!(tool["annotations"]["readOnlyHint"], true);
        assert_eq!(tool["inputSchema"]["additionalProperties"], false);
    }
}

#[test]
fn initialize_answers_a_known_version_and_falls_back_to_the_first() {
    let dir = tempfile::tempdir().unwrap();
    let s = server(dir.path());
    for (asked, answered) in [
        ("2025-06-18", "2025-06-18"),
        ("2025-11-25", "2025-11-25"),
        ("2030-01-01", "2025-06-18"),
        ("", "2025-06-18"),
    ] {
        let reply = mcp::answer(&s, &json!({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": asked}})).unwrap();
        assert_eq!(reply["result"]["protocolVersion"], answered);
        assert_eq!(reply["result"]["serverInfo"]["name"], "noon");
        assert_eq!(reply["result"]["capabilities"], json!({"tools": {}}));
    }
    assert!(mcp::answer(
        &s,
        &json!({"jsonrpc": "2.0", "method": "notifications/initialized"})
    )
    .is_none());
    assert_eq!(
        mcp::answer(&s, &json!({"jsonrpc": "2.0", "id": "x", "method": "ping"})).unwrap()["result"],
        json!({})
    );
    assert_eq!(
        mcp::answer(
            &s,
            &json!({"jsonrpc": "2.0", "id": 2, "method": "resources/list"})
        )
        .unwrap()["error"]["code"],
        -32601
    );
}

#[test]
fn the_server_skips_garbage_and_long_lines_and_ends_at_end_of_input() {
    let dir = tempfile::tempdir().unwrap();
    let s = server(dir.path());
    let mut input = Vec::new();
    input.extend_from_slice(b"not json\n");
    input.extend(std::iter::repeat_n(b'x', mcp::LINE_BYTES + 10));
    input.push(b'\n');
    input.extend_from_slice(b"[1,2]\n{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}\n");
    input.extend_from_slice(b"{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"ping\"}");
    let mut output = Vec::new();
    mcp::serve(&s, &input[..], &mut output).unwrap();
    let replies: Vec<serde_json::Value> = String::from_utf8(output)
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    assert_eq!(replies.len(), 2, "{replies:?}");
    assert_eq!(replies[0]["id"], 3);
    assert_eq!(replies[0]["result"], tools::list());
    assert_eq!(replies[1]["id"], 4);
}

#[test]
fn bad_arguments_show_the_tool_s_form() {
    let dir = tempfile::tempdir().unwrap();
    let s = server(dir.path());
    for (name, arguments) in [
        ("noon_file", json!({})),
        ("noon_file", json!({"path": "  "})),
        ("noon_find", json!({"query": "x", "limit": 0})),
        ("noon_find", json!({"query": "x", "limit": 51})),
        ("noon_find", json!({"limit": 3})),
        ("noon_status", json!({"detail": "everything"})),
        ("noon_status", json!({"other": 1})),
        ("noon_delete", json!({})),
    ] {
        let result = call(&s, name, arguments.clone());
        assert_eq!(result["isError"], true, "{name} {arguments}");
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(
            text.contains("takes") || text.contains("unknown tool"),
            "{text}"
        );
    }
    // A data folder that isn't one: busy, not an error the client can't read.
    let result = call(&s, "noon_status", json!({}));
    assert_eq!(
        (
            result["isError"].clone(),
            result["content"][0]["text"].clone()
        ),
        (json!(true), json!(mcp::BUSY))
    );
}

#[test]
fn each_tool_answers_from_the_facts_within_its_bounds() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store, _context) = noted(dir.path());
    let s = server(dir.path());
    let text = |result: serde_json::Value| {
        assert_eq!(result["isError"], false, "{result}");
        result["content"][0]["text"].as_str().unwrap().to_owned()
    };
    let file = text(call(&s, "noon_file", json!({"path": "./src/a.ts"})));
    assert!(
        file.starts_with("“Task a” (Codex) modified src/a.ts "),
        "{file}"
    );
    assert!(
        file.ends_with('.')
            && file.contains("\nAs of ")
            && file.chars().count() <= text::FILE_REPLY,
        "{file}"
    );
    let quiet = text(call(&s, "noon_file", json!({"path": "src/b.ts"})));
    assert!(
        quiet.starts_with("No other running task changed, touched or depends on src/b.ts yet. 2 other tasks are still running: “Task a” (working), “Task b” (working); this can change at any moment."),
        "{quiet}"
    );
    let status = text(call(&s, "noon_status", json!({})));
    assert!(status.starts_with("Your task: no changes; forecast into the branch: pending.\n2 other tasks run on this project."), "{status}");
    assert!(
        status.contains("- “Task a” (Codex) [working]: 1 modified in a system."),
        "{status}"
    );
    assert!(status.chars().count() <= text::STATUS_CONCISE);
    let full = text(call(&s, "noon_status", json!({"detail": "full"})));
    assert!(full.chars().count() <= text::STATUS_FULL);
    let found = text(call(&s, "noon_find", json!({"query": "A.TS", "limit": 5})));
    assert!(
        found.starts_with("src/a.ts: changed by “Task a”\n"),
        "{found}"
    );
    let nothing = text(call(&s, "noon_find", json!({"query": "zzz"})));
    assert!(nothing.starts_with("Nothing matches “zzz”."), "{nothing}");
}

#[test]
fn a_long_status_is_cut_and_says_how_to_ask_for_more() {
    let now = 10_000_000;
    let others = Others {
        tasks: (0..8)
            .map(|n| {
                other(
                    task(
                        &format!("t{n}"),
                        &format!("Agent {n}"),
                        "Codex",
                        &"T".repeat(60),
                    ),
                    9,
                    &"S".repeat(60),
                    true,
                    Some(now),
                )
            })
            .collect(),
        total: 30,
        as_of: now,
        behind: None,
    };
    let mut shared = no_shared();
    for n in 0..8 {
        shared.with.push(SharedWith {
            task: task(&format!("t{n}"), &format!("Agent {n}"), "Codex", "x"),
            paths: SharedPaths {
                count: 40,
                top: (0..16)
                    .map(|k| format!("src/a/rather/long/path/{n}/{k}.ts"))
                    .collect(),
            },
            delete_modify: 1,
            forecast: Forecast {
                result: "conflicts".into(),
                count: Some(2),
                paths: vec!["src/x.ts".into()],
                reason: None,
            },
        });
    }
    let own = super::facts::Own {
        files: FileCounts {
            added: 1,
            modified: 2,
            deleted: 0,
        },
        systems: vec![],
        as_of: now,
        behind: None,
    };
    let concise = text::status(&own, &others, &shared, false, now);
    assert!(
        concise.chars().count() <= text::STATUS_CONCISE,
        "{}",
        concise.len()
    );
    assert!(
        concise.contains("more; ask with detail: \"full\"."),
        "{concise}"
    );
    assert!(concise.ends_with("As of just now."));
    let full = text::status(&own, &others, &shared, true, now);
    assert!(full.chars().count() <= text::STATUS_FULL);
    assert!(full.chars().count() > concise.chars().count());
}

#[test]
#[ignore]
fn bench_noon_status_on_ten_tasks_of_five_thousand_files() {
    // AC3's bar (noon_status within 300 ms), release build.
    let dir = tempfile::tempdir().unwrap();
    let _writer = large(dir.path());
    let s = server(dir.path());
    let mut runs: Vec<std::time::Duration> = (0..20)
        .map(|_| {
            let started = std::time::Instant::now();
            assert_eq!(
                call(&s, "noon_status", json!({"detail": "full"}))["isError"],
                false
            );
            started.elapsed()
        })
        .collect();
    runs.sort();
    let p95 = runs[18];
    eprintln!("noon_status full p95 of 20: {p95:?}");
    assert!(p95.as_millis() <= 300);
}

#[test]
fn a_reply_is_kept_only_once_printed_and_its_packet_text_fits() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store, context) = noted(dir.path());
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    // Answered but not printed (the caller never remembers it): said again.
    let first = hooks::answer(
        "PostToolUse",
        Moment::Read(vec!["src/a.ts".into()]),
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap();
    assert!(first.is_some());
    assert!(!hooks::read_told(&context.folder)
        .notes
        .contains_key("src/a.ts"));
    let again = told_answer(
        "PostToolUse",
        Moment::Read(vec!["src/a.ts".into()]),
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap();
    assert!(again.is_some());
    assert!(hooks::read_told(&context.folder)
        .notes
        .contains_key("src/a.ts"));
    // 600 four-byte characters fit a packet, cut at a character.
    let wide = "𝄞".repeat(600);
    let cut = hooks::packet_text(&wide);
    assert!(
        cut.len() <= hooks::ADVICE_PACKET_BYTES
            && wide.starts_with(&cut)
            && cut.chars().all(|c| c == '𝄞')
    );
    assert_eq!(hooks::packet_text("short"), "short");
}

// AC4: the declaration.

#[test]
fn claude_gets_noon_s_server_pre_approved_on_start_and_resume_and_never_strict() {
    let dir = tempfile::tempdir().unwrap();
    let mut observer = crate::provider::ClaudeObserver::new("s1", dir.path(), false).unwrap();
    let plain = observer.args("prompt");
    assert!(
        !plain
            .iter()
            .any(|a| a == "--mcp-config" || a == "--allowedTools"),
        "{plain:?}"
    );
    observer.declare(Path::new("/data dir"), "p1").unwrap();
    for args in [observer.args("prompt"), observer.resume_args()] {
        let at = args
            .iter()
            .position(|a| a == "--mcp-config")
            .expect("declared");
        let config: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&args[at + 1]).unwrap()).unwrap();
        let server = &config["mcpServers"]["noon"];
        let server_args: Vec<&str> = server["args"]
            .as_array()
            .unwrap()
            .iter()
            .map(|a| a.as_str().unwrap())
            .collect();
        assert_eq!(
            &server_args[..7],
            [
                "mcp",
                "--data-dir",
                "/data dir",
                "--project",
                "p1",
                "--session",
                "s1"
            ]
        );
        assert_eq!(server_args[7], "--events");
        assert!(server_args[8].ends_with("events.sock"));
        assert_eq!(&server_args[9..], ["--agent", "claude"]);
        assert_eq!(
            args[at + 2..at + 4],
            ["--allowedTools".to_owned(), "mcp__noon__*".to_owned()]
        );
        assert!(!args.iter().any(|a| a == "--strict-mcp-config"));
    }
    // The prompt stays last, after `--`.
    let args = observer.args("prompt");
    assert_eq!(
        &args[args.len() - 2..],
        ["--".to_owned(), "prompt".to_owned()]
    );
}

#[test]
fn codex_gets_noon_s_server_approved_in_its_own_options() {
    let dir = tempfile::tempdir().unwrap();
    let mut observer = crate::codex::Observer::new("s1", dir.path()).unwrap();
    let plain = observer.hook_args().unwrap();
    assert!(
        !plain.iter().any(|a| a.starts_with("mcp_servers.")),
        "{plain:?}"
    );
    observer.declare(Path::new("/data dir"), "p1").unwrap();
    let args = observer.hook_args().unwrap();
    let declared: Vec<&str> = args
        .iter()
        .filter(|a| a.starts_with("mcp_servers.noon."))
        .map(String::as_str)
        .collect();
    assert_eq!(declared.len(), 5, "{args:?}");
    assert!(declared[0].starts_with("mcp_servers.noon.command=\""));
    let parsed: toml::Table =
        toml::from_str(&declared[1].replacen("mcp_servers.noon.args=", "args=", 1)).unwrap();
    let server_args: Vec<&str> = parsed["args"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| a.as_str().unwrap())
        .collect();
    assert_eq!(
        &server_args[..7],
        [
            "mcp",
            "--data-dir",
            "/data dir",
            "--project",
            "p1",
            "--session",
            "s1"
        ]
    );
    assert_eq!(server_args[7], "--events");
    assert!(server_args[8].ends_with("events.sock"));
    assert_eq!(&server_args[9..], ["--agent", "codex"]);
    assert!(declared.contains(&"mcp_servers.noon.default_tools_approval_mode=\"approve\""));
    // Noon's hooks are the same as without the server: no new trust prompt.
    let hooks = |a: &[String]| {
        a.iter()
            .filter(|a| a.starts_with("hooks."))
            .cloned()
            .collect::<Vec<_>>()
    };
    assert_eq!(hooks(&args), hooks(&plain));
}

#[test]
fn noon_file_takes_an_absolute_path_in_the_workspace_and_refuses_one_outside() {
    // AC3 review: an absolute path answered a false all-clear.
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, _context) = noted(dir.path());
    let workspace = dir.path().join("w-me");
    std::fs::create_dir_all(workspace.join("src")).unwrap();
    let mut me = db.session("me").unwrap();
    me.workspace = workspace.to_string_lossy().into_owned();
    db.0.execute(
        "UPDATE sessions SET data = ?1 WHERE id = 'me'",
        [serde_json::to_string(&me).unwrap()],
    )
    .unwrap();
    let s = server(dir.path());
    let text =
        |result: serde_json::Value| result["content"][0]["text"].as_str().unwrap().to_owned();
    let absolute = call(&s, "noon_file", json!({"path": workspace.join("src/a.ts")}));
    assert_eq!(absolute["isError"], false);
    assert!(text(absolute).starts_with("“Task a” (Codex) modified src/a.ts "));
    let outside = call(&s, "noon_file", json!({"path": "/etc/hosts"}));
    assert_eq!(outside["isError"], true);
    assert!(text(outside).contains("inside your workspace"));
    assert_eq!(
        call(&s, "noon_file", json!({"path": "../x/a.ts"}))["isError"],
        true
    );
}
