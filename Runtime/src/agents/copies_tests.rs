//! XP10: what an agent with copies of other projects is told.
use super::hooks::{self, Moment};
use super::tests::{noted, told_answer};
use super::text;
use crate::place::CopySpec;

fn spec(name: &str, removed: bool) -> CopySpec {
    CopySpec {
        session_id: format!("copy-{name}"),
        project_id: format!("project-{name}"),
        name: name.into(),
        workspace: format!("/data/workspaces/copy-{name}"),
        folder: format!("/code/{name}"),
        git_common_dir: format!("/code/{name}/.git"),
        removed,
    }
}

#[test]
fn the_brief_says_where_each_copy_is_within_its_bound() {
    assert_eq!(text::copies(&[]), None);
    let one = text::copies(&[spec("backend", false)]).unwrap();
    assert_eq!(
        one,
        "Noon: you also have your own copy of backend at /data/workspaces/copy-backend (its original is at /code/backend). Work in the copy: Noon reviews and merges it."
    );
    let removed = text::copies(&[spec("ui", true)]).unwrap();
    assert_eq!(
        removed,
        "Noon: your copy of ui was removed; this task no longer works there."
    );
    let many: Vec<CopySpec> = (0..8)
        .map(|n| spec(&format!("project{n}"), false))
        .collect();
    let all = text::copies(&many).unwrap();
    assert!(
        all.chars().count() <= crate::provider::ADVICE_CHARS,
        "{}",
        all.len()
    );
    assert!(
        all.ends_with(" Noon: you also have 6 more copies of other projects; each one's path is in the ATLAS_TASK_COPIES environment variable."),
        "{all}"
    );
}

#[test]
fn the_original_folder_note_names_the_copy_or_says_there_is_none() {
    assert_eq!(
        text::original_folder("src/a.ts", "backend", Some("/w/c"), false),
        "Noon: src/a.ts is in backend's original folder. Your copy is at /w/c; changes here aren't reviewed or merged with this task."
    );
    let long = "/w".repeat(300);
    let bounded = text::original_folder("src/a.ts", "backend", Some(&long), false);
    assert!(bounded.contains("ATLAS_TASK_COPIES") && bounded.chars().count() <= 600);
    // The task's own project: its copy is its workspace, which the variable doesn't list.
    let own = text::original_folder("src/a.ts", "backend", Some(&long), true);
    assert!(own.contains("the workspace you started in") && !own.contains("ATLAS_TASK_COPIES"));
    let one_long = vec![CopySpec {
        workspace: long.clone(),
        ..spec("x", false)
    }];
    let told = text::copies(&one_long).unwrap();
    assert_eq!(told, "Noon: you have 1 copy of other projects; each one's path is in the ATLAS_TASK_COPIES environment variable.");
    assert_eq!(
        text::original_folder("src/a.ts", "backend", None, false),
        "Noon: src/a.ts is in backend, which this task has no copy of; the change lands in its folder directly."
    );
}

#[test]
fn a_file_in_a_copy_is_told_from_its_projects_facts_and_an_original_edit_once() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, _store, context) = noted(dir.path());
    let now = 1_000_000;
    // The hook's own task stands in for the copy: project p, where `a` changed src/a.ts.
    let copy = CopySpec {
        session_id: "me".into(),
        project_id: "p".into(),
        ..spec("p", false)
    };
    let moment = Moment::InCopy {
        copy,
        paths: vec!["src/a.ts".into()],
    };
    let told = told_answer(
        "PostToolUse",
        moment.clone(),
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap()
    .unwrap();
    assert_eq!((told.advice.len(), told.advice[0].kind), (1, "note"));
    assert!(hooks::read_told(&context.folder)
        .notes
        .contains_key("me:src/a.ts"));
    // Within ten minutes, nothing again.
    assert!(told_answer(
        "PostToolUse",
        moment,
        &context,
        std::time::Instant::now(),
        now + 1_000
    )
    .unwrap()
    .is_none());
    let original = || Moment::OriginalEdit {
        project: "b".into(),
        name: "backend".into(),
        path: "src/api.ts".into(),
        workspace: "/w/me".into(),
    };
    let first = told_answer(
        "PostToolUse",
        original(),
        &context,
        std::time::Instant::now(),
        now,
    )
    .unwrap()
    .unwrap();
    assert_eq!(first.advice[0].path.as_deref(), Some("src/api.ts"));
    assert!(first.advice[0]
        .text
        .contains("which this task has no copy of"));
    assert!(told_answer(
        "PostToolUse",
        original(),
        &context,
        std::time::Instant::now(),
        now + 60_000
    )
    .unwrap()
    .is_none());
    assert!(told_answer(
        "PostToolUse",
        original(),
        &context,
        std::time::Instant::now(),
        now + hooks::REPEAT_MS
    )
    .unwrap()
    .is_some());
    // Its own project's folder: its workspace is its copy (XP10 review).
    let own = Moment::OriginalEdit {
        project: "p".into(),
        name: "atlas".into(),
        path: "x.rs".into(),
        workspace: "/w/me".into(),
    };
    let said = told_answer("PostToolUse", own, &context, std::time::Instant::now(), now)
        .unwrap()
        .unwrap();
    assert_eq!(
        said.advice[0].text,
        text::original_folder("x.rs", "atlas", Some("/w/me"), true)
    );
    // A moment with none of the task's own paths is no moment.
    assert_eq!(hooks::own(Some(Moment::Read(vec![]))), None);
    assert_eq!(hooks::own(Some(Moment::Start)), Some(Moment::Start));
}

#[test]
fn a_file_tool_in_a_copy_is_a_moment_there_and_elsewhere_none() {
    let dir = tempfile::tempdir().unwrap();
    let copy = CopySpec {
        workspace: dir.path().to_string_lossy().into_owned(),
        ..spec("backend", false)
    };
    let copies = vec![copy.clone()];
    let file = dir.path().join("src/api.ts").to_string_lossy().into_owned();
    let payload = |event: &str, tool: &str| serde_json::json!({"hook_event_name": event, "tool_name": tool, "tool_input": {"file_path": file}, "cwd": "/elsewhere"});
    let expected = Some(Moment::InCopy {
        copy,
        paths: vec!["src/api.ts".into()],
    });
    assert_eq!(
        hooks::claude_copy_moment(&payload("PostToolUse", "Read"), &copies),
        expected
    );
    assert_eq!(
        hooks::claude_copy_moment(&payload("PreToolUse", "Edit"), &copies),
        expected
    );
    // Not a read after the fact, nor an edit before; nor outside every copy.
    assert_eq!(
        hooks::claude_copy_moment(&payload("PreToolUse", "Read"), &copies),
        None
    );
    assert_eq!(
        hooks::claude_copy_moment(&payload("PostToolUse", "Bash"), &copies),
        None
    );
    assert_eq!(
        hooks::in_copies(&copies, None, &["/nowhere/src/api.ts"]),
        None
    );
    assert_eq!(
        hooks::claude_copy_moment(&payload("PostToolUse", "Read"), &[]),
        None
    );
}

#[test]
fn a_shell_write_in_a_copy_is_a_moment_there() {
    let dir = tempfile::tempdir().unwrap();
    let copy = CopySpec {
        workspace: dir.path().to_string_lossy().into_owned(),
        ..spec("backend", false)
    };
    let copies = vec![copy.clone()];
    let root = dir.path().parent().unwrap().to_string_lossy().into_owned();
    let name = dir
        .path()
        .file_name()
        .unwrap()
        .to_string_lossy()
        .into_owned();
    // XP11's form: `cd` to the copies' folder, edit by a relative path, run.
    let command =
        format!("cd {root}\nsed -i '' 's/a/b/' {name}/server.js\n(cd {name} && node server.js) &");
    let bash = |event: &str| serde_json::json!({"hook_event_name": event, "tool_name": "Bash", "tool_input": {"command": command}, "cwd": "/elsewhere"});
    let expected = Some(Moment::InCopy {
        copy,
        paths: vec!["server.js".into()],
    });
    assert_eq!(
        hooks::claude_copy_moment(&bash("PreToolUse"), &copies),
        expected
    );
    // Codex's shell payloads have the same shape.
    assert_eq!(
        hooks::shell_copy_moment(&bash("PreToolUse")["tool_input"], None, &copies),
        expected
    );
    // After the fact, or writing nowhere in a copy, it isn't.
    assert_eq!(
        hooks::claude_copy_moment(&bash("PostToolUse"), &copies),
        None
    );
    let input = serde_json::json!({"command": "echo x > /nowhere/a.txt"});
    assert_eq!(hooks::shell_copy_moment(&input, None, &copies), None);
}
