//! HL0: syntax highlight spans for a file's text, from the tree-sitter
//! grammars the map already links (no `tree-sitter-highlight`: it isn't in
//! the offline registry). Each language's highlight query (the grammar
//! crate's own `.scm` constant) runs through `tree_sitter::Query` and
//! `QueryCursor`; the crate evaluates the text predicates (`#eq?`,
//! `#match?`, `#any-of?` and their negations) itself. No injections and no
//! locals in v1: `#is-not? local` holds (nothing is a local, as in
//! `tree-sitter-highlight` without a locals query), and a pattern with any
//! other predicate this module doesn't evaluate is disabled.
//!
//! Spans are sorted, disjoint byte ranges with one class each. Where
//! captures nest, the innermost wins for its bytes and splits the outer.
//! One range captured by several patterns goes to the pattern its query
//! means: the later one for every language but Go (those queries list a
//! generic `(identifier) @variable` first and the specific patterns after
//! it, as current `tree-sitter-highlight` and Neovim resolve them); the
//! earlier one for Go, whose query lists its catch-all `(identifier)
//! @variable` last.
use base64::{engine::general_purpose::STANDARD, Engine};
use std::{
    cell::Cell,
    ops::ControlFlow,
    sync::OnceLock,
    time::{Duration, Instant},
};
use tree_sitter::{
    ParseOptions, Parser, Query, QueryCursor, QueryCursorOptions, QueryCursorState,
    StreamingIterator,
};

/// The most text highlighted; longer text gets no spans (truncated).
pub const TEXT_LIMIT: usize = 512 * 1024;
/// The most spans one reply holds; the rest are dropped (truncated).
pub const SPAN_LIMIT: usize = 100_000;
/// Parsing and querying together; past it, no spans (truncated).
const TIME_BUDGET: Duration = Duration::from_secs(2);
/// Captures collected before resolving them; past it, no spans (truncated).
/// Far above what 512 KiB of real code captures.
const CAPTURE_LIMIT: usize = 2_000_000;
/// One packed span: `start` and `end` as little-endian u32, then the class
/// code (docs/PROTOCOL.md "Highlighting (HL0)").
pub const SPAN_BYTES: usize = 9;
const UTF8_BOM: &[u8] = b"\xEF\xBB\xBF";

/// A highlighted language, chosen from a file's extension.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Language {
    JavaScript,
    TypeScript,
    Tsx,
    Html,
    Css,
    Swift,
    Python,
    Go,
    Rust,
}

pub const LANGUAGES: [Language; 9] = [
    Language::JavaScript,
    Language::TypeScript,
    Language::Tsx,
    Language::Html,
    Language::Css,
    Language::Swift,
    Language::Python,
    Language::Go,
    Language::Rust,
];

impl Language {
    /// The language of a path's extension (ASCII case ignored), if any.
    pub fn of_path(raw: &[u8]) -> Option<Self> {
        let name = raw.rsplit(|b| *b == b'/').next().unwrap_or(raw);
        let dot = name.iter().rposition(|b| *b == b'.')?;
        if dot == 0 {
            return None;
        }
        let extension = std::str::from_utf8(&name[dot + 1..]).ok()?;
        Some(match extension.to_ascii_lowercase().as_str() {
            "js" | "mjs" | "cjs" | "jsx" => Self::JavaScript,
            "ts" | "mts" | "cts" => Self::TypeScript,
            "tsx" => Self::Tsx,
            "html" | "htm" => Self::Html,
            "css" => Self::Css,
            "swift" => Self::Swift,
            "py" => Self::Python,
            "go" => Self::Go,
            "rs" => Self::Rust,
            _ => return None,
        })
    }
    /// The protocol's name for it (`language`).
    pub fn name(self) -> &'static str {
        match self {
            Self::JavaScript => "javascript",
            Self::TypeScript => "typescript",
            Self::Tsx => "tsx",
            Self::Html => "html",
            Self::Css => "css",
            Self::Swift => "swift",
            Self::Python => "python",
            Self::Go => "go",
            Self::Rust => "rust",
        }
    }
    pub fn from_name(name: &str) -> Option<Self> {
        LANGUAGES.into_iter().find(|l| l.name() == name)
    }
    fn grammar(self) -> tree_sitter::Language {
        match self {
            Self::JavaScript => tree_sitter_javascript::LANGUAGE.into(),
            Self::TypeScript => tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
            Self::Tsx => tree_sitter_typescript::LANGUAGE_TSX.into(),
            Self::Html => tree_sitter_html::LANGUAGE.into(),
            Self::Css => tree_sitter_css::LANGUAGE.into(),
            Self::Swift => tree_sitter_swift::LANGUAGE.into(),
            Self::Python => tree_sitter_python::LANGUAGE.into(),
            Self::Go => tree_sitter_go::LANGUAGE.into(),
            Self::Rust => tree_sitter_rust::LANGUAGE.into(),
        }
    }
    /// The query files, in order (a later pattern wins a tie). TypeScript
    /// layers its own patterns over JavaScript's, as the grammar's
    /// `tree-sitter.json` lists them; the JSX patterns need JSX nodes, so
    /// only JavaScript (whose grammar parses JSX) and TSX take them.
    fn query_sources(self) -> Vec<&'static str> {
        use tree_sitter_javascript::{HIGHLIGHT_QUERY as JS, JSX_HIGHLIGHT_QUERY as JSX};
        use tree_sitter_typescript::HIGHLIGHTS_QUERY as TS;
        match self {
            Self::JavaScript => vec![JS, JSX],
            Self::TypeScript => vec![JS, TS],
            Self::Tsx => vec![JS, JSX, TS],
            Self::Html => vec![tree_sitter_html::HIGHLIGHTS_QUERY],
            Self::Css => vec![tree_sitter_css::HIGHLIGHTS_QUERY],
            Self::Swift => vec![tree_sitter_swift::HIGHLIGHTS_QUERY],
            Self::Python => vec![tree_sitter_python::HIGHLIGHTS_QUERY],
            Self::Go => vec![tree_sitter_go::HIGHLIGHTS_QUERY],
            Self::Rust => vec![tree_sitter_rust::HIGHLIGHTS_QUERY],
        }
    }
    /// Whether, for one range, a later pattern beats an earlier one (see
    /// the module's note).
    fn later_pattern_wins(self) -> bool {
        !matches!(self, Self::Go)
    }
    fn index(self) -> usize {
        LANGUAGES.iter().position(|l| *l == self).unwrap_or(0)
    }
    /// The compiled query, built once per process.
    fn compiled(self) -> Result<&'static Compiled, &'static str> {
        static CACHE: [OnceLock<Result<Compiled, String>>; 9] = [const { OnceLock::new() }; 9];
        CACHE[self.index()]
            .get_or_init(|| Compiled::new(self))
            .as_ref()
            .map_err(|e| e.as_str())
    }
}

/// What a span is drawn as. The app's palette maps each to a colour.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Class {
    Keyword,
    String,
    Comment,
    Number,
    Function,
    Type,
    Constant,
    Property,
    Punctuation,
    Operator,
    Tag,
    Attribute,
    Variable,
    Embedded,
}

impl Class {
    /// The wire code of a packed span; the order of `HighlightClass` in Core.
    pub fn code(self) -> u8 {
        match self {
            Self::Keyword => 0,
            Self::String => 1,
            Self::Comment => 2,
            Self::Number => 3,
            Self::Function => 4,
            Self::Type => 5,
            Self::Constant => 6,
            Self::Property => 7,
            Self::Punctuation => 8,
            Self::Operator => 9,
            Self::Tag => 10,
            Self::Attribute => 11,
            Self::Variable => 12,
            Self::Embedded => 13,
        }
    }
    /// The class's name in docs/PROTOCOL.md (tests and measurements).
    #[cfg(test)]
    pub fn name(self) -> &'static str {
        match self {
            Self::Keyword => "keyword",
            Self::String => "string",
            Self::Comment => "comment",
            Self::Number => "number",
            Self::Function => "function",
            Self::Type => "type",
            Self::Constant => "constant",
            Self::Property => "property",
            Self::Punctuation => "punctuation",
            Self::Operator => "operator",
            Self::Tag => "tag",
            Self::Attribute => "attribute",
            Self::Variable => "variable",
            Self::Embedded => "embedded",
        }
    }
    /// The class a capture name maps to (docs/PROTOCOL.md "Highlighting
    /// (HL0)"); none for a name that colours nothing (`@spell`, `@label`,
    /// anything unknown).
    pub fn of_capture(name: &str) -> Option<Self> {
        match name {
            // `self`, `this`, `super`, JS's `console`/`window`.
            "variable.builtin" => return Some(Self::Keyword),
            "variable.member" => return Some(Self::Property),
            "string.escape" | "string.special.escape" => return Some(Self::Embedded),
            // Swift's `_` pattern.
            "character.special" => return Some(Self::Keyword),
            _ => {}
        }
        Some(match name.split('.').next().unwrap_or(name) {
            "keyword" | "conditional" | "repeat" | "include" | "exception" => Self::Keyword,
            "string" | "character" => Self::String,
            "comment" => Self::Comment,
            "number" | "float" => Self::Number,
            "boolean" | "constant" => Self::Constant,
            "function" | "method" | "constructor" => Self::Function,
            "type" | "module" | "namespace" => Self::Type,
            "property" | "field" => Self::Property,
            "attribute" => Self::Attribute,
            "punctuation" => Self::Punctuation,
            "operator" => Self::Operator,
            "tag" => Self::Tag,
            "variable" => Self::Variable,
            "embedded" | "escape" => Self::Embedded,
            _ => return None,
        })
    }
}

struct Compiled {
    query: Query,
    /// Per capture index.
    classes: Vec<Option<Class>>,
}

impl Compiled {
    fn new(language: Language) -> Result<Self, String> {
        let source = language.query_sources().join("\n");
        let mut query = Query::new(&language.grammar(), &source)
            .map_err(|e| format!("{} highlight query: {e}", language.name()))?;
        for pattern in 0..query.pattern_count() {
            // `#is-not? local` holds without a locals query; any other
            // property or unknown predicate can't be evaluated here, so its
            // pattern colours nothing rather than something wrong.
            let unknown_property = query
                .property_predicates(pattern)
                .iter()
                .any(|(property, positive)| *positive || &*property.key != "local");
            if unknown_property || !query.general_predicates(pattern).is_empty() {
                query.disable_pattern(pattern);
            }
        }
        let classes = query
            .capture_names()
            .iter()
            .map(|name| Class::of_capture(name))
            .collect();
        Ok(Self { query, classes })
    }
}

/// One file's spans: `(start, end, class)` byte offsets, sorted, disjoint.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Highlights {
    pub spans: Vec<(usize, usize, Class)>,
    /// Some or all of the text has no spans: too long, past the time
    /// budget, or more spans than one reply holds.
    pub truncated: bool,
}

impl Highlights {
    /// No spans: the text isn't (wholly) highlighted.
    pub fn incomplete() -> Self {
        Self {
            spans: Vec::new(),
            truncated: true,
        }
    }
    /// The spans packed (`SPAN_BYTES` each) and base64-encoded: one JSON
    /// string the app frames and parses cheaply, instead of 100,000 arrays.
    pub fn spans_base64(&self) -> String {
        let mut packed = Vec::with_capacity(self.spans.len() * SPAN_BYTES);
        for (start, end, class) in &self.spans {
            // Text is at most 512 KiB, so offsets fit a u32.
            packed.extend_from_slice(&(*start as u32).to_le_bytes());
            packed.extend_from_slice(&(*end as u32).to_le_bytes());
            packed.push(class.code());
        }
        STANDARD.encode(packed)
    }
}

/// `text`'s spans, within the 2 s budget, stopping early when the
/// inspection is cancelled (runtime shutdown).
pub fn highlight(language: Language, text: &[u8]) -> Result<Highlights, &'static str> {
    let deadline = Instant::now() + TIME_BUDGET;
    let calls = Cell::new(0u32);
    let stop = || {
        let n = calls.get().wrapping_add(1);
        calls.set(n);
        Instant::now() >= deadline
            || (n.is_multiple_of(64) && crate::inspection::check_cancelled().is_err())
    };
    highlight_until(language, text, &stop)
}

/// `highlight`, stopping (no spans, truncated) once `stop` says so.
fn highlight_until(
    language: Language,
    text: &[u8],
    stop: &dyn Fn() -> bool,
) -> Result<Highlights, &'static str> {
    let compiled = language.compiled()?;
    if text.len() > TEXT_LIMIT {
        return Ok(Highlights::incomplete());
    }
    // Offsets stay in the caller's bytes; a UTF-8 byte-order mark isn't
    // parsed (grammars read it as an error before the first token).
    let skip = if text.starts_with(UTF8_BOM) {
        UTF8_BOM.len()
    } else {
        0
    };
    let source = &text[skip..];
    let mut parser = Parser::new();
    parser
        .set_language(&language.grammar())
        .map_err(|_| "Highlight grammar is incompatible")?;
    let stopped = Cell::new(false);
    let check = || {
        if stop() {
            stopped.set(true);
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let mut parse_progress = |_: &tree_sitter::ParseState| check();
    let mut input = |offset: usize, _: tree_sitter::Point| source.get(offset..).unwrap_or(&[]);
    let Some(tree) = parser.parse_with_options(
        &mut input,
        None,
        Some(ParseOptions::new().progress_callback(&mut parse_progress)),
    ) else {
        return Ok(Highlights::incomplete());
    };
    let mut captures: Vec<Capture> = Vec::new();
    {
        let mut cursor = QueryCursor::new();
        let mut query_progress = |_: &QueryCursorState| check();
        let mut matches = cursor.matches_with_options(
            &compiled.query,
            tree.root_node(),
            source,
            QueryCursorOptions::new().progress_callback(&mut query_progress),
        );
        let mut seen = 0usize;
        while let Some(found) = matches.next() {
            for capture in found.captures {
                let Some(class) = compiled.classes[capture.index as usize] else {
                    continue;
                };
                let range = capture.node.byte_range();
                if range.is_empty() {
                    continue;
                }
                captures.push(Capture {
                    start: range.start + skip,
                    end: range.end + skip,
                    pattern: found.pattern_index,
                    order: captures.len(),
                    class,
                });
            }
            seen += 1;
            if captures.len() > CAPTURE_LIMIT || (seen.is_multiple_of(4096) && stop()) {
                return Ok(Highlights::incomplete());
            }
        }
    }
    if stopped.get() || stop() {
        return Ok(Highlights::incomplete());
    }
    Ok(resolve(captures, language.later_pattern_wins()))
}

#[derive(Clone, Copy, Debug)]
struct Capture {
    start: usize,
    end: usize,
    pattern: usize,
    order: usize,
    class: Class,
}

/// Disjoint spans from nested captures: the innermost wins its bytes; one
/// range captured more than once goes to the later pattern (the earlier
/// with `later_wins` false), then the later capture. Captures from a tree
/// nest or are disjoint; one that crosses an enclosing capture's end
/// (never seen) is cut there.
fn resolve(mut captures: Vec<Capture>, later_wins: bool) -> Highlights {
    // Sorted outermost first; for one range, the winner last (innermost).
    captures.sort_unstable_by(|a, b| {
        let pattern = if later_wins {
            a.pattern.cmp(&b.pattern)
        } else {
            b.pattern.cmp(&a.pattern)
        };
        a.start
            .cmp(&b.start)
            .then(b.end.cmp(&a.end))
            .then(pattern)
            .then(a.order.cmp(&b.order))
    });
    let mut out = Highlights::default();
    let emit = |start: usize, end: usize, class: Class, out: &mut Highlights| {
        if end <= start {
            return;
        }
        if let Some(last) = out.spans.last_mut() {
            if last.1 == start && last.2 == class {
                last.1 = end;
                return;
            }
        }
        out.spans.push((start, end, class));
    };
    // Open captures, outermost first; `pos`: bytes before it are emitted.
    let mut stack: Vec<Capture> = Vec::new();
    let mut pos = 0usize;
    for mut capture in captures {
        while let Some(top) = stack.last() {
            if top.end > capture.start {
                break;
            }
            emit(pos.max(top.start), top.end, top.class, &mut out);
            pos = pos.max(top.end);
            stack.pop();
        }
        if let Some(top) = stack.last() {
            emit(pos.max(top.start), capture.start, top.class, &mut out);
            capture.end = capture.end.min(top.end);
        }
        pos = pos.max(capture.start);
        if capture.end <= pos {
            continue;
        }
        stack.push(capture);
    }
    while let Some(top) = stack.pop() {
        emit(pos.max(top.start), top.end, top.class, &mut out);
        pos = pos.max(top.end);
    }
    if out.spans.len() > SPAN_LIMIT {
        out.spans.truncate(SPAN_LIMIT);
        out.truncated = true;
    }
    out
}

#[cfg(test)]
mod tests {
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
            ("x.md", None),
            ("Makefile", None),
            (".rs", None),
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
            ("none", None),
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
}
