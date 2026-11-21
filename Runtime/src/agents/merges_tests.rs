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
        task: task("a", "Rename the helper"),
        branch: "main".into(),
        at: 0,
        files: 4,
        changed: owned(changed),
        imports: owned(imports),
        imported_by: owned(imported_by),
        all: changed
            .iter()
            .chain(imports)
            .chain(imported_by)
            .map(|s| s.to_string())
            .collect(),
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
    m.task.name = format!("“{}”", "n".repeat(60));
    let said = text::merged(&m);
    assert!(said.chars().count() <= text::DELTA_CHARS, "{said}");
    // Not dropped by the delta's fit, however long the names and paths.
    let delta = Delta {
        started: vec![],
        ended: vec![],
        shared: vec![],
        conflicts: vec![],
        merged: vec![m.clone()],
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
        merged: vec![merged(&["x.py"], &[], &[])],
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
