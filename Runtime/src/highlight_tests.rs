use super::*;
use std::path::Path;

fn spans(language: Language, text: &str) -> Vec<(String, Class)> {
    let h = highlight(language, text.as_bytes()).unwrap();
    assert!(!h.truncated);
    check_disjoint(&h);
    h.spans
        .iter()
        .map(|(s, e, c)| (text[*s..*e].to_owned(), *c))
        .collect()
}
fn check_disjoint(h: &Highlights) {
    for pair in h.spans.windows(2) {
        assert!(pair[0].0 < pair[0].1 && pair[0].1 <= pair[1].0, "{pair:?}");
    }
}
fn class_of(spans: &[(String, Class)], text: &str) -> Option<Class> {
    spans.iter().find(|(t, _)| t == text).map(|(_, c)| *c)
}

#[test]
fn every_language_compiles_its_query() {
    for language in LANGUAGES {
        let compiled = language.compiled().unwrap_or_else(|e| panic!("{e}"));
        assert!(compiled.query.pattern_count() > 0, "{language:?}");
        assert!(compiled.classes.iter().any(Option::is_some), "{language:?}");
    }
}

#[test]
fn languages_come_from_extensions() {
    for (path, language) in [
        ("a/b.js", Some(Language::JavaScript)),
        ("x.MJS", Some(Language::JavaScript)),
        ("x.cjs", Some(Language::JavaScript)),
        ("x.jsx", Some(Language::JavaScript)),
        ("x.ts", Some(Language::TypeScript)),
        ("x.mts", Some(Language::TypeScript)),
        ("x.cts", Some(Language::TypeScript)),
        ("x.tsx", Some(Language::Tsx)),
        ("x.html", Some(Language::Html)),
        ("x.htm", Some(Language::Html)),
        ("x.css", Some(Language::Css)),
        ("x.swift", Some(Language::Swift)),
        ("x.py", Some(Language::Python)),
        ("x.go", Some(Language::Go)),
        ("x.rs", Some(Language::Rust)),
        ("x.JSON", Some(Language::Json)),
        ("x.jsonc", Some(Language::Json)),
        ("Package.resolved", Some(Language::Json)),
        ("a/.prettierrc", Some(Language::Json)),
        ("x.md", Some(Language::Markdown)),
        ("x.yml", Some(Language::Yaml)),
        ("x.sh", Some(Language::Shell)),
        ("a/.zshrc", Some(Language::Shell)),
        ("Makefile", None),
        (".rs", None),
        (".json", None),
        ("dir.rs/file", None),
    ] {
        assert_eq!(Language::of_path(path.as_bytes()), language, "{path}");
    }
    for language in LANGUAGES {
        assert_eq!(Language::from_name(language.name()), Some(language));
    }
    assert_eq!(Language::from_name("cobol"), None);
}

#[test]
fn capture_names_map_to_classes() {
    for (name, class) in [
        ("keyword", Some(Class::Keyword)),
        ("keyword.function", Some(Class::Keyword)),
        ("string.special", Some(Class::String)),
        ("string.escape", Some(Class::Embedded)),
        ("escape", Some(Class::Embedded)),
        ("comment.documentation", Some(Class::Comment)),
        ("number.float", Some(Class::Number)),
        ("boolean", Some(Class::Constant)),
        ("constant.builtin", Some(Class::Constant)),
        ("function.method", Some(Class::Function)),
        ("constructor", Some(Class::Function)),
        ("type.builtin", Some(Class::Type)),
        ("property", Some(Class::Property)),
        ("variable.member", Some(Class::Property)),
        ("attribute", Some(Class::Attribute)),
        ("punctuation.bracket", Some(Class::Punctuation)),
        ("operator", Some(Class::Operator)),
        ("tag.error", Some(Class::Tag)),
        ("variable", Some(Class::Variable)),
        ("variable.parameter", Some(Class::Variable)),
        ("variable.builtin", Some(Class::Keyword)),
        ("embedded", Some(Class::Embedded)),
        ("spell", None),
        ("label", None),
        ("none", Some(Class::Variable)),
        ("string.special.key", Some(Class::Property)),
        ("text.title", Some(Class::Keyword)),
        ("text.emphasis", None),
    ] {
        assert_eq!(Class::of_capture(name), class, "{name}");
    }
}

#[test]
fn spans_pack_to_nine_bytes_each() {
    let codes: Vec<u8> = [
        Class::Keyword,
        Class::String,
        Class::Comment,
        Class::Number,
        Class::Function,
        Class::Type,
        Class::Constant,
        Class::Property,
        Class::Punctuation,
        Class::Operator,
        Class::Tag,
        Class::Attribute,
        Class::Variable,
        Class::Embedded,
    ]
    .iter()
    .map(|c| c.code())
    .collect();
    assert_eq!(codes, (0..14).collect::<Vec<u8>>());
    let h = Highlights {
        spans: vec![(3, 7, Class::Comment), (300, 70_000, Class::Embedded)],
        truncated: false,
    };
    let packed = STANDARD.decode(h.spans_base64()).unwrap();
    assert_eq!(
        packed,
        [
            3, 0, 0, 0, 7, 0, 0, 0, 2, //
            44, 1, 0, 0, 0x70, 0x11, 1, 0, 13,
        ]
    );
    assert_eq!(Highlights::default().spans_base64(), "");
}

#[test]
fn swift_snippet() {
    let text = "func foo() -> Int { return 1 } // c\n";
    let h = highlight(Language::Swift, text.as_bytes()).unwrap();
    check_disjoint(&h);
    let at = |offset: usize| {
        h.spans
            .iter()
            .find(|(s, e, _)| *s <= offset && offset < *e)
            .map(|(s, e, c)| (*s, *e, *c))
    };
    assert_eq!(at(0), Some((0, 4, Class::Keyword)));
    assert_eq!(at(5), Some((5, 8, Class::Function)));
    assert_eq!(at(14), Some((14, 17, Class::Type)));
    assert_eq!(at(20), Some((20, 26, Class::Keyword)));
    assert_eq!(at(27), Some((27, 28, Class::Number)));
    assert_eq!(at(31), Some((31, 35, Class::Comment)));
}

#[test]
fn javascript_and_jsx() {
    let s = spans(
        Language::JavaScript,
        "const a = \"x\"; // n\nfunction f() { return <div id=\"y\">{a}</div>; }\nconsole.log(42);\n",
    );
    assert_eq!(class_of(&s, "const"), Some(Class::Keyword));
    assert_eq!(class_of(&s, "\"x\""), Some(Class::String));
    assert_eq!(class_of(&s, "// n"), Some(Class::Comment));
    assert_eq!(class_of(&s, "f"), Some(Class::Function));
    assert_eq!(class_of(&s, "div"), Some(Class::Tag));
    assert_eq!(class_of(&s, "id"), Some(Class::Attribute));
    assert_eq!(class_of(&s, "42"), Some(Class::Number));
    // `#match?` and `#is-not? local` (holds): a builtin.
    assert_eq!(class_of(&s, "console"), Some(Class::Keyword));
    assert_eq!(class_of(&s, "log"), Some(Class::Function));
}

#[test]
fn typescript_layers_on_javascript() {
    let s = spans(
        Language::TypeScript,
        "interface P { name: string }\nconst p: P = { name: 'n' };\nfunction g(x: number): void {}\n",
    );
    assert_eq!(class_of(&s, "interface"), Some(Class::Keyword));
    assert_eq!(class_of(&s, "const"), Some(Class::Keyword));
    assert_eq!(class_of(&s, "string"), Some(Class::Type));
    assert_eq!(class_of(&s, "P"), Some(Class::Type));
    assert_eq!(class_of(&s, "'n'"), Some(Class::String));
    assert_eq!(class_of(&s, "g"), Some(Class::Function));
    let tsx = spans(
        Language::Tsx,
        "const e = <Foo bar={1} />; type T = number;\n",
    );
    assert_eq!(class_of(&tsx, "type"), Some(Class::Keyword));
    assert_eq!(class_of(&tsx, "bar"), Some(Class::Attribute));
    assert_eq!(class_of(&tsx, "number"), Some(Class::Type));
}

#[test]
fn html_css_python_go_rust() {
    let html = spans(Language::Html, "<!-- c --><p class=\"x\">t</p>\n");
    assert_eq!(class_of(&html, "<!-- c -->"), Some(Class::Comment));
    assert_eq!(class_of(&html, "p"), Some(Class::Tag));
    assert_eq!(class_of(&html, "class"), Some(Class::Attribute));
    let css = spans(
        Language::Css,
        "/* c */ .a > p { color: #fff; margin: 2px; }\n",
    );
    assert_eq!(class_of(&css, "/* c */"), Some(Class::Comment));
    assert_eq!(class_of(&css, "color"), Some(Class::Property));
    assert_eq!(class_of(&css, "p"), Some(Class::Tag));
    let py = spans(Language::Python, "def f(x):\n    return len(x) # c\n");
    assert_eq!(class_of(&py, "def"), Some(Class::Keyword));
    assert_eq!(class_of(&py, "f"), Some(Class::Function));
    assert_eq!(class_of(&py, "len"), Some(Class::Function));
    assert_eq!(class_of(&py, "# c"), Some(Class::Comment));
    let go = spans(Language::Go, "package m\nfunc F() int { return 7 } // c\n");
    assert_eq!(class_of(&go, "package"), Some(Class::Keyword));
    assert_eq!(class_of(&go, "F"), Some(Class::Function));
    assert_eq!(class_of(&go, "int"), Some(Class::Type));
    assert_eq!(class_of(&go, "7"), Some(Class::Number));
    let rs = spans(
        Language::Rust,
        "fn main() -> u8 { let s = \"é\"; 3 } // c\n",
    );
    assert_eq!(class_of(&rs, "fn"), Some(Class::Keyword));
    assert_eq!(class_of(&rs, "main"), Some(Class::Function));
    assert_eq!(class_of(&rs, "u8"), Some(Class::Type));
    assert_eq!(class_of(&rs, "\"é\""), Some(Class::String));
}

#[test]
fn json_yaml_and_shell() {
    let json = spans(
        Language::Json,
        "{ // c\n \"k\": [\"v\", 1.5, true, null, \"a\\n\"] }",
    );
    for (text, class) in [
        ("// c", Class::Comment),
        ("\"k\"", Class::Property),
        ("\"v\"", Class::String),
        ("1.5", Class::Number),
        ("true", Class::Constant),
        ("null", Class::Constant),
        ("\\n", Class::Embedded),
    ] {
        assert_eq!(class_of(&json, text), Some(class), "{text}: {json:?}");
    }
    let yaml = spans(
        Language::Yaml,
        "# c\non:\n  \"q\": 'x'\n  n: 3\n  ok: true\n  t: plain words\n",
    );
    for (text, class) in [
        ("# c", Class::Comment),
        ("on", Class::Property),
        ("\"q\"", Class::Property),
        ("'x'", Class::String),
        ("3", Class::Number),
        ("true", Class::Constant),
        ("plain words", Class::String),
    ] {
        assert_eq!(class_of(&yaml, text), Some(class), "{text}: {yaml:?}");
    }
    let shell = spans(
        Language::Shell,
        "#!/bin/sh\nif true; then echo 'x' -n; fi\nname=\"hi $USER\"\n",
    );
    for (text, class) in [
        ("#!/bin/sh", Class::Comment),
        ("if", Class::Keyword),
        ("echo", Class::Function),
        ("'x'", Class::String),
        ("-n", Class::Constant),
        ("name", Class::Property),
        ("USER", Class::Property),
    ] {
        assert_eq!(class_of(&shell, text), Some(class), "{text}: {shell:?}");
    }
}

#[test]
fn markdown_reads_blocks_then_their_text() {
    let text = "# Title `code`\n\nSome **bold** and [link](https://a.b).\n\n> quoted **over\n> two** lines\n\n```sh\nlet **x** = 1\n```\n\n| a |\n|---|\n| `cell` |\n";
    let found = spans(Language::Markdown, text);
    for (text, class) in [
        ("#", Class::Punctuation),
        ("Title ", Class::Keyword),
        ("code", Class::String),
        ("bold", Class::Type),
        ("link", Class::Function),
        ("https://a.b", Class::Property),
        // Read across the quote's marker on the next line, which stays one.
        ("over\n", Class::Type),
        ("two", Class::Type),
        // A fence's code stays plain, its marks unread.
        ("let **x** = 1\n", Class::Variable),
        ("cell", Class::String),
    ] {
        assert_eq!(class_of(&found, text), Some(class), "{text}: {found:?}");
    }
    check_disjoint(&highlight(Language::Markdown, text.as_bytes()).unwrap());
    // The other grammar's offsets count the byte-order mark too.
    let marked = format!("\u{feff}{text}");
    assert_eq!(spans(Language::Markdown, &marked), found);
    for odd in [
        "",
        "\n",
        "`",
        "**",
        "[a](",
        "|",
        "> ",
        "- \n  - **a",
        "```\n",
    ] {
        check_disjoint(&highlight(Language::Markdown, odd.as_bytes()).unwrap());
    }
}

#[test]
fn offsets_are_bytes_with_multibyte_text_and_a_bom() {
    let text = "let s = \"é🙂\" // ü\nlet n = 1\n";
    let h = highlight(Language::Swift, text.as_bytes()).unwrap();
    check_disjoint(&h);
    let string_start = text.find('"').unwrap();
    let string_end = text.rfind('"').unwrap() + 1;
    assert!(h.spans.contains(&(string_start, string_end, Class::String)));
    let comment = text.find("//").unwrap();
    assert!(h
        .spans
        .contains(&(comment, comment + "// ü".len(), Class::Comment)));
    let one = text.rfind('1').unwrap();
    assert!(h.spans.contains(&(one, one + 1, Class::Number)));
    // A byte-order mark shifts every offset by its three bytes.
    let with_bom = format!("\u{FEFF}{text}");
    let b = highlight(Language::Swift, with_bom.as_bytes()).unwrap();
    let shifted: Vec<_> = h.spans.iter().map(|(s, e, c)| (s + 3, e + 3, *c)).collect();
    assert_eq!(b.spans, shifted);
}

#[test]
fn innermost_wins_and_splits_the_outer() {
    let c = |start, end, pattern, class| Capture {
        start,
        end,
        pattern,
        order: 0,
        class,
    };
    let captures = vec![
        c(0, 10, 0, Class::String),
        c(3, 5, 0, Class::Embedded),
        // Same range: the later pattern wins (Go: the earlier).
        c(7, 8, 2, Class::Function),
        c(7, 8, 1, Class::Variable),
        c(12, 14, 0, Class::Number),
        c(14, 16, 0, Class::Number),
    ];
    let first = resolve(captures.clone(), false);
    assert!(first.spans.contains(&(7, 8, Class::Variable)));
    let h = resolve(captures, true);
    assert_eq!(
        h.spans,
        vec![
            (0, 3, Class::String),
            (3, 5, Class::Embedded),
            (5, 7, Class::String),
            (7, 8, Class::Function),
            (8, 10, Class::String),
            (12, 16, Class::Number),
        ]
    );
    // A JS template's substitution splits its string.
    let s = spans(Language::JavaScript, "const t = `a${b}c`;\n");
    assert_eq!(class_of(&s, "`a"), Some(Class::String));
    assert_eq!(class_of(&s, "c`"), Some(Class::String));
}

#[test]
fn spans_past_the_limit_are_cut() {
    let captures = (0..SPAN_LIMIT + 5)
        .map(|i| Capture {
            start: i * 2,
            end: i * 2 + 1,
            pattern: 0,
            order: i,
            class: Class::Number,
        })
        .collect();
    let h = resolve(captures, true);
    assert!(h.truncated);
    assert_eq!(h.spans.len(), SPAN_LIMIT);
}

#[test]
fn text_over_512_kib_gets_no_spans() {
    // Few spans per line: a keyword, a name, a number and a comment.
    let line = "let x = 1 // ............................................\n";
    let text = line.repeat(TEXT_LIMIT / line.len() + 1);
    assert!(text.len() > TEXT_LIMIT);
    assert_eq!(
        highlight(Language::Swift, text.as_bytes()).unwrap(),
        Highlights::incomplete()
    );
    let fits = &text[..TEXT_LIMIT - TEXT_LIMIT % line.len()];
    let h = highlight(Language::Swift, fits.as_bytes()).unwrap();
    assert!(!h.truncated && !h.spans.is_empty());
}

#[test]
fn a_stop_returns_no_spans() {
    let text = "func f() -> Int { return 1 }\n".repeat(4000);
    // Stopped at once: in parsing.
    let h = highlight_until(Language::Swift, text.as_bytes(), &|| true).unwrap();
    assert_eq!(h, Highlights::incomplete());
    // Stopped at the last check: in the query or after it.
    let calls = Cell::new(0usize);
    let counted = highlight_until(Language::Swift, text.as_bytes(), &|| {
        calls.set(calls.get() + 1);
        false
    })
    .unwrap();
    assert!(!counted.truncated && calls.get() > 1);
    let total = calls.get();
    let seen = Cell::new(0usize);
    let h = highlight_until(Language::Swift, text.as_bytes(), &|| {
        seen.set(seen.get() + 1);
        seen.get() >= total
    })
    .unwrap();
    assert_eq!(h, Highlights::incomplete());
}

/// HL0's timing check: 512 KiB of Swift (this repository's sources) and
/// of TypeScript (a generated module). `cargo test [--release] --
/// --ignored timing --nocapture`.
#[test]
#[ignore]
fn timing_512_kib() {
    fn fill(mut text: String) -> String {
        text.truncate(TEXT_LIMIT);
        let end = text.rfind('\n').map_or(0, |i| i + 1);
        text.truncate(end);
        text
    }
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let mut swift = String::new();
    for dir in [
        "Terminal/vendor/SwiftTerm/Sources/SwiftTerm",
        "Atlas/Views",
        "Atlas/Models",
    ] {
        let mut files: Vec<_> = std::fs::read_dir(root.join(dir))
            .unwrap()
            .filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| p.extension().is_some_and(|e| e == "swift"))
            .collect();
        files.sort();
        for file in files {
            swift.push_str(&std::fs::read_to_string(file).unwrap());
        }
    }
    let mut ts = String::new();
    let mut i = 0;
    while ts.len() < TEXT_LIMIT {
        ts.push_str(&TS_MODULE.replace("NAME", &format!("Item{i}")));
        i += 1;
    }
    for (language, text) in [
        (Language::Swift, fill(swift)),
        (Language::TypeScript, fill(ts)),
    ] {
        let _ = language.compiled().unwrap();
        let mut best = Duration::MAX;
        let mut result = Highlights::default();
        for _ in 0..3 {
            let start = Instant::now();
            result = highlight(language, text.as_bytes()).unwrap();
            best = best.min(start.elapsed());
        }
        let mut counts = std::collections::BTreeMap::new();
        for (_, _, class) in &result.spans {
            *counts.entry(class.name()).or_insert(0) += 1;
        }
        println!(
            "HL0 timing {:?}: {} bytes, {} spans (to byte {}), truncated {}, best of 3 {:.1} ms; {:?}",
            language,
            text.len(),
            result.spans.len(),
            result.spans.last().map_or(0, |s| s.1),
            result.truncated,
            best.as_secs_f64() * 1000.0,
            counts
        );
        // Only the span cap may cut it, never the time budget.
        assert!(!result.truncated || result.spans.len() == SPAN_LIMIT);
    }
}

const TS_MODULE: &str = r#"// A generated module for timing.
import { Store, type Listener } from "./store";

/** One record of NAME. */
export interface NAMERecord<T extends object = {}> {
  readonly id: string;
  name?: string;
  tags: Array<string>;
  meta: Record<string, T>;
}

export enum NAMEKind { Plain = 1, Rich = 2, Other = "other" }

export class NAMEService<T extends object> implements Listener<T> {
  private readonly items = new Map<string, NAMERecord<T>>();
  constructor(private store: Store<T>, public limit: number = 100) {}

  async load(id: string): Promise<NAMERecord<T> | undefined> {
    const cached = this.items.get(id);
    if (cached) return cached;
    const found = await this.store.get(`NAME/${id}`);
    for (let i = 0; i < this.limit; i += 1) {
      if (found?.tags[i] === "x" && i % 2 === 0) { break; }
    }
    return found ? { ...found, name: found.name ?? "none" } : undefined;
  }

  notify(value: T): void {
    console.log("NAME changed", value, 0x1f, 3.14, true, null);
  }
}

export const NAMEDefaults: Readonly<Partial<NAMERecord>> = Object.freeze({ tags: [] });
export type NAMEPredicate = (record: NAMERecord) => boolean;
export function isNAME(value: unknown): value is NAMERecord {
  return typeof value === "object" && value !== null && "id" in value;
}

"#;
