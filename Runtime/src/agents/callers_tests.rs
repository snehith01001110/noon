//! MG1: what a task's subagents are told, and that the main agent's news
//! waits for the main agent.
use super::hooks::{self, Context, Moment};
use super::merges_tests::{merge_row, said};
use super::tests::{noted, put, told_answer};

fn by(context: &Context, caller: &str) -> Context {
    Context {
        caller: caller.into(),
        ..context.clone()
    }
}

fn at(context: &Context, event: &str, moment: Moment, now: i64) -> String {
    said(told_answer(event, moment, context, std::time::Instant::now(), now).unwrap())
}

fn read(context: &Context, path: &str, now: i64) -> String {
    at(context, "PostToolUse", Moment::Read(vec![path.into()]), now)
}

const NOW: i64 = 1_000_000_000;

#[test]
fn a_landing_waits_for_the_main_agent() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, main) = noted(dir.path());
    let reviewer = by(&main, "a4b15a19b3c2aed5d");
    at(&main, "SessionStart", Moment::Start, NOW);
    let before = hooks::read_told(&main.folder);
    merge_row(&db, "r1", &["src/x.ts"]);
    // The subagent's tool calls come first, and none carries or uses it up.
    for n in 1..4 {
        let heard = read(&reviewer, "src/g.ts", NOW + n);
        assert!(!heard.contains("was merged into main"), "{heard}");
    }
    let after = hooks::read_told(&main.folder);
    assert_eq!(
        (&before.merge_told, before.urgent_at, before.forecasts_at),
        (&after.merge_told, after.urgent_at, after.forecasts_at)
    );
    assert_eq!(
        (before.known, before.known_at),
        (after.known, after.known_at)
    );
    let news = read(&main, "src/g.ts", NOW + 10);
    assert!(news.contains("was merged into main"), "{news}");
    assert!(!read(&main, "src/g.ts", NOW + 100_000).contains("was merged into main"));
}

#[test]
fn an_update_waits_for_the_main_agent() {
    use base64::Engine as _;
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, main) = noted(dir.path());
    let path = base64::engine::general_purpose::STANDARD.encode("src/z.ts");
    db.0.execute(
        "INSERT INTO metadata(key,value) VALUES('update_news:me',?1)",
        [
            serde_json::json!({"id": "c1", "from": "c0", "at": NOW, "branch": "main",
            "paths": [["modified", path]]})
            .to_string(),
        ],
    )
    .unwrap();
    let reviewer = by(&main, "sub");
    assert!(!read(&reviewer, "src/g.ts", NOW + 1).contains("src/z.ts"));
    assert!(read(&main, "src/g.ts", NOW + 2).contains("src/z.ts"));
}

#[test]
fn a_forecast_turned_to_conflicts_waits_for_the_main_agent() {
    use crate::codegraph::store::OverlayStatus::Modified;
    use crate::coordination::forecast::{self, Outcome, ProjectForecast};
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, main) = noted(dir.path());
    // A pair has a forecast once both changed a file.
    put(&mut store, &[("me", "src/a.ts", Modified, &[])]);
    at(&main, "SessionStart", Moment::Start, NOW);
    let mut found = ProjectForecast {
        revision: 1,
        serial: 1,
        computed_at: NOW,
        target: Some(("refs/heads/main".into(), "abc".into())),
        ..Default::default()
    };
    found.pairs.insert(
        ("a".into(), "me".into()),
        Outcome::Conflicts {
            count: 1,
            paths: vec![(b"src/a.ts".to_vec(), vec!["contents".into()])],
            truncated: false,
        },
    );
    let folder = crate::architecture::jobs::project_directory(dir.path(), "p");
    std::fs::write(
        folder.join(forecast::FILE),
        forecast::file_json(&found).to_string(),
    )
    .unwrap();
    let turned = "turned to conflicts";
    assert!(!read(&by(&main, "sub"), "src/g.ts", NOW + 1).contains(turned));
    let news = read(&main, "src/g.ts", NOW + 2);
    assert!(news.contains(turned), "{news}");
}

#[test]
fn a_subagent_gets_no_brief_or_prompt_news_and_nothing_is_marked() {
    let dir = tempfile::tempdir().unwrap();
    let (db, _store, main) = noted(dir.path());
    merge_row(&db, "r1", &["src/x.ts"]);
    let reviewer = by(&main, "sub");
    assert_eq!(at(&reviewer, "SessionStart", Moment::Start, NOW), "");
    assert_eq!(at(&reviewer, "UserPromptSubmit", Moment::Prompt, NOW), "");
    assert_eq!(at(&reviewer, "PostToolUse", Moment::Tool, NOW), "");
    assert_eq!(hooks::read_told(&main.folder), hooks::Told::default());
}

#[test]
fn each_caller_gets_its_own_note_on_a_file() {
    use crate::codegraph::store::OverlayStatus::Modified;
    let dir = tempfile::tempdir().unwrap();
    let (db, mut store, main) = noted(dir.path());
    put(&mut store, &[("a", "src/a.ts", Modified, &[])]);
    let (one, two) = (by(&main, "one"), by(&main, "two"));
    let noted = |context: &Context, now: i64| read(context, "src/a.ts", now);
    for (n, context) in [&one, &two, &main].into_iter().enumerate() {
        let first = noted(context, NOW + n as i64);
        assert!(first.contains("modified this file"), "{n}: {first}");
        assert_eq!(noted(context, NOW + 10 + n as i64), "", "{n}: once");
    }
    // A merge's note on a file too: the subagent's doesn't silence the main one's.
    merge_row(&db, "r1", &["src/m.ts"]);
    let merged = "main changed this file after your copy was made";
    assert!(read(&one, "src/m.ts", NOW + 20).contains(merged));
    assert_eq!(read(&one, "src/m.ts", NOW + 21), "");
    assert!(!hooks::read_told(&main.folder)
        .merge_told
        .contains("r1:src/m.ts"));
    // The main agent hears the merge itself, which covers the file it reads.
    assert!(read(&main, "src/m.ts", NOW + 22).contains("was merged into main"));
}

#[test]
fn a_subagent_s_write_keeps_a_forecast_told_meanwhile() {
    let dir = tempfile::tempdir().unwrap();
    // The main agent was told of a forecast before any brief (`known_at` is 0).
    let mut told = hooks::Told::default();
    told.known.forecast.insert("a".into(), "conflicts".into());
    hooks::write_told(dir.path(), &mut told, NOW);
    let mut theirs = hooks::Told::default();
    hooks::write_told(dir.path(), &mut theirs, NOW);
    let kept = hooks::read_told(dir.path());
    assert!(kept.known.forecast.contains_key("a"), "{kept:?}");
}

#[test]
fn subagents_notes_are_bounded_and_the_main_agent_s_are_kept() {
    let dir = tempfile::tempdir().unwrap();
    let mut told = hooks::Told::default();
    let noted = |at: i64| hooks::Noted {
        at,
        fact: String::new(),
    };
    told.notes.insert("src/main.ts".into(), noted(NOW));
    for n in 0..(hooks::SUBAGENT_NOTES as i64 + 50) {
        told.notes
            .insert(format!("agent:s{n}:a.ts"), noted(NOW + n));
    }
    hooks::write_told(dir.path(), &mut told, NOW + 1_000);
    let kept = hooks::read_told(dir.path()).notes;
    assert_eq!(kept.len(), hooks::SUBAGENT_NOTES + 1);
    assert!(kept.contains_key("src/main.ts"));
    assert!(!kept.contains_key("agent:s0:a.ts"));
}
