//! KB4: definitions found by name.

use super::*;
use crate::codegraph::find::{find, outline, Query};
use serde_json::Value;
use std::collections::BTreeSet;

fn ask(project: &Path, text: &str, change: impl FnOnce(&mut Query)) -> Value {
    let mut query = Query {
        text: text.into(),
        exact: false,
        session: None,
        near: None,
        limit: 50,
    };
    change(&mut query);
    find(project, &query, &BTreeSet::from(["a".to_owned()])).unwrap()
}

fn places(reply: &Value) -> Vec<String> {
    let text = |m: &Value| {
        format!(
            "{}:{} {}",
            m["path"].as_str().unwrap(),
            m["line"],
            m["name"].as_str().unwrap()
        )
    };
    reply["matches"]
        .as_array()
        .unwrap()
        .iter()
        .map(text)
        .collect()
}

/// `path` with its definitions, in the base.
fn hold(store: &mut Store, files: &[(&str, &[(&str, u32)])]) {
    store.begin_base(&base(), "sha256:listing").unwrap();
    let mut batch = store.base_batch().unwrap();
    for (path, symbols) in files {
        batch.put_file(&file(path, "sha256:1"), &[]).unwrap();
        let symbols = symbols.iter().map(|(n, l)| symbol(n, *l)).collect();
        batch
            .set_symbols(path.as_bytes(), "sha256:1", "v", &found(symbols))
            .unwrap();
    }
    batch.commit().unwrap();
}

#[test]
fn a_name_is_found_exactly_nearest_first_and_in_its_own_language() {
    let (_temp, project) = folder();
    assert_eq!(ask(&project, "run", |_| ())["status"], "none");
    let mut store = open(&project);
    hold(
        &mut store,
        &[
            ("api/deep/run.ts", &[("run", 9)]),
            ("tools/run.py", &[("run", 1), ("runner", 5)]),
            ("web/app/main.tsx", &[("run", 7), ("Run", 20)]),
            ("web/app/util.js", &[("run", 3), ("run", 1)]),
        ],
    );
    let near = |path: &'static str| {
        ask(&project, "run", move |q| {
            q.exact = true;
            q.near = Some(path.into());
        })
    };
    assert_eq!(
        places(&near("web/app/main.tsx")),
        [
            "web/app/main.tsx:7 run",
            "web/app/util.js:1 run",
            "web/app/util.js:3 run",
            "api/deep/run.ts:9 run"
        ]
    );
    assert_eq!(places(&near("x.py")), ["tools/run.py:1 run"]);
    // No Go file defines it, so every other one is offered.
    assert_eq!(near("cmd/main.go")["matches"].as_array().unwrap().len(), 5);
    let one = ask(&project, "run", |q| {
        q.exact = true;
        q.limit = 1;
    });
    assert_eq!(one["truncated"], true);
    assert_eq!(places(&one).len(), 1);
    let none = ask(&project, "walk", |q| q.exact = true);
    assert_eq!(
        (&none["status"], places(&none).len()),
        (&"complete".into(), 0)
    );
}

#[test]
fn typed_letters_find_names_the_best_first() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    hold(
        &mut store,
        &[
            ("a.ts", &[("openSearchResult", 1), ("closeSearch", 2)]),
            ("b.ts", &[("oscillator", 3), ("OSR", 4), ("openFile", 5)]),
        ],
    );
    assert_eq!(
        places(&ask(&project, "osr", |_| ())),
        [
            "b.ts:4 OSR",
            "a.ts:1 openSearchResult",
            "b.ts:3 oscillator",
            "a.ts:2 closeSearch"
        ]
    );
    // Every definition of a name shown counts; what's left out is said.
    let cut = ask(&project, "o", |q| q.limit = 2);
    assert_eq!((places(&cut).len(), &cut["truncated"]), (2, &true.into()));
    for bad in ["", "  ", "a\0b"] {
        let query = Query {
            text: bad.into(),
            exact: false,
            session: None,
            near: None,
            limit: 5,
        };
        assert!(find(&project, &query, &BTreeSet::new()).is_err(), "{bad:?}");
    }
}

#[test]
fn a_task_s_definitions_take_the_place_of_the_base_s_in_its_files() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    hold(
        &mut store,
        &[
            ("changed.ts", &[("load", 1), ("gone", 9)]),
            ("deleted.ts", &[("load", 2)]),
            ("same.ts", &[("load", 3)]),
            ("unread.ts", &[("load", 4)]),
        ],
    );
    let row = |path: &str, status, digest: Option<&str>| OverlayRow {
        path: path.as_bytes().to_vec(),
        base_digest: Some("sha256:1".into()),
        digest: digest.map(Into::into),
        status,
        size: digest.map(|_| 9),
        language: Some("typescript".into()),
        observed_at: 1,
        extracted_at: Some(1),
        stale: false,
    };
    let mut batch = store.overlay_batch_for(&session("a")).unwrap();
    batch
        .put(
            &row("changed.ts", OverlayStatus::Modified, Some("sha256:2")),
            &[],
        )
        .unwrap();
    batch
        .set_symbols(
            b"changed.ts",
            Some("sha256:2"),
            &found(vec![symbol("load", 6), symbol("loadAll", 7)]),
        )
        .unwrap();
    batch
        .put(&row("deleted.ts", OverlayStatus::Deleted, None), &[])
        .unwrap();
    batch
        .set_symbols(b"deleted.ts", None, &found(Vec::new()))
        .unwrap();
    // Changed a moment ago: its definitions aren't made yet.
    batch
        .put(
            &row("unread.ts", OverlayStatus::Modified, Some("sha256:3")),
            &[],
        )
        .unwrap();
    batch.commit().unwrap();
    let task = |text: &str, exact| {
        places(&ask(&project, text, |q| {
            q.exact = exact;
            q.session = Some("a".into());
        }))
    };
    assert_eq!(
        task("load", true),
        ["changed.ts:6 load", "same.ts:3 load", "unread.ts:4 load"]
    );
    assert_eq!(task("gone", true), Vec::<String>::new());
    assert_eq!(task("loadal", false), ["changed.ts:7 loadAll"]);
    // The project's own view, and a task the runtime doesn't have, are the base's.
    for unknown in [None, Some("zz".to_owned())] {
        let reply = ask(&project, "load", |q| {
            q.exact = true;
            q.session = unknown;
        });
        assert_eq!(places(&reply).len(), 4);
    }
}

#[test]
fn nothing_found_in_an_index_not_whole_yet_is_pending() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    hold(&mut store, &[("a.ts", &[("load", 1)])]);
    let mut batch = store.base_batch().unwrap();
    // A picture has no definitions to wait for.
    batch.put_file(&file("b.png", "sha256:1"), &[]).unwrap();
    batch.commit().unwrap();
    assert_eq!(ask(&project, "save", |_| ())["status"], "complete");
    let mut batch = store.base_batch().unwrap();
    batch.put_file(&file("c.ts", "sha256:1"), &[]).unwrap();
    batch.commit().unwrap();
    assert_eq!(ask(&project, "save", |_| ())["status"], "pending");
    assert_eq!(ask(&project, "load", |_| ())["status"], "complete");
}

#[test]
fn a_text_s_definitions_are_read_without_a_file() {
    let reply = outline(
        "src/new.ts",
        "export class Tool {\n  run() {}\n}\nfunction help() {}\n",
    );
    let names: Vec<_> = reply["symbols"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| {
            (
                s[0].as_str().unwrap(),
                s[2].as_i64().unwrap(),
                s[4].as_str(),
            )
        })
        .collect();
    assert_eq!(
        names,
        [
            ("Tool", 1, None),
            ("run", 2, Some("Tool")),
            ("help", 4, None)
        ]
    );
    assert_eq!(outline("notes.md", "# Title\n")["status"], "unsupported");
    let long = "x".repeat(atlas_syntax::symbols::MAX_BYTES + 1);
    assert_eq!(outline("a.ts", &long)["limited"], "too_large");
}

/// 300,000 names: typed letters are answered within a second in a debug build
/// on an idle Mac; here only that the time limit isn't what stops them.
#[test]
fn many_names_are_searched_in_time() {
    let (_temp, project) = folder();
    let mut store = open(&project);
    hold(&mut store, &[("a.ts", &[("needleInHay", 1)])]);
    store
        .conn
        .execute_batch(
            "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300000)
             INSERT INTO symbols(file, name, kind, line, end_line, digest)
             SELECT (SELECT id FROM files), 'generated' || i, 'function', i, i, 'd' FROM n;",
        )
        .unwrap();
    let started = std::time::Instant::now();
    let reply = ask(&project, "nih", |_| ());
    println!("300,000 names: {:?}", started.elapsed());
    assert_eq!(places(&reply), ["a.ts:1 needleInHay"]);
    assert_eq!(reply["truncated"], false);
}
