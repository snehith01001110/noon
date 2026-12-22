//! PA1: what a running task is told about a merge its copy predates.
use super::facts::{Delta, Known, Merged, TaskRef};
use super::hooks::{self, Context, Moment};
use super::tests::{large, told_answer};
use super::text;

fn task(session: &str, name: &str) -> TaskRef {
    TaskRef {
        session: session.into(),
        name: format!("“{name}”"),
        provider: "Codex".into(),
    }
}

fn merged(changed: &[&str], imports: &[&str], imported_by: &[&str]) -> Merged {
    let owned = |p: &[&str]| p.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    Merged {
        request: "r1".into(),
        earlier: vec![],
        task: Some(task("a", "Rename the helper")),
        commits: 0,
        branch: "main".into(),
        at: 0,
        files: 4,
        changed: owned(changed),
        imports: owned(imports),
        imported_by: owned(imported_by),
        looked_at: vec![],
    }
}

#[test]
fn a_merge_that_touches_the_task_names_its_files_and_how_to_see_them() {
    assert_eq!(
        text::merged(&merged(
            &["shop/cart.py", "shop/catalog.py"],
            &["shop/text.py"],
            &[]
        )),
        "Noon: “Rename the helper” was merged into main. It changed 2 files you changed \
         (shop/cart.py, shop/catalog.py) and 1 file your changes import (shop/text.py). Your copy \
         still has the old versions; git diff HEAD...main -- shop/cart.py shows the change. It is \
         final: fit your work to it and leave those lines as they are."
    );
    assert_eq!(
        text::merged(&merged(&[], &[], &[])),
        "Noon: “Rename the helper” was merged into main; nothing you changed or import."
    );
    assert_eq!(
        text::merged(&merged(&[], &[], &["shop/receipt.py"])),
        "Noon: “Rename the helper” was merged into main. It changed 1 file that imports your changes \
         (shop/receipt.py). Your copy still has the old versions; git diff HEAD...main -- \
         shop/receipt.py shows the change. It is final: fit your work to it and leave those lines \
         as they are."
    );
}

#[test]
fn merge_texts_keep_their_bounds() {
    let long = format!("src/{}/module.py", "deep/".repeat(40));
    let many: Vec<String> = (0..10).map(|i| format!("{long}{i}")).collect();
    let many: Vec<&str> = many.iter().map(String::as_str).collect();
    let mut m = merged(&many, &many, &many);
    m.task.as_mut().unwrap().name = format!("“{}”", "n".repeat(60));
    let said = text::merged(&m);
    assert!(said.chars().count() <= text::DELTA_CHARS, "{said}");
    // Not dropped by the delta's fit, however long the names and paths.
    let delta = Delta {
        started: vec![],
        ended: vec![],
        shared: vec![],
        conflicts: vec![],
        depends: vec![],
        merged: vec![m.clone()],
        arrived: None,
        known: Known::default(),
        as_of: 0,
        behind: None,
    };
    assert_eq!(text::delta(&delta).as_deref(), Some(said.as_str()));
    m.branch = "b".repeat(300);
    assert!(text::merged(&m).chars().count() <= text::DELTA_CHARS);
    m.changed.clear();
    m.imports.clear();
    m.imported_by.clear();
    assert!(text::merged(&m).chars().count() <= text::DELTA_CHARS);
    let m = merged(&many, &many, &many);
    let note = text::merge_note(&m, &long, 0);
    assert!(note.chars().count() <= text::NOTE_CHARS, "{note}");
    let short = text::merge_note(&merged(&["a.py"], &[], &[]), "a.py", 240_000);
    assert_eq!(
        short,
        "Noon: main changed this file after your copy was made (“Rename the helper”, merged 4 min ago); \
         your copy has the old version. git diff HEAD...main -- a.py shows it. It is final: don't redo \
         or undo it."
    );
}

#[test]
fn a_merged_task_isnt_also_said_to_have_ended() {
    let delta = Delta {
        started: vec![],
        ended: vec![task("a", "Rename the helper"), task("c", "Other")],
        shared: vec![],
        conflicts: vec![],
        depends: vec![],
        merged: vec![merged(&["x.py"], &[], &[])],
        arrived: None,
        known: Known::default(),
        as_of: 0,
        behind: None,
    };
    let said = text::delta(&delta).unwrap();
    assert!(
        said.starts_with("Noon: “Rename the helper” was merged into main."),
        "{said}"
    );
    assert!(said.ends_with("Noon: “Other” ended."), "{said}");
    assert!(!said.contains("“Rename the helper” ended"), "{said}");
}

#[test]
fn noon_status_lists_the_merges_a_copy_predates() {
    let lines = text::merged_status(
        &[merged(&["x.py"], &[], &[]), merged(&[], &[], &[])],
        60_000,
    );
    assert_eq!(
        lines,
        vec![
            "Merged into main since your copy was made: “Rename the helper” (1 min ago), 4 files: 1 you \
             changed (x.py); git diff HEAD...main shows it."
                .to_owned(),
            "Merged into main since your copy was made: “Rename the helper” (1 min ago), 4 files, none \
             of yours; git diff HEAD...main shows it."
                .to_owned(),
        ]
    );
}

#[test]
#[ignore]
fn bench_hooks_on_ten_tasks_of_five_thousand_files() {
    // AC2's bar (a hook adds at most 30 ms at p95), release build:
    // `cargo test --release -- --ignored bench_hooks --nocapture`.
    let dir = tempfile::tempdir().unwrap();
    let writer = large(dir.path());
    // PA1: a merge this task predates, of 2,000 files (the bound), among
    // them the files read and edited below: every moment reads it.
    use base64::Engine as _;
    let paths: Vec<(String, String)> = (0..2_000)
        .map(|n| {
            let path = format!("src/s{:02}/f{:05}.ts", n / 1_000 + 1, n * 3 % 5_000 + 1);
            (
                "modified".to_owned(),
                base64::engine::general_purpose::STANDARD.encode(path),
            )
        })
        .chain(["src/s01/f00001.ts", "src/s02/f01502.ts"].map(|p| {
            (
                "modified".to_owned(),
                base64::engine::general_purpose::STANDARD.encode(p),
            )
        }))
        .collect();
    writer
        .0
        .execute(
            "INSERT INTO integrations(request_id,session_id,project_id,target_ref,expected_source,
             expected_target,skip_hooks,state,created_at,updated_at,changed_paths,live_sessions)
             VALUES('r1','t09','p','refs/heads/main','a','b',0,'completed',1,2,?1,?2)",
            rusqlite::params![
                serde_json::to_string(&paths).unwrap(),
                serde_json::to_string(&["me", "t00"]).unwrap()
            ],
        )
        .unwrap();
    let _writer = writer;
    let folder = dir.path().join("hooks");
    std::fs::create_dir(&folder).unwrap();
    let context = Context {
        data: dir.path().to_path_buf(),
        project: "p".into(),
        session: "me".into(),
        folder,
        tools: true,
        caller: String::new(),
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
    // MG2: a call naming no file, two minutes after the last (the merge and the
    // forecasts looked at) and just after news was told (`told.json` alone).
    let tool = |gap: i64| {
        let mut runs: Vec<std::time::Duration> = (0..200)
            .map(|n| {
                let now = 1_000_000_000_000 + n * gap;
                let started = std::time::Instant::now();
                told_answer("PostToolUse", Moment::Tool, &context, started, now).unwrap();
                started.elapsed()
            })
            .collect();
        runs.sort();
        runs[runs.len() * 95 / 100 - 1]
    };
    let looked = tool(2 * hooks::URGENT_EVERY_MS);
    // No forecast is due: only the merges are looked at, as at most calls.
    let merges = tool(1);
    let mut told = hooks::read_told(&context.folder);
    told.urgent_at = 2_000_000_000_000;
    hooks::write_told(&context.folder, &mut told, 2_000_000_000_000);
    let quiet = tool(1);
    eprintln!("MG2 p95 of 200: forecasts and merges {looked:?}, merges {merges:?}, within a minute of news {quiet:?}");
    eprintln!("hook p95 of 40 (facts opened each call): read {read:?}, edit {edit:?}, prompt {prompt:?}, start {start:?}");
    for (what, took) in [("read", read), ("edit", edit), ("prompt", prompt)] {
        assert!(
            took.as_secs_f64() * 1000.0 <= 30.0,
            "{what} {took:?} past 30 ms"
        );
    }
}

/// A merge of `a` into main that changed `paths`, made while `me` ran.
pub(super) fn merge_row(db: &crate::database::Database, request: &str, paths: &[&str]) {
    use base64::Engine as _;
    let paths: Vec<(String, String)> = paths
        .iter()
        .map(|p| {
            (
                "modified".into(),
                base64::engine::general_purpose::STANDARD.encode(p),
            )
        })
        .collect();
    db.0.execute(
        "INSERT INTO integrations(request_id,session_id,project_id,target_ref,expected_source,
         expected_target,skip_hooks,state,created_at,updated_at,changed_paths,live_sessions)
         VALUES(?1,'a','p','refs/heads/main','x','y',0,'completed',1,2,?2,'[\"me\",\"b\"]')",
        rusqlite::params![request, serde_json::to_string(&paths).unwrap()],
    )
    .unwrap();
}

pub(super) fn said(reply: Option<hooks::Reply>) -> String {
    reply
        .map(|r| {
            r.advice
                .iter()
                .map(|a| a.text.clone())
                .collect::<Vec<_>>()
                .join(" | ")
        })
        .unwrap_or_default()
}

/// PA2: a merge reaches a working agent at its next tool call, once, ahead
/// of the file's notes and without a note repeating it; the next prompt and
/// later reads don't repeat it; urgent news is told at most once a minute,
/// and news held back comes at a later call.
#[test]
fn urgent_news_rides_the_next_tool_call_once() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = super::tests::noted(dir.path());
    let now = 1_000_000_000;
    let start = std::time::Instant::now;
    let at = |moment: Moment, event: &str, t: i64| {
        said(told_answer(event, moment, &context, start(), now + t).unwrap())
    };
    let read = |path: &str, t: i64| at(Moment::Read(vec![path.into()]), "PostToolUse", t);
    at(Moment::Start, "SessionStart", 0);
    // Nothing pending: a read says only the file's note (a changed it).
    let first = read("src/a.ts", 1_000);
    assert!(!first.contains("was merged"), "{first}");
    // A merge lands: the next tool call tells it, first, with no note on the
    // same merge repeating it.
    merge_row(&db, "r1", &["src/b.ts"]);
    let news = at(Moment::Edit(vec!["src/b.ts".into()]), "PreToolUse", 2_000);
    assert!(
        news.starts_with("Noon: “Task a” was merged into main"),
        "{news}"
    );
    assert!(
        !news.contains("changed this file after your copy"),
        "{news}"
    );
    // A second merge within a minute of that telling waits: a read of its
    // file gets the file's note meanwhile, and the news comes at the first
    // call after the minute.
    merge_row(&db, "r2", &["src/d.ts"]);
    let spaced = read("src/d.ts", 10_000);
    assert!(
        spaced.starts_with("Noon: main changed this file"),
        "{spaced}"
    );
    assert!(!spaced.contains("was merged into main"), "{spaced}");
    let after = read("src/c.ts", 2_001 + hooks::URGENT_EVERY_MS);
    assert!(after.contains("was merged into main"), "{after}");
    // The next prompt and a later read don't say either again.
    let prompt = at(
        Moment::Prompt,
        "UserPromptSubmit",
        3 * hooks::URGENT_EVERY_MS,
    );
    assert!(!prompt.contains("was merged"), "{prompt}");
    assert!(!read("src/g.ts", 5 * hooks::URGENT_EVERY_MS).contains("was merged"));
    let _ = db;
}

/// MG2: a call that names no file carries the news too, whatever the tool; the
/// prompt doesn't repeat it, and nothing is written while nothing is new.
#[test]
fn urgent_news_rides_a_call_that_names_no_file() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = super::tests::noted(dir.path());
    let now = 1_000_000_000;
    let at = |moment: Moment, event: &str, t: i64| {
        said(told_answer(event, moment, &context, std::time::Instant::now(), now + t).unwrap())
    };
    let tool = |t: i64| at(Moment::Tool, "PostToolUse", t);
    at(Moment::Start, "SessionStart", 0);
    assert_eq!(tool(1_000), "");
    let file = context.folder.join(hooks::TOLD);
    let written = || std::fs::metadata(&file).unwrap().modified().unwrap();
    let last = written();
    // The second call within a minute doesn't look at the forecasts again.
    let looked = hooks::read_told(&context.folder).forecasts_at;
    assert_eq!(tool(2_000), "");
    assert_eq!(hooks::read_told(&context.folder).forecasts_at, looked);
    assert_eq!(written(), last, "nothing new, nothing written");
    merge_row(&db, "r1", &["src/b.ts"]);
    let news = tool(3_000);
    assert!(
        news.starts_with("Noon: “Task a” was merged into main"),
        "{news}"
    );
    assert_eq!(tool(4_000), "");
    let prompt = at(Moment::Prompt, "UserPromptSubmit", 5_000);
    assert!(!prompt.contains("was merged"), "{prompt}");
    // A second landing in the same minute waits for the first call after it.
    merge_row(&db, "r2", &["src/d.ts"]);
    assert_eq!(tool(30_000), "");
    let later = tool(3_001 + hooks::URGENT_EVERY_MS);
    assert!(later.contains("was merged into main"), "{later}");
}

#[test]
fn every_finished_tool_call_is_a_moment() {
    assert_eq!(hooks::finished_tool("PostToolUse"), Some(Moment::Tool));
    assert_eq!(
        hooks::finished_tool("PostToolUseFailure"),
        Some(Moment::Tool)
    );
    for event in ["PreToolUse", "Stop", "Notification", "PermissionRequest"] {
        assert_eq!(hooks::finished_tool(event), None, "{event}");
    }
}

/// PA1 review: merges that don't all fit one prompt's update are told at the
/// next one; none is marked told before it is said, none is said twice.
#[test]
fn merges_that_dont_fit_one_prompt_come_at_the_next() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = super::tests::noted(dir.path());
    let now = 1_000_000_000;
    let start = std::time::Instant::now;
    told_answer("SessionStart", Moment::Start, &context, start(), now).unwrap();
    for n in 1..=4 {
        merge_row(&db, &format!("r{n}"), &[&format!("src/m{n}.ts")]);
    }
    let prompt = |t: i64| {
        said(
            told_answer(
                "UserPromptSubmit",
                Moment::Prompt,
                &context,
                start(),
                now + t,
            )
            .unwrap(),
        )
    };
    let first = prompt(1_000);
    let second = prompt(2_000);
    let third = prompt(3_000);
    let count = |s: &str| s.matches("was merged into main").count();
    assert!(count(&first) >= 1, "{first}");
    assert!(first.chars().count() <= text::DELTA_CHARS, "{first}");
    assert_eq!(count(&first) + count(&second), 4, "{first} || {second}");
    assert_eq!(count(&third), 0, "{third}");
}

/// PA2 review: a tool call's news marks told only what it printed: a
/// forecast cut by a long merge sentence stays untold for a later call.
#[test]
fn a_cut_forecast_stays_untold() {
    // A merge sentence just under the prompt's bound, naming its file.
    let m = (1..400)
        .map(|n| merged(&[&format!("src/{}.py", "x".repeat(n))], &[], &[]))
        .find(|m| {
            let said = text::merged(m);
            said.chars().count() > text::DELTA_CHARS - 40 && said.contains(" (src/")
        })
        .expect("a sentence just under the bound");
    let delta = Delta {
        started: vec![],
        ended: vec![],
        shared: vec![],
        conflicts: vec![task("c", "Conflicting")],
        depends: vec![],
        merged: vec![m.clone()],
        arrived: None,
        known: Known::default(),
        as_of: 0,
        behind: None,
    };
    let printed = text::delta(&delta).unwrap();
    assert!(printed.contains("was merged"), "{printed}");
    assert!(
        !printed.contains("turned to conflicts"),
        "the forecast is cut: {printed}"
    );
    let mut told = hooks::Told::default();
    hooks::mark_told(&mut told, &delta, Some(&printed));
    assert!(told.merge_told.contains("r1"));
    assert!(!told.known.forecast.contains_key("c"), "cut, so untold");
    // Printed in full, both are told.
    let short = Delta {
        merged: vec![merged(&[], &[], &[])],
        arrived: None,
        ..delta
    };
    let printed = text::delta(&short).unwrap();
    hooks::mark_told(&mut told, &short, Some(&printed));
    assert_eq!(
        told.known.forecast.get("c").map(String::as_str),
        Some("conflicts")
    );
}

/// PA7: what an update brought, said with its files and within the bound.
#[test]
fn an_update_names_what_arrived_within_the_bound() {
    use super::facts::Arrived;
    let arrived = |files: usize, named: &[&str], branch: &str| Arrived {
        id: "c1".into(),
        branch: branch.into(),
        at: 0,
        files,
        named: named.iter().map(|s| s.to_string()).collect(),
    };
    assert_eq!(
        text::arrived(&arrived(1, &["a.py"], "main")),
        "Noon: the user merged main into your branch. 1 file changed under you (a.py); read them again \
         before you edit or rely on them. Those changes are final."
    );
    assert!(
        text::arrived(&arrived(9, &["a.py", "b.py", "c.py"], "main"))
            .contains("(a.py, b.py, c.py, …)")
    );
    let long = "p/".repeat(200);
    let said = text::arrived(&arrived(3, &[&long, &long, &long], "main"));
    assert!(said.chars().count() <= text::DELTA_CHARS, "{said}");
    assert!(said.contains("3 files changed under you;"), "{said}");
    let said = text::arrived(&arrived(3, &["a"], &"b".repeat(500)));
    assert!(said.chars().count() <= text::DELTA_CHARS, "{said}");
}

/// PA3: a dependency between two tasks' changes, said once per pair and
/// file, in both directions; a likely import is said as one that may be.
#[test]
fn a_dependency_names_both_files_and_how_sure() {
    use super::facts::Depends;
    let d = |direction, likely| Depends {
        key: String::new(),
        with: task("a", "Rename the helper"),
        theirs: "shop/text.py".into(),
        mine: "shop/receipt.py".into(),
        more: 0,
        direction,
        likely,
    };
    assert_eq!(
        text::depends(&d("imports", false)),
        "Noon: “Rename the helper” changed shop/text.py, which your shop/receipt.py imports; check it \
         before you rely on it (noon_file shop/text.py)."
    );
    assert_eq!(
        text::depends(&d("imported_by", true)),
        "Noon: “Rename the helper” changed shop/text.py, which may import your shop/receipt.py; your \
         change may affect it (noon_file shop/text.py)."
    );
}

/// PA3: noon_status words a clean forecast as a merge of text only.
#[test]
fn a_clean_forecast_is_told_as_text_only() {
    use super::facts::{FileCounts, Others, Own};
    let mut shared = super::tests::no_shared();
    shared.target.result = "clean".into();
    let own = Own {
        files: FileCounts::default(),
        systems: vec![],
        as_of: 0,
        behind: None,
    };
    let others = Others {
        tasks: vec![],
        total: 0,
        as_of: 0,
        behind: None,
    };
    let status = text::status(&own, &others, &shared, None, &[], false, 0);
    assert!(
        status.contains("forecast into the branch: no text conflicts."),
        "{status}"
    );
    assert!(!status.contains(": clean"), "{status}");
}

/// PA3 review: dependencies are told two a prompt; one not printed isn't
/// marked known and comes at the next prompt; a brief (a resume) doesn't
/// mark them known.
#[test]
fn dependencies_are_told_two_a_prompt_and_none_is_lost() {
    use crate::codegraph::store::OverlayStatus::Modified;
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store) = super::tests::small(
        dir.path(),
        &[
            ("src/x1.ts", "o", &[]),
            ("src/x2.ts", "o", &[]),
            ("src/x3.ts", "o", &[]),
            ("src/y1.ts", "o", &[]),
            ("src/y2.ts", "o", &[]),
            ("src/y3.ts", "o", &[]),
        ],
        &[
            ("me", "src/x1.ts", Modified, &["src/y1.ts"]),
            ("me", "src/x2.ts", Modified, &["src/y2.ts"]),
            ("me", "src/x3.ts", Modified, &["src/y3.ts"]),
            ("a", "src/y1.ts", Modified, &[]),
            ("b", "src/y2.ts", Modified, &[]),
            ("a", "src/y3.ts", Modified, &[]),
        ],
    );
    let folder = dir.path().join("hooks");
    std::fs::create_dir(&folder).unwrap();
    let context = Context {
        data: dir.path().to_path_buf(),
        project: "p".into(),
        session: "me".into(),
        folder,
        tools: true,
        caller: String::new(),
    };
    let now = 1_000_000_000;
    let start = std::time::Instant::now;
    let at = |moment: Moment, event: &str, t: i64| {
        said(told_answer(event, moment, &context, start(), now + t).unwrap())
    };
    // A brief (a session start) doesn't make them known.
    at(Moment::Start, "SessionStart", 0);
    let first = at(Moment::Prompt, "UserPromptSubmit", 1_000);
    assert_eq!(first.matches("which your src/x").count(), 2, "{first}");
    // A resume's brief between prompts keeps what was told.
    at(Moment::Start, "SessionStart", 1_500);
    let second = at(Moment::Prompt, "UserPromptSubmit", 2_000);
    assert_eq!(second.matches("which your src/x").count(), 1, "{second}");
    let mut all = format!("{first} {second}");
    for n in 1..=3 {
        assert!(
            all.contains(&format!("src/y{n}.ts, which your src/x{n}.ts imports")),
            "{all}"
        );
    }
    all = at(Moment::Prompt, "UserPromptSubmit", 3_000);
    assert!(!all.contains("which your src/x"), "told once: {all}");
}

/// MG7: commits no task landed are told as the branch's, several moves as one, once;
/// a file they changed is noted once, whichever of them changed it.
#[test]
fn moves_of_the_branch_are_told_as_one_and_once() {
    use base64::Engine;
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, context) = super::tests::noted(dir.path());
    let now = 1_000_000_000;
    let start = std::time::Instant::now;
    let ask = |moment: Moment, at: i64| {
        said(told_answer("PostToolUse", moment, &context, start(), now + at).unwrap())
    };
    let moved = |n: usize, commits: usize, paths: &[&str], live: &str| {
        let encode = |p: &&str| {
            let path = base64::engine::general_purpose::STANDARD.encode(p);
            ("modified".to_owned(), path)
        };
        let moved = crate::branch_moves::Move {
            request: format!("moved:{n}"),
            target_ref: "refs/heads/main".into(),
            before: format!("{n}"),
            after: format!("{}", n + 1),
            commits,
            paths: paths.iter().map(encode).collect(),
            live: vec![live.into()],
        };
        crate::branch_moves::record(&db.0, "p", &moved, n as i64).unwrap();
        crate::branch_moves::record(&db.0, "p", &moved, n as i64).unwrap();
    };
    told_answer("SessionStart", Moment::Start, &context, start(), now).unwrap();
    moved(1, 7, &["src/b.ts", "src/c.ts"], "me");
    moved(2, 1, &["src/b.ts"], "me");
    moved(3, 5, &["src/z.ts"], "another");
    let first = ask(Moment::Tool, 100_000);
    assert!(
        first.starts_with("Noon: main gained 8 commits; nothing you changed or import."),
        "{first}"
    );
    assert_eq!(ask(Moment::Tool, 200_000), "");
    let note = ask(Moment::Read(vec!["src/b.ts".into()]), 300_000);
    assert!(
        note.contains("main changed this file after your copy was made (new commits, "),
        "{note}"
    );
    assert_eq!(ask(Moment::Read(vec!["src/b.ts".into()]), 301_000), "");
    // A later move is news of its own.
    moved(4, 1, &["src/d.ts"], "me");
    let later = ask(Moment::Tool, 400_000);
    assert!(later.starts_with("Noon: main gained 1 commit; "), "{later}");
    // One the branch lost is forgotten, untold.
    moved(5, 1, &["src/e.ts"], "me");
    let settle = |dropped: &[&str], here: &[&str]| {
        let owned = |rows: &[&str]| rows.iter().map(|r| r.to_string()).collect();
        let moves = crate::branch_moves::Moves {
            gained: Vec::new(),
            dropped: owned(dropped),
            here: owned(here),
        };
        crate::branch_moves::settle(&db.0, "p", "refs/heads/main", &moves).unwrap();
    };
    settle(&["moved:5"], &[]);
    assert_eq!(ask(Moment::Tool, 500_000), "");
    settle(&[], &["moved:5"]);
    let back = ask(Moment::Tool, 550_000);
    assert!(back.starts_with("Noon: main gained 1 commit; "), "{back}");
    // A database an older runtime made has no such table.
    db.0.execute_batch("DROP TABLE branch_moves").unwrap();
    assert_eq!(ask(Moment::Tool, 600_000), "");
}
