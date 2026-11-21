use super::*;
use std::os::unix::fs::symlink;

fn query(text: &str) -> Query {
    Query {
        text: text.to_owned(),
        regex: false,
        case_sensitive: false,
        whole_word: false,
        include: String::new(),
        exclude: String::new(),
        limit: DEFAULT_LIMIT,
    }
}

fn matcher(query: Query) -> Matcher {
    Matcher::new(&query).unwrap()
}

fn ranges(m: &Matcher, line: &str) -> Vec<[usize; 2]> {
    let mut found = Vec::new();
    m.line(line.as_bytes(), usize::MAX, &mut found);
    found
}

#[test]
fn literal_text_ignores_case_unless_asked_and_is_never_a_pattern() {
    let plain = matcher(query("a.b"));
    assert_eq!(ranges(&plain, "A.B axb a.b"), vec![[0, 3], [8, 11]]);
    let exact = matcher(Query {
        case_sensitive: true,
        ..query("a.b")
    });
    assert_eq!(ranges(&exact, "A.B axb a.b"), vec![[8, 11]]);
    // Unicode case folding, as a word processor's find does.
    assert_eq!(
        ranges(&matcher(query("straße")), "STRASSE Straße"),
        vec![[8, 15]]
    );
}

#[test]
fn regular_expressions_match_within_one_line_and_skip_empty_matches() {
    let regex = |text: &str| {
        matcher(Query {
            regex: true,
            ..query(text)
        })
    };
    assert_eq!(
        ranges(&regex(r"fn\s+\w+"), "pub fn main() { fn x }"),
        vec![[4, 11], [16, 20]]
    );
    // A pattern that can match nothing finds only its real matches.
    assert_eq!(ranges(&regex("a*"), "bbb"), Vec::<[usize; 2]>::new());
    assert_eq!(ranges(&regex("a*"), "baab"), vec![[1, 3]]);
    assert_eq!(ranges(&regex("^"), "text"), Vec::<[usize; 2]>::new());
    assert_eq!(ranges(&regex("^te"), "text te"), vec![[0, 2]]);
    assert_eq!(ranges(&regex("t$"), "tet"), vec![[2, 3]]);
    let error = Matcher::new(&Query {
        regex: true,
        ..query("(unclosed")
    })
    .err()
    .unwrap()
    .to_string();
    assert_eq!(error, "Invalid regular expression: unclosed group");
}

#[test]
fn whole_words_need_no_letter_digit_or_underscore_on_either_side() {
    let word = |text: &str| {
        matcher(Query {
            whole_word: true,
            ..query(text)
        })
    };
    assert_eq!(
        ranges(&word("id"), "id idx _id id_ (id) id"),
        vec![[0, 2], [16, 18], [20, 22]]
    );
    assert_eq!(ranges(&word("é"), "é aé é"), vec![[0, 2], [7, 9]]);
    // A rejected match doesn't hide a later one that overlaps it.
    assert_eq!(ranges(&word("aa"), "aaa aa"), vec![[4, 6]]);
    // Punctuation at a match's edge is a boundary there (VS Code's rule).
    assert_eq!(ranges(&word(".x"), "a.x .x .xy"), vec![[1, 3], [4, 6]]);
}

#[test]
fn queries_and_patterns_are_bounded() {
    for text in ["", "\0", &"x".repeat(QUERY_BYTES + 1)] {
        assert!(Matcher::new(&query(text)).is_err(), "{text:?}");
    }
    assert!(Matcher::new(&query(&"x".repeat(QUERY_BYTES))).is_ok());
    let wide = Query {
        include: "a".repeat(GLOB_BYTES + 1),
        ..query("x")
    };
    assert!(Matcher::new(&wide).is_err());
    // A pattern too large to compile is refused, not run.
    let huge = Matcher::new(&Query {
        regex: true,
        ..query(r"(?:\w{1000}){1000}")
    });
    assert!(huge
        .err()
        .unwrap()
        .to_string()
        .starts_with("Invalid regular expression"));
}

#[test]
fn globs_match_files_and_folders_at_any_depth_unless_anchored() {
    let wants = |include: &str, exclude: &str, path: &str| {
        matcher(Query {
            include: include.to_owned(),
            exclude: exclude.to_owned(),
            ..query("x")
        })
        .wants(path.as_bytes())
    };
    assert!(wants("", "", "anything/at/all"));
    assert!(wants("*.ts", "", "src/app.ts") && wants("*.ts", "", "app.TS"));
    assert!(!wants("*.ts", "", "src/app.tsx"));
    assert!(wants("src", "", "src/a/b.rs") && wants("src", "", "lib/src/b.rs"));
    assert!(!wants("src", "", "mysrc/b.rs") && !wants("src", "", "src.rs"));
    assert!(wants("src/", "", "src/b.rs"));
    assert!(wants("./src", "", "src/b.rs") && !wants("./src", "", "lib/src/b.rs"));
    assert!(wants("/src", "", "src/b.rs") && !wants("/src", "", "lib/src/b.rs"));
    assert!(wants("src/**/*.rs", "", "src/a.rs") && wants("src/**/*.rs", "", "src/x/y/a.rs"));
    assert!(!wants("src/*.rs", "", "src/x/a.rs"));
    assert!(wants("a?c", "", "abc") && !wants("a?c", "", "a/c"));
    assert!(wants(" *.md , *.ts ", "", "x.md") && wants("*.md,*.ts", "", "y.ts"));
    // Exclude wins over include; brackets, dots and plus signs are literal.
    assert!(!wants("src", "*.test.ts", "src/a.test.ts"));
    assert!(wants("src", "*.test.ts", "src/a.ts"));
    assert!(wants("[id].tsx", "", "pages/[id].tsx") && !wants("[id].tsx", "", "pages/i.tsx"));
    assert!(wants("c++", "", "c++/x") && !wants("c++", "", "cc/x"));
    // Names that aren't ASCII, and paths that aren't UTF-8.
    assert!(wants("café", "", "docs/café/menu.md"));
    assert!(wants("*.md", "", "docs/\u{e9}t\u{e9}.md"));
    let raw = matcher(Query {
        include: "*.txt".to_owned(),
        ..query("x")
    });
    assert!(raw.wants(b"bad\xffname.txt"));
    assert!(wants("./", "", "anything"));
}

#[test]
fn previews_show_whole_short_lines_and_a_window_around_long_ones() {
    assert_eq!(preview(b"    let x = 1;", 8), (4, "let x = 1;".to_owned()));
    let long = format!("{}needle{}", "a".repeat(1_000), "b".repeat(1_000));
    let (start, text) = preview(long.as_bytes(), 1_000);
    assert_eq!(start, 1_000 - PREVIEW_BEFORE);
    assert_eq!(text.len(), PREVIEW_BYTES);
    assert!(text[PREVIEW_BEFORE..].starts_with("needle"));
    // Never inside a character: two-byte letters on both sides.
    let wide = format!("{}needle{}", "é".repeat(500), "é".repeat(500));
    let (start, text) = preview(wide.as_bytes(), 1_000);
    assert!(wide.is_char_boundary(start));
    assert!(text.contains("needle") && !text.contains('\u{fffd}'));
    assert!(text.len() <= PREVIEW_BYTES);
}

#[test]
fn lines_are_numbered_from_one_and_crlf_is_not_part_of_a_line() {
    let m = matcher(Query {
        regex: true,
        ..query("x$")
    });
    let found = search_bytes(b"ax\r\nb\nx\n\ncx", &m, 10);
    let lines: Vec<_> = found
        .hits
        .iter()
        .map(|h| (h.line, h.preview.as_str()))
        .collect();
    assert_eq!(lines, vec![(1, "ax"), (3, "x"), (5, "cx")]);
    assert_eq!(found.line_count, 3);
    // At most `keep` lines are kept, all are counted; at most 50 ranges a line.
    let busy = matcher(query("q"));
    let many = search_bytes("q\n".repeat(30).as_bytes(), &busy, 5);
    assert_eq!((many.hits.len(), many.line_count), (5, 30));
    let wide = search_bytes("q".repeat(500).as_bytes(), &busy, 5);
    assert_eq!(wide.hits[0].ranges.len(), RANGES_PER_LINE);
}

fn tree(dir: &Path, files: &[(&str, &[u8])]) -> Vec<Vec<u8>> {
    let mut paths = Vec::new();
    for (path, content) in files {
        let full = dir.join(path);
        std::fs::create_dir_all(full.parent().unwrap()).unwrap();
        std::fs::write(full, content).unwrap();
        paths.push(path.as_bytes().to_vec());
    }
    paths.sort();
    paths
}

fn run(root: &Path, paths: &[Vec<u8>], m: &Matcher, limit: usize) -> Found {
    search_paths(
        root,
        paths,
        m,
        limit,
        Instant::now() + Duration::from_secs(30),
        &|| false,
    )
    .unwrap()
}

#[test]
fn binary_large_linked_and_missing_files_are_skipped_and_counted() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    let mut paths = tree(
        root,
        &[
            ("a.txt", b"needle\n"),
            ("bin.dat", b"needle\0\n"),
            ("big.txt", &vec![b'n'; FILE_BYTES as usize + 1]),
            ("dir/inner.txt", b"no\n"),
        ],
    );
    symlink(root.join("a.txt"), root.join("link.txt")).unwrap();
    symlink(root.join("dir"), root.join("linked")).unwrap();
    paths.extend([
        b"link.txt".to_vec(),
        b"linked/inner.txt".to_vec(),
        b"gone.txt".to_vec(),
    ]);
    paths.sort();
    let found = run(root, &paths, &matcher(query("needle")), 100);
    assert_eq!(
        found
            .files
            .keys()
            .map(|i| paths[*i].clone())
            .collect::<Vec<_>>(),
        vec![b"a.txt".to_vec()]
    );
    assert_eq!((found.binary, found.too_large, found.unreadable), (1, 1, 0));
    assert_eq!((found.searched, found.stop), (paths.len(), None));
}

#[test]
fn a_limit_keeps_the_first_lines_in_path_order_whatever_the_threads_do() {
    let dir = tempfile::tempdir().unwrap();
    let files: Vec<(String, Vec<u8>)> = (0..300)
        .map(|i| (format!("f/{i:03}.txt"), b"hit\nmiss\nhit\n".to_vec()))
        .collect();
    let refs: Vec<(&str, &[u8])> = files
        .iter()
        .map(|(p, c)| (p.as_str(), c.as_slice()))
        .collect();
    let paths = tree(dir.path(), &refs);
    let m = matcher(query("hit"));
    let expected = {
        let value = reply(
            dir.path(),
            &paths,
            run(dir.path(), &paths, &m, 101),
            101,
            None,
        );
        value["files"].clone()
    };
    for _ in 0..5 {
        let value = reply(
            dir.path(),
            &paths,
            run(dir.path(), &paths, &m, 101),
            101,
            None,
        );
        assert_eq!(value["files"], expected);
        assert_eq!(value["stopped"], "limit");
        assert_eq!(value["truncated"], true);
    }
    let files = expected.as_array().unwrap();
    assert_eq!(files.len(), 51);
    assert_eq!(files[0]["path"], "f/000.txt");
    assert_eq!(files[50]["path"], "f/050.txt");
    assert_eq!(files[50]["lines"].as_array().unwrap().len(), 1);
    assert_eq!(files[50]["line_count"], 2);
    // Everything found and nothing more: no stop.
    let all = reply(
        dir.path(),
        &paths,
        run(dir.path(), &paths, &m, 600),
        600,
        None,
    );
    assert_eq!(
        (all["stopped"].clone(), all["line_count"].clone()),
        (Value::Null, json!(600))
    );
}

#[test]
fn a_cancelled_or_late_search_ends_without_searching_everything() {
    let dir = tempfile::tempdir().unwrap();
    let paths = tree(dir.path(), &[("a.txt", b"x\n"), ("b.txt", b"x\n")]);
    let m = matcher(query("x"));
    let cancelled = search_paths(
        dir.path(),
        &paths,
        &m,
        10,
        Instant::now() + Duration::from_secs(30),
        &|| true,
    );
    assert!(cancelled
        .err()
        .unwrap()
        .to_string()
        .starts_with("Search stopped"));
    let late = search_paths(dir.path(), &paths, &m, 10, Instant::now(), &|| false).unwrap();
    assert_eq!((late.searched, late.stop), (0, Some(Stop::Time)));
    // A listing cut short says why, even when what was listed is all searched.
    let value = reply(
        dir.path(),
        &paths,
        run(dir.path(), &paths, &m, 10),
        10,
        Some(Stop::Files),
    );
    assert_eq!(value["stopped"], "files");
    assert_eq!(value["line_count"], 2);
}

#[test]
fn replies_stay_within_their_budget() {
    let dir = tempfile::tempdir().unwrap();
    // Control characters grow sixfold as JSON: the budget counts escaped bytes.
    let line = format!("x{}\n", "\u{1}".repeat(PREVIEW_BYTES));
    let content = line.repeat(MAX_LIMIT);
    let paths = tree(dir.path(), &[("ctl.txt", content.as_bytes())]);
    let value = reply(
        dir.path(),
        &paths,
        run(dir.path(), &paths, &matcher(query("x")), MAX_LIMIT),
        MAX_LIMIT,
        None,
    );
    assert!(serde_json::to_string(&value).unwrap().len() < REPLY_BUDGET + 64 * 1024);
    assert_eq!(value["stopped"], "size");
    assert_eq!(value["line_count"], MAX_LIMIT);
}

#[test]
fn a_line_end_pattern_finds_lines_ending_in_crlf() {
    let dir = tempfile::tempdir().unwrap();
    let paths = tree(
        dir.path(),
        &[("win.c", b"int a;\r\nint b;\r\n"), ("unix.c", b"int c;\n")],
    );
    let m = matcher(Query {
        regex: true,
        ..query(";$")
    });
    for raw in &paths {
        let Outcome::Hits(found) = search_file(dir.path(), raw, &m, 10) else {
            panic!("{}: no match", String::from_utf8_lossy(raw));
        };
        assert!(found
            .hits
            .iter()
            .all(|hit| hit.ranges[0][1] == hit.preview.len()));
    }
    let found = run(dir.path(), &paths, &m, 10);
    assert_eq!(found.files.values().map(|f| f.line_count).sum::<usize>(), 3);
}
