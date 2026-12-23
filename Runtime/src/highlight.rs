//! HL0: syntax highlight spans for a file's text, from the tree-sitter
//! grammars the map already links and four of its own, for JSON, Markdown,
//! YAML and shell (ED6; no `tree-sitter-highlight`: it isn't in the offline
//! registry). Each language's highlight query (the grammar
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
//! means: the later one for every language but Go and JSON (those queries list a
//! generic `(identifier) @variable` first and the specific patterns after
//! it, as current `tree-sitter-highlight` and Neovim resolve them); the
//! earlier one for Go, whose query lists its catch-all `(identifier)
//! @variable` last, and for JSON, whose key pattern comes before `(string)`.
//!
//! Markdown is two grammars: the blocks are parsed first, then each block's
//! inline text with the other one, whose spans nest in the block's. Code in
//! a fence stays plain (no injections).
use base64::{engine::general_purpose::STANDARD, Engine};
use std::{
    cell::Cell,
    ops::ControlFlow,
    sync::OnceLock,
    time::{Duration, Instant},
};
use tree_sitter::{
    ParseOptions, Parser, Query, QueryCursor, QueryCursorOptions, QueryCursorState,
    StreamingIterator, Tree,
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
    Json,
    Markdown,
    Yaml,
    Shell,
}

pub const LANGUAGES: [Language; 13] = [
    Language::JavaScript,
    Language::TypeScript,
    Language::Tsx,
    Language::Html,
    Language::Css,
    Language::Swift,
    Language::Python,
    Language::Go,
    Language::Rust,
    Language::Json,
    Language::Markdown,
    Language::Yaml,
    Language::Shell,
];

impl Language {
    /// The language of a path's extension (ASCII case ignored) or of its whole
    /// name (a shell's startup files, tools' JSON settings), if any.
    pub fn of_path(raw: &[u8]) -> Option<Self> {
        let name = raw.rsplit(|b| *b == b'/').next().unwrap_or(raw);
        match name {
            b".bashrc" | b".bash_profile" | b".bash_aliases" | b".zshrc" | b".zprofile"
            | b".zshenv" | b".zlogin" | b".profile" => return Some(Self::Shell),
            b".prettierrc" | b".eslintrc" | b".babelrc" | b".swcrc" => return Some(Self::Json),
            _ => {}
        }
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
            // Comments are read in every JSON file (tsconfig.json has them).
            "json" | "jsonc" | "webmanifest" | "resolved" => Self::Json,
            "md" | "markdown" => Self::Markdown,
            "yaml" | "yml" => Self::Yaml,
            "sh" | "bash" | "zsh" => Self::Shell,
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
            Self::Json => "json",
            Self::Markdown => "markdown",
            Self::Yaml => "yaml",
            Self::Shell => "shell",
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
            Self::Json => tree_sitter_json::LANGUAGE.into(),
            Self::Markdown => tree_sitter_md::LANGUAGE.into(),
            Self::Yaml => tree_sitter_yaml::LANGUAGE.into(),
            Self::Shell => tree_sitter_bash::LANGUAGE.into(),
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
            Self::Json => vec![tree_sitter_json::HIGHLIGHTS_QUERY],
            Self::Markdown => vec![tree_sitter_md::HIGHLIGHT_QUERY_BLOCK],
            Self::Yaml => vec![tree_sitter_yaml::HIGHLIGHTS_QUERY],
            Self::Shell => vec![tree_sitter_bash::HIGHLIGHT_QUERY],
        }
    }
    /// Whether, for one range, a later pattern beats an earlier one (see
    /// the module's note).
    fn later_pattern_wins(self) -> bool {
        !matches!(self, Self::Go | Self::Json)
    }
    fn index(self) -> usize {
        LANGUAGES.iter().position(|l| *l == self).unwrap_or(0)
    }
    /// The compiled query, built once per process.
    fn compiled(self) -> Result<&'static Compiled, &'static str> {
        static CACHE: [OnceLock<Result<Compiled, String>>; LANGUAGES.len()] =
            [const { OnceLock::new() }; LANGUAGES.len()];
        CACHE[self.index()]
            .get_or_init(|| {
                Compiled::new(
                    self.name(),
                    &self.grammar(),
                    &self.query_sources().join("\n"),
                )
            })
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
    pub fn from_code(code: u8) -> Option<Self> {
        const ALL: [Class; 14] = [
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
        ];
        ALL.get(code as usize).copied()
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
            // JSON's keys.
            "string.special.key" => return Some(Self::Property),
            // Markdown (ED6): its headings, code, links and bold text.
            "text.title" => return Some(Self::Keyword),
            "text.literal" => return Some(Self::String),
            "text.uri" => return Some(Self::Property),
            "text.reference" => return Some(Self::Function),
            "text.strong" => return Some(Self::Type),
            // Plain again inside something coloured (a fence's code): the app
            // draws a variable plain.
            "none" => return Some(Self::Variable),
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
    fn new(name: &str, grammar: &tree_sitter::Language, source: &str) -> Result<Self, String> {
        let mut query =
            Query::new(grammar, source).map_err(|e| format!("{name} highlight query: {e}"))?;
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
        self.pack(&mut packed);
        STANDARD.encode(packed)
    }
    pub fn pack(&self, packed: &mut Vec<u8>) {
        for (start, end, class) in &self.spans {
            // Text is at most 512 KiB, so offsets fit a u32.
            packed.extend_from_slice(&(*start as u32).to_le_bytes());
            packed.extend_from_slice(&(*end as u32).to_le_bytes());
            packed.push(class.code());
        }
    }
}

/// `text`'s spans, within the 2 s budget where the parser looks at the clock. Only for
/// the worker (`highlight_worker`), which survives what a hostile text does to it.
pub fn highlight(language: Language, text: &[u8]) -> Result<Highlights, &'static str> {
    let deadline = Instant::now() + TIME_BUDGET;
    highlight_until(language, text, &|| Instant::now() >= deadline)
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
    let mut captures: Vec<Capture> = Vec::new();
    let mut pass = Pass {
        source,
        skip,
        stop,
        captures: &mut captures,
    };
    let Some(tree) = pass.run(&language.grammar(), compiled, &[], 0)? else {
        return Ok(Highlights::incomplete());
    };
    if language == Language::Markdown && !pass.markdown_inline(&tree, compiled)? {
        return Ok(Highlights::incomplete());
    }
    if stop() {
        return Ok(Highlights::incomplete());
    }
    Ok(resolve(captures, language.later_pattern_wins()))
}

/// One grammar's reading of a text, its captures added to the others'.
struct Pass<'a> {
    source: &'a [u8],
    /// Bytes before `source` in the caller's text.
    skip: usize,
    stop: &'a dyn Fn() -> bool,
    captures: &'a mut Vec<Capture>,
}

impl Pass<'_> {
    /// Parses `ranges` of the text (all of it when empty) and collects what the
    /// query captures, its patterns counted from `first_pattern`. None: stopped,
    /// or more captures than are resolved.
    fn run(
        &mut self,
        grammar: &tree_sitter::Language,
        compiled: &Compiled,
        ranges: &[tree_sitter::Range],
        first_pattern: usize,
    ) -> Result<Option<Tree>, &'static str> {
        let mut parser = Parser::new();
        parser
            .set_language(grammar)
            .map_err(|_| "Highlight grammar is incompatible")?;
        self.parse(&mut parser, compiled, ranges, first_pattern)
    }

    fn parse(
        &mut self,
        parser: &mut Parser,
        compiled: &Compiled,
        ranges: &[tree_sitter::Range],
        first_pattern: usize,
    ) -> Result<Option<Tree>, &'static str> {
        parser
            .set_included_ranges(ranges)
            .map_err(|_| "Highlight ranges overlap")?;
        let (source, stop) = (self.source, self.stop);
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
            return Ok(None);
        };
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
                    self.captures.push(Capture {
                        start: range.start + self.skip,
                        end: range.end + self.skip,
                        pattern: first_pattern + found.pattern_index,
                        order: self.captures.len(),
                        class,
                    });
                }
                seen += 1;
                if self.captures.len() > CAPTURE_LIMIT || (seen.is_multiple_of(4096) && stop()) {
                    return Ok(None);
                }
            }
        }
        Ok((!stopped.get()).then_some(tree))
    }

    /// The inline text of each block (`inline`, a table's cells), read by
    /// Markdown's other grammar. False: stopped.
    fn markdown_inline(&mut self, blocks: &Tree, block: &Compiled) -> Result<bool, &'static str> {
        static INLINE: OnceLock<Result<Compiled, String>> = OnceLock::new();
        let grammar: tree_sitter::Language = tree_sitter_md::INLINE_LANGUAGE.into();
        let compiled = INLINE
            .get_or_init(|| {
                Compiled::new(
                    "markdown inline",
                    &grammar,
                    tree_sitter_md::HIGHLIGHT_QUERY_INLINE,
                )
            })
            .as_ref()
            .map_err(|e| e.as_str())?;
        let first_pattern = block.query.pattern_count();
        let mut parser = Parser::new();
        parser
            .set_language(&grammar)
            .map_err(|_| "Highlight grammar is incompatible")?;
        let mut cursor = blocks.walk();
        'walk: loop {
            let node = cursor.node();
            let inline = matches!(node.kind(), "inline" | "pipe_table_cell");
            if inline && !node.byte_range().is_empty() {
                // A short text ends before the parser looks at the clock itself.
                if (self.stop)() {
                    return Ok(false);
                }
                let ranges = inline_ranges(node);
                if !ranges.is_empty()
                    && self
                        .parse(&mut parser, compiled, &ranges, first_pattern)?
                        .is_none()
                {
                    return Ok(false);
                }
            }
            if !inline && cursor.goto_first_child() {
                continue;
            }
            while !cursor.goto_next_sibling() {
                if !cursor.goto_parent() {
                    break 'walk;
                }
            }
        }
        Ok(true)
    }
}

/// An inline node's own text: without its named children, the markers that
/// continue a quote or a list on its later lines. (Its unnamed ones are the
/// text's own punctuation.)
fn inline_ranges(node: tree_sitter::Node) -> Vec<tree_sitter::Range> {
    let whole = node.range();
    let mut ranges = Vec::new();
    let mut from = (whole.start_byte, whole.start_point);
    let mut cursor = node.walk();
    for child in node.named_children(&mut cursor) {
        let child = child.range();
        if child.start_byte > from.0 {
            ranges.push(tree_sitter::Range {
                start_byte: from.0,
                end_byte: child.start_byte,
                start_point: from.1,
                end_point: child.start_point,
            });
        }
        from = (child.end_byte, child.end_point);
    }
    if whole.end_byte > from.0 {
        ranges.push(tree_sitter::Range {
            start_byte: from.0,
            end_byte: whole.end_byte,
            start_point: from.1,
            end_point: whole.end_point,
        });
    }
    ranges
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
#[path = "highlight_tests.rs"]
mod tests;
