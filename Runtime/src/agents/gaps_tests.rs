//! MP4: a task whose changes couldn't be listed is named in every answer.

use super::facts::Facts;
use super::tests::{put, session, small};
use super::text;
use crate::codegraph::store::{OverlayStatus::Modified, SessionRow, Store};
use crate::coordination::forecast::{file_json, Outcome, ProjectForecast};
use std::path::Path;

fn row(id: &str, limited: bool, listed: Option<i64>) -> SessionRow {
    SessionRow {
        session: id.into(),
        worktree: format!("/w/{id}").into_bytes(),
        head: None,
        merge_base: None,
        live: true,
        listed_at: listed,
        tracking_limited: limited,
    }
}

/// The brief, the three tools' short replies and the full status.
fn told(data: &Path) -> [String; 5] {
    let facts = Facts::open(data, "p", "me").unwrap();
    let (own, others) = (facts.own().unwrap(), facts.others().unwrap());
    let shared = facts.shared().unwrap();
    let status = |full| text::status(&own, &others, &shared, None, &[], full, 3_000);
    [
        text::brief(&others, &shared, true, 3_000).unwrap(),
        status(false),
        status(true),
        text::file(
            &facts.file("src/quiet.ts").unwrap(),
            3_000,
            text::FILE_REPLY,
        ),
        text::find(&facts.find("quiet", 10).unwrap(), 10, 3_000),
    ]
}

#[test]
fn one_incomplete_task_of_six_is_named_in_every_answer_until_it_is_listed() {
    let dir = tempfile::tempdir().unwrap();
    let base: &[(&str, &str, &[&str])] = &[("src/quiet.ts", "o1", &[]), ("src/x.ts", "o1", &[])];
    let (db, mut store): (_, Store) = small(dir.path(), base, &[("me", "src/x.ts", Modified, &[])]);
    // Six others, long names: `a`, `b` and four more, `f` the one Git couldn't list.
    for (n, id) in ["c", "d", "e", "f"].iter().enumerate() {
        let title = format!("Task {id} {}", "with a long name ".repeat(4));
        let mut record = session(id, "p", "Codex", "preparing", 10 + n as i64, &title);
        db.save_session(&record).unwrap();
        record.state = "running".into();
        db.save_session(&record).unwrap();
        store
            .put_session(&row(id, *id == "f", Some(1_000)))
            .unwrap();
        put(&mut store, &[(id, "src/x.ts", Modified, &[])]);
    }
    let mut forecast = ProjectForecast::default();
    for id in ["me", "a", "b", "c", "d", "e"] {
        forecast.targets.insert(id.into(), Outcome::Clean);
    }
    forecast
        .targets
        .insert("f".into(), Outcome::Unavailable("tracking_limited".into()));
    let folder = crate::architecture::jobs::project_directory(dir.path(), "p");
    std::fs::write(
        folder.join(crate::coordination::forecast::FILE),
        file_json(&forecast).to_string(),
    )
    .unwrap();

    let gap = "Noon doesn't have all changes of “Task f";
    let [brief, status, full, file, find] = told(dir.path());
    for text in [&brief, &status, &full, &file, &find] {
        assert_eq!(
            text.matches("doesn't have all changes").count(),
            1,
            "{text}"
        );
        assert!(text.contains(gap), "{text}");
        assert!(!text.contains("changes of “Task c"), "{text}");
    }
    assert!(brief.chars().count() <= text::BRIEF_CHARS, "{brief}");
    assert!(brief.contains(": at least 1 file"), "{brief}");
    assert!(status.chars().count() <= text::STATUS_CONCISE, "{status}");
    assert_eq!(full.matches("1 modified, maybe more").count(), 1, "{full}");
    assert!(
        full.contains("Merge order: you are 6 of 6; not placed: “Task f"),
        "{full}"
    );
    assert!(
        file.starts_with("Noon knows of no other running task"),
        "{file}"
    );

    // A merge's note before it leaves the reply less room: lines go, the gap doesn't.
    let facts = Facts::open(dir.path(), "p", "me").unwrap();
    let short = text::file(&facts.file("src/x.ts").unwrap(), 3_000, 420);
    assert!(short.chars().count() <= 420, "{short}");
    assert!(short.contains("more; the rest was cut"), "{short}");
    assert!(
        short.contains(gap) && short.ends_with("may be missing here."),
        "{short}"
    );

    // Never listed, long after it started, is the same gap. This task's own is told only
    // where forecasts are: it knows what it changed.
    store.put_session(&row("f", false, None)).unwrap();
    store.put_session(&row("me", true, Some(1_000))).unwrap();
    let [brief, status, full, file, find] = told(dir.path());
    for text in [&status, &full] {
        assert!(
            text.contains("all changes of your own task and “Task f"),
            "{text}"
        );
    }
    for text in [&brief, &file, &find] {
        assert!(text.contains(gap) && !text.contains("your own"), "{text}");
    }
    // Only its own.
    store.put_session(&row("f", false, Some(2_000))).unwrap();
    let [brief, status, _, file, find] = told(dir.path());
    assert!(
        status.contains("all changes of your own task yet"),
        "{status}"
    );
    for text in [&brief, &file, &find] {
        assert!(!text.contains("doesn't have"), "{text}");
    }
    // One that just started has no listing yet, and nothing is missing.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    store.put_session(&row("me", false, Some(2_000))).unwrap();
    let mut record = session("new", "p", "Codex", "preparing", now, "Task new");
    db.save_session(&record).unwrap();
    record.state = "running".into();
    db.save_session(&record).unwrap();
    for text in told(dir.path()) {
        assert!(!text.contains("doesn't have"), "{text}");
    }
    store.put_session(&row("new", true, None)).unwrap();
    assert!(told(dir.path())[0].contains("all changes of “Task new”"));
    store.put_session(&row("new", false, Some(2_000))).unwrap();

    // Listed again: said no more.
    store.put_session(&row("f", false, Some(2_000))).unwrap();
    store.put_session(&row("me", false, Some(2_000))).unwrap();
    let [_, _, full, file, _] = told(dir.path());
    for text in told(dir.path()) {
        assert!(!text.contains("doesn't have"), "{text}");
        assert!(
            !text.contains("maybe more") && !text.contains("at least"),
            "{text}"
        );
    }
    assert!(file.starts_with("No other running task changed"), "{file}");
    assert!(full.contains("; not placed: “Task f"), "{full}");
}
