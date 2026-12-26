//! MG5: each thing Noon says names its file and its task, and is said once.
use super::facts::{self, TaskRef};
use super::hooks::{self, Context, Moment};
use super::merges_tests::said;
use super::tests::{noted, put, session, small, told_answer};
use super::text::{self, Touch};
use crate::codegraph::store::OverlayStatus::{Added, Modified};
use crate::database::Database;

const NOW: i64 = 1_000_000_000;

fn at(context: &Context, moment: Moment, now: i64) -> String {
    let event = match moment {
        Moment::Prompt => "UserPromptSubmit",
        Moment::Start => "SessionStart",
        _ => "PostToolUse",
    };
    said(told_answer(event, moment, context, std::time::Instant::now(), now).unwrap())
}

fn read(context: &Context, path: &str, now: i64) -> String {
    at(context, Moment::Read(vec![path.into()]), now)
}

fn rename(db: &Database, session: &str, name: &str) {
    let sessions = db.sessions().unwrap();
    let mut record = sessions.into_iter().find(|s| s.id == session).unwrap();
    record.user_title = Some(name.into());
    db.save_session(&record).unwrap();
}

#[test]
fn a_long_path_keeps_its_end_and_the_note_its_bound() {
    assert_eq!(text::short_path("src/a.ts", 80), "src/a.ts");
    assert_eq!(
        text::short_path("Core/Sources/AtlasCore/Protocol.swift", 30),
        "…/AtlasCore/Protocol.swift"
    );
    assert_eq!(text::short_path(&"é".repeat(50), 10).chars().count(), 10);
    assert_eq!(text::short_path("a/bcdefgh/", 5), "…fgh/");
    let touch = |name: &str| Touch {
        task: TaskRef {
            session: "a".into(),
            name: name.into(),
            provider: "Claude Code".into(),
        },
        verb: "last touched".into(),
        at: 0,
    };
    let path = format!("{}Protocol.swift", "Sources/".repeat(40));
    let behind = Some("some changes aren't indexed yet");
    let note =
        |name: &str| text::note(&path, false, &[touch(name)], true, true, 0, behind).unwrap();
    // The path gives way first, then the name.
    let name = format!("“{}”", "n".repeat(20));
    let short = note(&name);
    assert!(short.contains("Protocol.swift just now"), "{short}");
    assert!(short.contains(&name), "{short}");
    let long = note(&format!("“{}”", "n".repeat(60)));
    assert!(
        long.contains("another Claude Code task") && long.contains("Protocol.swift just now"),
        "{long}"
    );
    for said in [short, long] {
        assert!(said.chars().count() <= text::NOTE_CHARS, "{said}");
    }
}

#[test]
fn one_changed_file_is_one_dependency_however_many_import_it() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, context) = noted(dir.path());
    at(&context, Moment::Start, NOW);
    let mine = |store: &mut _, names: &[&str]| {
        for name in names {
            put(store, &[("me", name, Added, &["src/a.ts"])]);
        }
    };
    mine(&mut store, &["src/m1.ts", "src/m2.ts", "src/m3.ts"]);
    let told = at(&context, Moment::Prompt, NOW + 1_000);
    assert_eq!(
        told,
        "Noon: “Task a” changed src/a.ts, which your src/m1.ts and 2 more of yours import; check it \
         before you rely on it (noon_file src/a.ts)."
    );
    assert_eq!(at(&context, Moment::Prompt, NOW + 2_000), "");
    // Another of its files that imports the same one is no news.
    mine(&mut store, &["src/m0.ts"]);
    assert_eq!(at(&context, Moment::Prompt, NOW + 3_000), "");
    // Another task's change to it is.
    put(&mut store, &[("b", "src/a.ts", Modified, &[])]);
    let told = at(&context, Moment::Prompt, NOW + 4_000);
    assert!(
        told.starts_with("Noon: “Task b” changed src/a.ts, which your src/m0.ts and 3 more"),
        "{told}"
    );
}

#[test]
fn a_renamed_task_is_said_to_be_the_same_once() {
    let dir = tempfile::tempdir().unwrap();
    let (db, mut store, context) = noted(dir.path());
    // Renamed before it was heard of: nothing to connect.
    rename(&db, "b", "Never heard");
    let first = read(&context, "src/a.ts", NOW);
    assert!(
        first.starts_with("Noon: “Task a” (Codex) modified src/a.ts"),
        "{first}"
    );
    rename(&db, "a", "Parser, faster");
    // Two mentions in one text: the first says it.
    put(
        &mut store,
        &[
            ("a", "src/c.ts", Modified, &[]),
            ("me", "src/m.ts", Added, &["src/a.ts", "src/c.ts"]),
        ],
    );
    let told = at(&context, Moment::Prompt, NOW + 1_000);
    assert_eq!(told.matches("(earlier “Task a”)").count(), 1, "{told}");
    assert!(
        told.contains("“Parser, faster” (earlier “Task a”) "),
        "{told}"
    );
    assert!(told.matches("“Parser, faster”").count() > 1, "{told}");
    let later = read(&context, "src/a.ts", NOW + hooks::REPEAT_MS + 1);
    assert!(
        later.starts_with("Noon: “Parser, faster” (Codex) modified src/a.ts"),
        "{later}"
    );
    // The other task was never mentioned by its old name, so it has none.
    put(&mut store, &[("b", "src/a.ts", Modified, &[])]);
    let both = read(&context, "src/a.ts", NOW + 2 * hooks::REPEAT_MS);
    assert!(
        both.contains("“Never heard”") && !both.contains("earlier"),
        "{both}"
    );
    // Heard now, by both hooks that run at once: the newer name is kept.
    rename(&db, "b", "Third name");
    let named = read(&context, "src/a.ts", NOW + 4 * hooks::REPEAT_MS);
    assert!(
        named.contains("“Third name” (earlier “Never heard”)"),
        "{named}"
    );
}

#[test]
fn a_subagent_hearing_a_new_name_leaves_it_for_the_main_agent() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = noted(dir.path());
    read(&context, "src/a.ts", NOW);
    rename(&db, "a", "Renamed");
    let reviewer = Context {
        caller: "a1".into(),
        ..context.clone()
    };
    let theirs = read(&reviewer, "src/a.ts", NOW + 1_000);
    assert!(
        theirs.contains("“Renamed”") && !theirs.contains("earlier"),
        "{theirs}"
    );
    let main = read(&context, "src/a.ts", NOW + hooks::REPEAT_MS + 1);
    assert!(main.contains("“Renamed” (earlier “Task a”)"), "{main}");
}

#[test]
fn a_file_isnt_near_itself_and_cut_lists_say_so() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store) = small(
        dir.path(),
        &[
            ("src/a.ts", "o", &["src/a.ts", "src/b.ts"]),
            ("src/b.ts", "o", &[]),
        ],
        &[
            ("a", "src/a.ts", Modified, &[]),
            ("a", "src/b.ts", Modified, &[]),
        ],
    );
    let folder = dir.path().join("hooks");
    std::fs::create_dir(&folder).unwrap();
    let context = Context {
        data: dir.path().into(),
        project: "p".into(),
        session: "me".into(),
        folder,
        tools: false,
        caller: String::new(),
    };
    let open = || {
        let wait = std::time::Duration::from_millis(500);
        facts::Facts::open_waiting(&context.data, "p", "me", wait).unwrap()
    };
    let near = open().file("src/a.ts").unwrap().near;
    let near: Vec<&str> = near.iter().map(|n| n.path.as_str()).collect();
    assert_eq!(near, ["src/b.ts"]);
    for (n, id) in ["c", "d"].iter().enumerate() {
        let mut record = session(id, "p", "Codex", "preparing", n as i64, id);
        db.save_session(&record).unwrap();
        record.state = "running".into();
        db.save_session(&record).unwrap();
    }
    let clear = text::file(&open().file("src/zz.ts").unwrap(), NOW, text::FILE_REPLY);
    assert!(
        clear.contains("4 other tasks are still running: ")
            && clear.contains(" and 1 more; this can"),
        "{clear}"
    );
    let brief = at(&context, Moment::Start, NOW);
    assert!(
        brief.starts_with("Noon: 4 other tasks run on this project.")
            && brief.contains(" And 1 more."),
        "{brief}"
    );
}

/// What one prompt says, with a forecast turned to conflicts, newly shared files and a
/// dependency on a task known by `known` and now called `now_called`.
fn news_after(known: &str, now_called: &str) -> (String, String) {
    let dir = tempfile::tempdir().unwrap();
    let (db, mut store, context) = noted(dir.path());
    rename(&db, "a", known);
    read(&context, "src/a.ts", NOW);
    at(&context, Moment::Start, NOW);
    rename(&db, "a", now_called);
    let (x, y) = (
        format!("src/{}/x.ts", "x".repeat(70)),
        format!("src/{}/y.ts", "y".repeat(70)),
    );
    for task in ["a", "me"] {
        put(
            &mut store,
            &[(task, &x, Added, &[]), (task, &y, Added, &[])],
        );
    }
    std::fs::write(
        crate::architecture::jobs::project_directory(dir.path(), "p").join("forecast.json"),
        serde_json::json!({
            "revision": 1, "serial": 1, "computed_at": NOW, "target": null, "targets": [],
            "pairs": [{"a": "a", "b": "me", "result": "conflicts", "count": 1,
                "paths": [{"path": x, "kinds": ["content"]}]}]
        })
        .to_string(),
    )
    .unwrap();
    let first = at(&context, Moment::Prompt, NOW + 1_000);
    let second = at(&context, Moment::Prompt, NOW + 2_000);
    (first, second)
}

#[test]
fn a_rename_costs_no_other_news() {
    let long = format!("Notes {}", "n".repeat(50));
    let (plain, after) = news_after("Short name", "Short name");
    assert!(plain.contains("turned to conflicts"), "{plain}");
    assert_eq!(after, "");
    // The same words, and the earlier name only where it fits.
    let (renamed, _) = news_after(&long, "Short name");
    let earlier = format!(" (earlier “{long}”)");
    assert_eq!(renamed.replacen(&earlier, "", 1), plain);
    assert!(renamed.chars().count() <= text::DELTA_CHARS);
    // Too long for all of it: the forecast that was cut is said at the next prompt.
    let (first, second) = news_after("Short name", &long);
    assert!(!first.contains("turned to conflicts"), "{first}");
    assert!(second.contains("turned to conflicts"), "{second}");
}

#[test]
fn a_task_and_its_copy_go_by_one_name() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = noted(dir.path());
    // The task `far` works in another project; its copy here is what `me` meets.
    db.0.execute(
        "INSERT INTO projects VALUES('q','q','/fixture/q','/fixture/q/.git')",
        [],
    )
    .unwrap();
    let mut far = session("far", "q", "Codex", "preparing", 9, "Its first line");
    db.save_session(&far).unwrap();
    far.state = "running".into();
    far.agent_title = Some("Its own title".into());
    db.save_session(&far).unwrap();
    let sessions = db.sessions().unwrap();
    let mut copy = sessions.into_iter().find(|s| s.id == "a").unwrap();
    copy.copy_of = Some("far".into());
    copy.title = "Its first line".into();
    db.save_session(&copy).unwrap();
    for n in 0..3 {
        let note = read(&context, "src/a.ts", NOW + n * (hooks::REPEAT_MS + 1));
        assert!(
            note.starts_with("Noon: “Its own title” (Codex) modified src/a.ts"),
            "{note}"
        );
    }
    let told = hooks::read_told(&context.folder);
    assert_eq!(told.names["far"].fact, "“Its own title”");
}
