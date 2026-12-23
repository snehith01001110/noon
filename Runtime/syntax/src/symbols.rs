//! LM10: a file's definitions, from each grammar's bundled `tags.scm`
//! (`@definition.<kind>` around a `@name`): JavaScript, TypeScript and TSX,
//! Python, Go, Rust and Swift.
//!
//! A definition's range is the nearest node above its name that declares
//! something (a `*_declaration`, `*_definition`, `*_item`, `*_signature`,
//! `*_spec`, a method or a class), within the captured one. Swift's query
//! captures a whole class around each method's name. Its digest is a
//! SHA-256 of that range's bytes without the definitions inside it, so a
//! class whose method changed keeps its own digest.
//!
//! LM10a review: only the queries' definition patterns run, without their
//! doc-comment parts (`(comment)* @doc .`, quadratic in a run of comments),
//! and a file's parse and query stop at `FILE_TIME`.
use sha2::{Digest, Sha256};
use std::ops::ControlFlow;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tree_sitter::{Node, Parser, Query, QueryCursor, QueryCursorOptions, StreamingIterator};

/// The largest file read for symbols.
pub const MAX_BYTES: usize = 1024 * 1024;
/// Definitions one file keeps at most.
pub const MAX_SYMBOLS: usize = 5_000;
/// One file's parse and query together, at most.
pub const FILE_TIME: Duration = Duration::from_secs(2);
/// The version of this extraction: a stored file's symbols are made again
/// when it moves.
/// 3 (CO6 review): containers, and JavaScript constructors.
/// 4 (KB4): what the grammars' queries leave out (`JS_MORE` and the others),
/// and not Swift's and Kotlin's variables inside functions.
pub const VERSION: &str = "symbols-4";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Language {
    JavaScript,
    TypeScript,
    Tsx,
    Python,
    Go,
    Rust,
    Swift,
    Java,
    Kotlin,
}

/// N8: Kotlin's definitions (the grammar ships no tags query): classes,
/// interfaces and enums (`class_declaration`), objects, functions,
/// properties, type aliases and enum entries.
const KOTLIN_TAGS: &str = r#"
(class_declaration name: (identifier) @name) @definition.class
(object_declaration name: (identifier) @name) @definition.class
(function_declaration name: (identifier) @name) @definition.function
(property_declaration (variable_declaration (identifier) @name)) @definition.field
(type_alias type: (identifier) @name) @definition.type
(enum_entry (identifier) @name) @definition.constant
"#;

/// N7: Java's definitions. The grammar's own tags query names classes,
/// interfaces and methods only; this adds enums, records, annotation types,
/// constructors, fields and enum constants.
const JAVA_TAGS: &str = r#"
(class_declaration name: (identifier) @name) @definition.class
(interface_declaration name: (identifier) @name) @definition.interface
(enum_declaration name: (identifier) @name) @definition.enum
(record_declaration name: (identifier) @name) @definition.class
(annotation_type_declaration name: (identifier) @name) @definition.interface
(method_declaration name: (identifier) @name) @definition.method
(constructor_declaration name: (identifier) @name) @definition.method
(field_declaration declarator: (variable_declarator name: (identifier) @name)) @definition.field
(enum_constant name: (identifier) @name) @definition.constant
"#;

/// KB4: definitions the grammars' own tags queries leave out: a file's
/// top-level constants and variables, type aliases and enums.
const JS_MORE: &str = r#"
(program (lexical_declaration (variable_declarator name: (identifier) @name) @definition.constant))
(program (variable_declaration (variable_declarator name: (identifier) @name) @definition.variable))
(program (export_statement (lexical_declaration (variable_declarator name: (identifier) @name) @definition.constant)))
(program (export_statement (variable_declaration (variable_declarator name: (identifier) @name) @definition.variable)))
"#;
const TS_MORE: &str = r#"
(type_alias_declaration name: (type_identifier) @name) @definition.type
(enum_declaration name: (identifier) @name) @definition.enum
(program (ambient_declaration (lexical_declaration (variable_declarator name: (identifier) @name) @definition.constant)))
"#;
const GO_MORE: &str = r#"
(source_file (const_declaration (const_spec name: (identifier) @name) @definition.constant))
(source_file (var_declaration (var_spec name: (identifier) @name) @definition.variable))
(source_file (var_declaration (var_spec_list (var_spec name: (identifier) @name) @definition.variable)))
"#;
const RUST_MORE: &str = r#"
(const_item name: (identifier) @name) @definition.constant
(static_item name: (identifier) @name) @definition.constant
"#;
const SWIFT_MORE: &str = r#"
(typealias_declaration name: (type_identifier) @name) @definition.type
"#;

impl Language {
    /// The language a path's extension names, if one has symbols.
    pub fn of(path: &[u8]) -> Option<Language> {
        use crate::filetypes::FileType;
        Some(match FileType::of(path)? {
            FileType::JavaScript => Language::JavaScript,
            FileType::TypeScript => Language::TypeScript,
            FileType::Tsx => Language::Tsx,
            FileType::Python | FileType::PythonStub => Language::Python,
            FileType::Go => Language::Go,
            FileType::Rust => Language::Rust,
            FileType::Swift => Language::Swift,
            FileType::Java => Language::Java,
            FileType::Kotlin => Language::Kotlin,
            _ => return None,
        })
    }

    fn grammar(self) -> tree_sitter::Language {
        match self {
            Language::JavaScript => tree_sitter_javascript::LANGUAGE.into(),
            Language::TypeScript => tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
            Language::Tsx => tree_sitter_typescript::LANGUAGE_TSX.into(),
            Language::Python => tree_sitter_python::LANGUAGE.into(),
            Language::Go => tree_sitter_go::LANGUAGE.into(),
            Language::Rust => tree_sitter_rust::LANGUAGE.into(),
            Language::Swift => tree_sitter_swift::LANGUAGE.into(),
            Language::Java => tree_sitter_java::LANGUAGE.into(),
            Language::Kotlin => tree_sitter_kotlin_ng::LANGUAGE.into(),
        }
    }

    /// The tags query, without its doc-comment parts, and what it leaves out:
    /// TypeScript's extends JavaScript's.
    fn tags(self) -> String {
        let parts: &[&str] = match self {
            Language::JavaScript => &[tree_sitter_javascript::TAGS_QUERY, JS_MORE],
            Language::TypeScript | Language::Tsx => &[
                tree_sitter_javascript::TAGS_QUERY,
                tree_sitter_typescript::TAGS_QUERY,
                JS_MORE,
                TS_MORE,
            ],
            Language::Python => &[tree_sitter_python::TAGS_QUERY],
            Language::Go => &[tree_sitter_go::TAGS_QUERY, GO_MORE],
            Language::Rust => &[tree_sitter_rust::TAGS_QUERY, RUST_MORE],
            Language::Swift => &[tree_sitter_swift::TAGS_QUERY, SWIFT_MORE],
            Language::Java => &[JAVA_TAGS],
            Language::Kotlin => &[KOTLIN_TAGS],
        };
        without_docs(&parts.join("\n"))
    }

    /// The compiled query, once a process, with only its definition patterns
    /// enabled; None when it doesn't compile.
    fn query(self) -> Option<&'static Query> {
        static QUERIES: [OnceLock<Option<Query>>; 9] = [
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
        ];
        QUERIES[self as usize]
            .get_or_init(|| {
                let source = self.tags();
                let mut query = Query::new(&self.grammar(), &source).ok()?;
                for pattern in 0..query.pattern_count() {
                    let text = source
                        .get(
                            query.start_byte_for_pattern(pattern)
                                ..query.end_byte_for_pattern(pattern),
                        )
                        .unwrap_or_default();
                    if !text.contains("@definition.") {
                        query.disable_pattern(pattern);
                    }
                }
                Some(query)
            })
            .as_ref()
    }
}

/// A tags query without `(comment)* @doc .` and the predicates on `@doc`.
fn without_docs(query: &str) -> String {
    let mut out = String::with_capacity(query.len());
    let mut after_doc = false;
    for line in query.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('(') && trimmed.contains("comment)") && trimmed.ends_with("@doc") {
            after_doc = true;
            continue;
        }
        if std::mem::take(&mut after_doc) && trimmed == "." {
            continue;
        }
        if trimmed.starts_with("(#") && trimmed.contains("@doc") {
            continue;
        }
        // CO6 review: a JavaScript constructor is a definition too.
        if trimmed == "(#not-eq? @name \"constructor\")" {
            continue;
        }
        out.push_str(line);
        out.push('\n');
    }
    out
}

/// One definition.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Symbol {
    pub name: String,
    /// CO6 review: what it is defined in, outermost first and joined by `.`:
    /// enclosing named declarations (a class, a function, a module, a trait),
    /// a Rust `impl`'s type (`<Foo as Display>` for a trait's), a Go method's
    /// receiver type, a Swift extension's type. None at a file's top level.
    pub container: Option<String>,
    /// The capture's kind: `function`, `method`, `class`, `interface`,
    /// `module`, `type`, `macro`, `constant`…
    pub kind: String,
    /// 1-based, the first and last line of its range.
    pub line: u32,
    pub end_line: u32,
    /// `sha256:` of its range's bytes, without the definitions inside it.
    pub digest: String,
}

/// Why a file's definitions are limited.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Limit {
    /// Over `MAX_BYTES`: none.
    TooLarge,
    /// Past `FILE_TIME`: none.
    Time,
    /// The first `MAX_SYMBOLS` only.
    TooMany,
    /// The extraction failed (a panic): none.
    Failed,
    /// Not a regular file (a link, a special file): none.
    NotAFile,
}

impl Limit {
    pub fn as_str(self) -> &'static str {
        match self {
            Limit::TooLarge => "too_large",
            Limit::Time => "time",
            Limit::TooMany => "too_many",
            Limit::Failed => "failed",
            Limit::NotAFile => "not_a_file",
        }
    }
}

/// A file's definitions in source order, and what limited them.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Definitions {
    pub symbols: Vec<Symbol>,
    pub limit: Option<Limit>,
}

impl Definitions {
    pub fn limited(limit: Limit) -> Definitions {
        Definitions {
            symbols: Vec::new(),
            limit: Some(limit),
        }
    }
}

fn declares(kind: &str) -> bool {
    [
        "_declaration",
        "_definition",
        "_item",
        "_signature",
        "_spec",
    ]
    .iter()
    .any(|suffix| kind.ends_with(suffix))
        || matches!(
            kind,
            "method" | "class" | "function" | "arrow_function" | "function_expression"
        )
}

/// KB4 review: whether a definition is a function's own (Swift's and Kotlin's
/// queries take every `let` and `val`): it isn't one other code can mean, and
/// its function's digest covers it.
fn is_local(node: Node<'_>) -> bool {
    let mut at = node.parent();
    while let Some(ancestor) = at {
        match ancestor.kind() {
            "class_body" | "enum_class_body" | "protocol_body" | "source_file" => return false,
            "statements" | "function_body" | "block" | "lambda_literal" => return true,
            _ => at = ancestor.parent(),
        }
    }
    false
}

/// The node a definition's name declares: the nearest declaring node above
/// it, within `outer` (the capture), else `outer`.
fn declared<'a>(name: Node<'a>, outer: Node<'a>) -> Node<'a> {
    let mut node = name;
    while let Some(parent) = node.parent() {
        if parent.id() == outer.id() {
            return outer;
        }
        if declares(parent.kind()) {
            return parent;
        }
        node = parent;
    }
    outer
}

/// A node's `field` text, if it has one.
fn field_text(node: Node<'_>, field: &str, source: &[u8]) -> Option<String> {
    let child = node.child_by_field_name(field)?;
    child
        .utf8_text(source)
        .ok()
        .map(|text| text.split_whitespace().collect::<Vec<_>>().join(" "))
}

/// A Go receiver's type without pointer and type arguments (`*T[K]` is `T`).
fn receiver_type(method: Node<'_>, source: &[u8]) -> Option<String> {
    let receiver = method.child_by_field_name("receiver")?;
    let mut cursor = receiver.walk();
    let parameter = receiver
        .named_children(&mut cursor)
        .find(|n| n.kind() == "parameter_declaration")?;
    let text = field_text(parameter, "type", source)?;
    let text = text.trim_start_matches('*');
    Some(text.split('[').next().unwrap_or(text).trim().to_owned())
}

/// What a definition's node is defined in (`Symbol::container`).
fn container_of(node: Node<'_>, source: &[u8]) -> Option<String> {
    let mut parts: Vec<String> = Vec::new();
    if node.kind() == "method_declaration" {
        // Go: the receiver is the method's container.
        if let Some(receiver) = receiver_type(node, source) {
            parts.push(receiver);
        }
    }
    let mut at = node.parent();
    while let Some(ancestor) = at {
        let kind = ancestor.kind();
        let part = if kind == "impl_item" {
            match (
                field_text(ancestor, "type", source),
                field_text(ancestor, "trait", source),
            ) {
                (Some(ty), Some(tr)) => Some(format!("<{ty} as {tr}>")),
                (Some(ty), None) => Some(ty),
                _ => None,
            }
        } else if declares(kind) || matches!(kind, "class_body" | "mod_item" | "trait_item") {
            field_text(ancestor, "name", source)
        } else {
            None
        };
        if let Some(part) = part.filter(|p| !p.is_empty()) {
            parts.push(part);
        }
        at = ancestor.parent();
    }
    parts.reverse();
    (!parts.is_empty()).then(|| parts.join("."))
}

/// How precisely a kind names a definition two patterns match: a constant that
/// holds a function is a function; Swift's and Rust's methods are also
/// functions, Go's structs also types.
fn precision(kind: &str) -> u8 {
    match kind {
        "constant" | "variable" => 0,
        "function" | "type" => 1,
        _ => 2,
    }
}

/// A file's definitions in source order: none for a file too large, past the
/// time limit, or that fails; at most `MAX_SYMBOLS`. A definition two
/// patterns match (one name and start) is kept once, by its more precise kind.
pub fn definitions(language: Language, source: &[u8]) -> Definitions {
    if source.len() > MAX_BYTES {
        return Definitions::limited(Limit::TooLarge);
    }
    let deadline = Instant::now() + FILE_TIME;
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        extract(language, source, deadline)
    }))
    .unwrap_or_else(|_| Definitions::limited(Limit::Failed))
}

fn extract(language: Language, source: &[u8], deadline: Instant) -> Definitions {
    // N8 review: Kotlin's scanner loops forever on a file ending inside an
    // annotation with no final whitespace; it always reads a final newline.
    let padded;
    let source = if language == Language::Kotlin && !source.ends_with(b"\n") {
        padded = [source, b"\n"].concat();
        padded.as_slice()
    } else {
        source
    };
    let Some(query) = language.query() else {
        return Definitions::limited(Limit::Failed);
    };
    let mut parser = Parser::new();
    if parser.set_language(&language.grammar()).is_err() {
        return Definitions::limited(Limit::Failed);
    }
    let mut parse_progress = |_: &tree_sitter::ParseState| {
        if Instant::now() >= deadline {
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let Some(tree) = crate::stall::parse(&mut parser, source, &mut parse_progress) else {
        return Definitions::limited(Limit::Time);
    };
    let late = std::cell::Cell::new(false);
    let mut query_progress = |_: &tree_sitter::QueryCursorState| {
        if Instant::now() >= deadline {
            late.set(true);
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let names = query.capture_names();
    let mut cursor = QueryCursor::new();
    let mut matches = cursor.matches_with_options(
        query,
        tree.root_node(),
        source,
        QueryCursorOptions::new().progress_callback(&mut query_progress),
    );
    // Each kept definition's range, by its name and start.
    let mut found: Vec<(Symbol, usize, usize)> = Vec::new();
    let mut at: std::collections::HashMap<(String, usize), usize> = Default::default();
    let mut limit = None;
    while let Some(m) = matches.next() {
        if Instant::now() >= deadline {
            late.set(true);
            break;
        }
        let mut name = None;
        let mut definition = None;
        for capture in m.captures {
            let capture_name = names[capture.index as usize];
            if capture_name == "name" {
                name = Some(capture.node);
            } else if let Some(kind) = capture_name.strip_prefix("definition.") {
                definition = Some((kind, capture.node));
            }
        }
        let (Some(name), Some((kind, outer))) = (name, definition) else {
            continue;
        };
        let Ok(text) = name.utf8_text(source) else {
            continue;
        };
        let node = declared(name, outer);
        if matches!(language, Language::Swift | Language::Kotlin)
            && matches!(kind, "property" | "field")
            && is_local(node)
        {
            continue;
        }
        if let Some(&i) = at.get(&(text.to_owned(), node.start_byte())) {
            if precision(kind) > precision(&found[i].0.kind) {
                found[i].0.kind = kind.to_owned();
            }
            continue;
        }
        if found.len() >= MAX_SYMBOLS {
            limit = Some(Limit::TooMany);
            break;
        }
        at.insert((text.to_owned(), node.start_byte()), found.len());
        found.push((
            Symbol {
                name: text.to_owned(),
                container: container_of(node, source),
                kind: kind.to_owned(),
                line: node.start_position().row as u32 + 1,
                end_line: node.end_position().row as u32 + 1,
                digest: String::new(),
            },
            node.start_byte(),
            node.end_byte(),
        ));
    }
    drop(matches);
    if late.get() {
        return Definitions::limited(Limit::Time);
    }
    // Each definition's digest leaves out the definitions inside it (their
    // own text has their own digests).
    found.sort_by(|a, b| (a.1, std::cmp::Reverse(a.2)).cmp(&(b.1, std::cmp::Reverse(b.2))));
    let ranges: Vec<(usize, usize)> = found.iter().map(|f| (f.1, f.2)).collect();
    for (i, (symbol, start, end)) in found.iter_mut().enumerate() {
        let mut hasher = Sha256::new();
        let mut at = *start;
        for &(inner_start, inner_end) in &ranges[i + 1..] {
            if inner_start >= *end {
                break;
            }
            if inner_start < at || inner_end > *end || (inner_start, inner_end) == (*start, *end) {
                // Inside one already left out, or not inside this one.
                continue;
            }
            hasher.update(&source[at..inner_start]);
            hasher.update(b"\0");
            at = inner_end;
        }
        hasher.update(&source[at..*end]);
        symbol.digest = format!("sha256:{:x}", hasher.finalize());
    }
    let mut symbols: Vec<Symbol> = found.into_iter().map(|f| f.0).collect();
    symbols.sort_by(|a, b| (a.line, &a.name, &a.kind).cmp(&(b.line, &b.name, &b.kind)));
    Definitions { symbols, limit }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(language: Language, source: &str) -> Vec<(String, String, u32, u32)> {
        definitions(language, source.as_bytes())
            .symbols
            .into_iter()
            .map(|s| (s.name, s.kind, s.line, s.end_line))
            .collect()
    }

    #[test]
    fn every_language_s_queries_compile_and_find_definitions() {
        let js = names(
            Language::JavaScript,
            "function a() {\n  return 1;\n}\nclass B {\n  run() {}\n}\n",
        );
        assert!(
            js.contains(&("a".into(), "function".into(), 1, 3)),
            "{js:?}"
        );
        assert!(js.contains(&("B".into(), "class".into(), 4, 6)), "{js:?}");
        assert!(js.iter().any(|s| s.0 == "run" && s.1 == "method"), "{js:?}");
        let ts = names(
            Language::TypeScript,
            "interface I { x: number }\nexport function f(a: I): void {}\n",
        );
        assert!(
            ts.iter().any(|s| s.0 == "I" && s.1 == "interface"),
            "{ts:?}"
        );
        assert!(ts.iter().any(|s| s.0 == "f" && s.1 == "function"), "{ts:?}");
        let tsx = names(Language::Tsx, "export function App() { return <div/>; }\n");
        assert!(tsx.iter().any(|s| s.0 == "App"), "{tsx:?}");
        let py = names(
            Language::Python,
            "class C:\n    def m(self):\n        pass\n\ndef f():\n    pass\n",
        );
        assert!(py.contains(&("C".into(), "class".into(), 1, 3)), "{py:?}");
        assert!(
            py.iter()
                .any(|s| s.0 == "m" && s.1 == "function" && s.2 == 2),
            "{py:?}"
        );
        assert!(py.iter().any(|s| s.0 == "f" && s.2 == 5), "{py:?}");
        let go = names(
            Language::Go,
            "package p\n\ntype T struct{}\n\nfunc (t T) M() {}\n\nfunc F() {}\n",
        );
        assert!(go.iter().any(|s| s.0 == "M" && s.1 == "method"), "{go:?}");
        assert!(go.iter().any(|s| s.0 == "F" && s.1 == "function"), "{go:?}");
        let rs = names(
            Language::Rust,
            "struct S;\nimpl S {\n    fn m(&self) {}\n}\nfn f() {}\n",
        );
        assert!(rs.iter().any(|s| s.0 == "S" && s.1 == "class"), "{rs:?}");
        assert!(
            rs.iter()
                .any(|s| s.0 == "f" && s.1 == "function" && s.2 == 5),
            "{rs:?}"
        );
        assert!(rs.iter().any(|s| s.0 == "m" && s.2 == 3), "{rs:?}");
        let swift = names(
            Language::Swift,
            "class K {\n    func run() {\n    }\n}\nprotocol P {}\n",
        );
        assert!(
            swift.iter().any(|s| s.0 == "K" && s.1 == "class"),
            "{swift:?}"
        );
        // A method's range is its own declaration, not the class around it.
        assert!(
            swift
                .iter()
                .any(|s| s.0 == "run" && s.1 == "method" && s.2 == 2 && s.3 == 3),
            "{swift:?}"
        );
        assert!(
            swift.iter().any(|s| s.0 == "P" && s.1 == "interface"),
            "{swift:?}"
        );
        // N7: Java's classes, interfaces, enums, records, methods, fields.
        let java = names(
            Language::Java,
            "package a;\npublic class C {\n    int count;\n    C() {}\n    void run() {\n    }\n}\ninterface I {}\nenum E { X }\nrecord R(int x) {}\n@interface Note {}\n",
        );
        for (name, kind) in [
            ("C", "class"),
            ("count", "field"),
            ("run", "method"),
            ("I", "interface"),
            ("E", "enum"),
            ("X", "constant"),
            ("R", "class"),
            ("Note", "interface"),
        ] {
            assert!(
                java.iter().any(|s| s.0 == name && s.1 == kind),
                "{name} {java:?}"
            );
        }
        assert!(
            java.iter().any(|s| s.0 == "run" && s.2 == 5 && s.3 == 6),
            "{java:?}"
        );
        // N8: Kotlin's classes, objects, functions, properties, aliases.
        let kotlin = names(
            Language::Kotlin,
            "package a\nclass C {\n    val count = 1\n    fun run() {\n    }\n}\nobject O\nenum class E { X }\ntypealias T = String\nfun top() = 1\n",
        );
        for (name, kind) in [
            ("C", "class"),
            ("count", "field"),
            ("run", "function"),
            ("O", "class"),
            ("E", "class"),
            ("X", "constant"),
            ("T", "type"),
            ("top", "function"),
        ] {
            assert!(
                kotlin.iter().any(|s| s.0 == name && s.1 == kind),
                "{name} {kotlin:?}"
            );
        }
        assert!(
            kotlin.iter().any(|s| s.0 == "run" && s.2 == 4 && s.3 == 5),
            "{kotlin:?}"
        );
        let contained = definitions(Language::Java, b"class C { void run() {} }").symbols;
        assert_eq!(
            contained
                .iter()
                .find(|s| s.name == "run")
                .unwrap()
                .container
                .as_deref(),
            Some("C")
        );
    }

    #[test]
    fn constants_type_aliases_and_enums_are_definitions_at_the_top() {
        let kinds = |language, source: &str| -> Vec<String> {
            names(language, source)
                .into_iter()
                .map(|(name, kind, _, _)| format!("{name} {kind}"))
                .collect()
        };
        assert_eq!(
            kinds(
                Language::TypeScript,
                "export type T = number;\nenum E { A }\nexport const c: T = 1, d = 2;\nvar v;\nconst f = () => {\n  const inner = 1;\n};\ndeclare const w: T;\nexport const g = function () {};\n",
            ),
            ["T type", "E enum", "c constant", "d constant", "v variable", "f function", "w constant", "g function"]
        );
        assert_eq!(
            kinds(
                Language::JavaScript,
                "let a = {};\nexport var b;\nconst { c } = a;\n"
            ),
            ["a constant", "b variable"]
        );
        assert_eq!(
            kinds(
                Language::Go,
                "package a\nconst C = 1\nvar V int\nconst (\n  D = 2\n)\nvar (\n  W = 2\n)\nfunc F() { const inner = 1 }\n",
            ),
            ["C constant", "V variable", "D constant", "W variable", "F function"]
        );
        assert_eq!(
            kinds(Language::Rust, "const C: i32 = 1;\nstatic S: i32 = 1;\nstruct A;\nimpl A {\n    const K: i32 = 1;\n}\n"),
            ["C constant", "S constant", "A class", "K constant"]
        );
        assert_eq!(kinds(Language::Swift, "typealias T = Int\n"), ["T type"]);
        // A function's own variables aren't, nor a closure's or a computed property's.
        assert_eq!(
            kinds(
                Language::Swift,
                "let top = 1\nstruct A {\n    let kept = 1\n    var body: Int {\n        let one = 1\n        return one\n    }\n    func f() {\n        let two = 2\n        if true { let three = 3 }\n        struct B { let inner = 1 }\n    }\n    var g = { let four = 4 }\n}\nenum E { static let k = 1 }\n",
            ),
            [
                "top property", "A class", "kept property", "body property", "f method",
                "B class", "inner property", "g property", "E class", "k property"
            ]
        );
        assert_eq!(
            kinds(
                Language::Kotlin,
                "val top = 1\nclass A {\n    val kept = 1\n    fun f() {\n        val one = 1\n        run { val two = 2 }\n    }\n}\n",
            ),
            ["top field", "A class", "kept field", "f function"]
        );
    }

    #[test]
    fn a_definition_s_digest_follows_its_own_text() {
        let before = definitions(
            Language::Python,
            b"def a():\n    return 1\n\ndef b():\n    return 2\n",
        )
        .symbols;
        let after = definitions(
            Language::Python,
            b"def a():\n    return 1\n\ndef b():\n    return 3\n",
        )
        .symbols;
        let digest = |s: &[Symbol], n: &str| s.iter().find(|x| x.name == n).unwrap().digest.clone();
        assert_eq!(digest(&before, "a"), digest(&after, "a"));
        assert_ne!(digest(&before, "b"), digest(&after, "b"));
    }

    #[test]
    fn languages_follow_extensions_and_a_large_file_has_none() {
        assert_eq!(Language::of(b"src/a.tsx"), Some(Language::Tsx));
        assert_eq!(Language::of(b"a.mjs"), Some(Language::JavaScript));
        assert_eq!(Language::of(b"Makefile"), None);
        assert_eq!(Language::of(b"dir.d/README"), None);
        let big = "x".repeat(MAX_BYTES + 1);
        assert_eq!(
            definitions(Language::Python, big.as_bytes()),
            Definitions::limited(Limit::TooLarge)
        );
    }

    #[test]
    fn a_class_s_digest_is_its_own_text_without_its_methods() {
        let digests = |source: &str| -> Vec<(String, String)> {
            definitions(Language::Python, source.as_bytes())
                .symbols
                .into_iter()
                .map(|s| (s.name, s.digest))
                .collect()
        };
        let before = digests("class C:\n    x = 1\n    def m(self):\n        return 1\n    def n(self):\n        return 1\n");
        let method = digests("class C:\n    x = 1\n    def m(self):\n        return 2\n    def n(self):\n        return 1\n");
        let own = digests("class C:\n    x = 2\n    def m(self):\n        return 1\n    def n(self):\n        return 1\n");
        let of = |list: &[(String, String)], name: &str| {
            list.iter().find(|s| s.0 == name).unwrap().1.clone()
        };
        assert_eq!(
            of(&before, "C"),
            of(&method, "C"),
            "a method's edit leaves its class"
        );
        assert_ne!(of(&before, "m"), of(&method, "m"));
        assert_eq!(of(&before, "n"), of(&method, "n"));
        assert_ne!(of(&before, "C"), of(&own, "C"), "the class's own text");
    }

    #[test]
    fn a_definition_two_patterns_match_is_kept_once_by_its_precise_kind() {
        let swift = names(
            Language::Swift,
            "class K {\n    func a() {}\n    func b() {}\n}\n",
        );
        let a: Vec<_> = swift.iter().filter(|s| s.0 == "a").collect();
        assert_eq!(a.len(), 1, "{swift:?}");
        assert_eq!(a[0].1, "method");
        let go = names(
            Language::Go,
            "package p\n\ntype T struct{}\n\ntype I interface{}\n",
        );
        assert_eq!(go.iter().filter(|s| s.0 == "T").count(), 1, "{go:?}");
        assert_eq!(go.iter().filter(|s| s.0 == "I").count(), 1, "{go:?}");
    }

    #[test]
    fn the_queries_keep_no_doc_parts_or_references_and_stay_fast() {
        for language in [
            Language::JavaScript,
            Language::TypeScript,
            Language::Tsx,
            Language::Python,
            Language::Go,
            Language::Rust,
            Language::Swift,
            Language::Java,
            Language::Kotlin,
        ] {
            assert!(!language.tags().contains("@doc"), "{language:?}");
            assert!(language.query().is_some(), "{language:?}");
        }
        // The review's cases: a run of comments, a long call chain (both
        // seconds before, quadratic).
        let comments = format!("{}function f() {{}}\n", "// c\n".repeat(20_000));
        let chain = format!("a{};\nfunction g() {{}}\n", ".b()".repeat(20_000));
        for source in [comments, chain] {
            let started = Instant::now();
            let found = definitions(Language::JavaScript, source.as_bytes());
            assert_eq!(found.limit, None);
            assert_eq!(found.symbols.len(), 1);
            assert!(
                started.elapsed() < Duration::from_secs(1),
                "{:?}",
                started.elapsed()
            );
        }
        let go = format!("package p\n{}func F() {{}}\n", "// c\n".repeat(20_000));
        assert_eq!(definitions(Language::Go, go.as_bytes()).symbols.len(), 1);
    }

    #[test]
    fn a_definition_knows_what_it_is_defined_in() {
        // CO6 review: methods of different types stay apart.
        let named = |language: Language, source: &str| -> Vec<String> {
            definitions(language, source.as_bytes())
                .symbols
                .into_iter()
                .map(|s| match s.container {
                    Some(c) => format!("{c}.{}", s.name),
                    None => s.name,
                })
                .collect()
        };
        let rust = named(
            Language::Rust,
            "struct Foo;\nstruct Bar;\nimpl Foo {\n    fn new() {}\n}\nimpl Bar {\n    fn new() {}\n}\nimpl std::fmt::Display for Foo {\n    fn fmt(&self) {}\n}\n",
        );
        assert!(rust.contains(&"Foo.new".to_owned()), "{rust:?}");
        assert!(rust.contains(&"Bar.new".to_owned()), "{rust:?}");
        assert!(
            rust.contains(&"<Foo as std::fmt::Display>.fmt".to_owned()),
            "{rust:?}"
        );
        let go = named(
            Language::Go,
            "package p\n\ntype A struct{}\ntype B struct{}\n\nfunc (a A) String() string { return \"\" }\n\nfunc (b *B[K]) String() string { return \"\" }\n",
        );
        assert!(
            go.contains(&"A.String".to_owned()) && go.contains(&"B.String".to_owned()),
            "{go:?}"
        );
        let swift = named(
            Language::Swift,
            "extension A {\n    func go() {}\n}\nclass K {\n    func run() {}\n}\n",
        );
        assert!(
            swift.contains(&"A.go".to_owned()) && swift.contains(&"K.run".to_owned()),
            "{swift:?}"
        );
        let python = named(Language::Python, "class A:\n    def __init__(self):\n        pass\n\ndef f():\n    def inner():\n        pass\n");
        assert_eq!(python, ["A", "A.__init__", "f", "f.inner"]);
        let js = named(
            Language::JavaScript,
            "class C {\n  constructor() {}\n  run() {}\n}\n",
        );
        assert!(
            js.contains(&"C.constructor".to_owned()) && js.contains(&"C.run".to_owned()),
            "{js:?}"
        );
    }

    #[test]
    fn a_file_past_its_time_has_none() {
        assert_eq!(
            extract(Language::Python, b"def f():\n    pass\n", Instant::now()),
            Definitions::limited(Limit::Time)
        );
    }

    /// `SYMBOLS_BENCH_DIR=<folder> cargo test --release -p atlas-syntax bench_ -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn bench_definitions_of_a_folder() {
        let Ok(dir) = std::env::var("SYMBOLS_BENCH_DIR") else {
            return;
        };
        let mut files = Vec::new();
        let mut stack = vec![std::path::PathBuf::from(dir)];
        while let Some(d) = stack.pop() {
            for entry in std::fs::read_dir(&d).unwrap().flatten() {
                let path = entry.path();
                if path.is_dir() {
                    if !path.ends_with("target")
                        && !path.ends_with(".git")
                        && !path.ends_with("node_modules")
                    {
                        stack.push(path);
                    }
                } else if let Some(language) = Language::of(path.to_string_lossy().as_bytes()) {
                    files.push((language, std::fs::read(&path).unwrap()));
                }
            }
        }
        let bytes: usize = files.iter().map(|f| f.1.len()).sum();
        let started = std::time::Instant::now();
        let found: usize = files
            .iter()
            .map(|(l, c)| definitions(*l, c).symbols.len())
            .sum();
        let elapsed = started.elapsed();
        eprintln!(
            "{} files, {} KB, {found} definitions in {elapsed:?} ({:.2} ms a file)",
            files.len(),
            bytes / 1024,
            elapsed.as_secs_f64() * 1000.0 / files.len().max(1) as f64
        );
    }
}
