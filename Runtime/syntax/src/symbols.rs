//! LM10: a file's definitions, from each grammar's bundled `tags.scm`
//! (`@definition.<kind>` around a `@name`): JavaScript, TypeScript and TSX,
//! Python, Go, Rust and Swift.
//!
//! A definition's range is the nearest node above its name that declares
//! something (a `*_declaration`, `*_definition`, `*_item`, `*_signature`,
//! `*_spec`, a method or a class), within the captured one. Swift's query
//! captures a whole class around each method's name. Its digest is a
//! SHA-256 of that range's bytes, so a definition whose text changed has
//! another digest. References (`@reference.*`) aren't kept here.
use sha2::{Digest, Sha256};
use std::sync::OnceLock;
use tree_sitter::{Node, Parser, Query, QueryCursor, StreamingIterator};

/// The largest file read for symbols.
pub const MAX_BYTES: usize = 1024 * 1024;
/// Definitions one file keeps at most.
pub const MAX_SYMBOLS: usize = 5_000;
/// The version of this extraction: a stored file's symbols are made again
/// when it moves.
pub const VERSION: &str = "symbols-1";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Language {
    JavaScript,
    TypeScript,
    Tsx,
    Python,
    Go,
    Rust,
    Swift,
}

impl Language {
    /// The language a path's extension names, if one has symbols.
    pub fn of(path: &[u8]) -> Option<Language> {
        let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
        let extension = name
            .rsplit(|b| *b == b'.')
            .next()
            .filter(|e| e.len() < name.len())?;
        Some(match extension {
            b"js" | b"jsx" | b"mjs" | b"cjs" => Language::JavaScript,
            b"ts" | b"mts" | b"cts" => Language::TypeScript,
            b"tsx" => Language::Tsx,
            b"py" | b"pyi" => Language::Python,
            b"go" => Language::Go,
            b"rs" => Language::Rust,
            b"swift" => Language::Swift,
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
        }
    }

    /// The tags query: TypeScript's extends JavaScript's.
    fn tags(self) -> String {
        match self {
            Language::JavaScript => tree_sitter_javascript::TAGS_QUERY.into(),
            Language::TypeScript | Language::Tsx => {
                format!(
                    "{}\n{}",
                    tree_sitter_javascript::TAGS_QUERY,
                    tree_sitter_typescript::TAGS_QUERY
                )
            }
            Language::Python => tree_sitter_python::TAGS_QUERY.into(),
            Language::Go => tree_sitter_go::TAGS_QUERY.into(),
            Language::Rust => tree_sitter_rust::TAGS_QUERY.into(),
            Language::Swift => tree_sitter_swift::TAGS_QUERY.into(),
        }
    }

    /// The compiled query, once a process; None when it doesn't compile.
    fn query(self) -> Option<&'static Query> {
        static QUERIES: [OnceLock<Option<Query>>; 7] = [
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
            OnceLock::new(),
        ];
        QUERIES[self as usize]
            .get_or_init(|| Query::new(&self.grammar(), &self.tags()).ok())
            .as_ref()
    }
}

/// One definition.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Symbol {
    pub name: String,
    /// The capture's kind: `function`, `method`, `class`, `interface`,
    /// `module`, `type`, `macro`, `constant`…
    pub kind: String,
    /// 1-based, the first and last line of its range.
    pub line: u32,
    pub end_line: u32,
    /// `sha256:` of its range's bytes.
    pub digest: String,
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

/// A file's definitions in source order; empty for a file too large, or one
/// the grammar can't parse at all. Duplicates (two patterns matching one
/// definition) are kept once.
pub fn definitions(language: Language, source: &[u8]) -> Vec<Symbol> {
    if source.len() > MAX_BYTES {
        return Vec::new();
    }
    let Some(query) = language.query() else {
        return Vec::new();
    };
    let mut parser = Parser::new();
    if parser.set_language(&language.grammar()).is_err() {
        return Vec::new();
    }
    let Some(tree) = parser.parse(source, None) else {
        return Vec::new();
    };
    let names = query.capture_names();
    let mut cursor = QueryCursor::new();
    let mut matches = cursor.matches(query, tree.root_node(), source);
    let mut out: Vec<Symbol> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    while let Some(found) = matches.next() {
        let mut name = None;
        let mut definition = None;
        for capture in found.captures {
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
        let key = (text.to_owned(), kind.to_owned(), node.start_byte());
        if !seen.insert(key) {
            continue;
        }
        out.push(Symbol {
            name: text.to_owned(),
            kind: kind.to_owned(),
            line: node.start_position().row as u32 + 1,
            end_line: node.end_position().row as u32 + 1,
            digest: format!(
                "sha256:{:x}",
                Sha256::digest(&source[node.start_byte()..node.end_byte()])
            ),
        });
        if out.len() >= MAX_SYMBOLS {
            break;
        }
    }
    out.sort_by(|a, b| (a.line, &a.name, &a.kind).cmp(&(b.line, &b.name, &b.kind)));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(language: Language, source: &str) -> Vec<(String, String, u32, u32)> {
        definitions(language, source.as_bytes())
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
    }

    #[test]
    fn a_definition_s_digest_follows_its_own_text() {
        let before = definitions(
            Language::Python,
            b"def a():\n    return 1\n\ndef b():\n    return 2\n",
        );
        let after = definitions(
            Language::Python,
            b"def a():\n    return 1\n\ndef b():\n    return 3\n",
        );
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
        assert!(definitions(Language::Python, big.as_bytes()).is_empty());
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
        let found: usize = files.iter().map(|(l, c)| definitions(*l, c).len()).sum();
        let elapsed = started.elapsed();
        eprintln!(
            "{} files, {} KB, {found} definitions in {elapsed:?} ({:.2} ms a file)",
            files.len(),
            bytes / 1024,
            elapsed.as_secs_f64() * 1000.0 / files.len().max(1) as f64
        );
    }
}
