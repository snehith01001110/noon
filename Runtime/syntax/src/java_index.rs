//! N7: Java's imports as the code graph's edges, from each file's `package`,
//! `import` statements, top-level type declarations and the capitalized names
//! it uses, never a compiler's or a build tool's result.
//!
//! An index maps each declared top-level type (`a.b.Type`) to the files that
//! declare it. Then, per file:
//! - **exact:** a single-type import (`import a.b.Type;`, a nested type
//!   `a.b.Type.Inner`), a static import (`import static a.b.Type.member;`)
//!   or a static wildcard (`import static a.b.Type.*;`) of a type declared in
//!   exactly one file;
//! - **likely:** a wildcard package import (`import a.b.*;`) to the files of
//!   `a.b` declaring a type the file names; a type of the file's own package
//!   it names (no import needed); an import whose type several files declare
//!   (modules of one build often repeat a package) resolved to the one
//!   nearest the importer, when one is nearest.
//!
//! Imports of types no file declares (the JDK, libraries) make no edge and
//! are counted. A name another package's import already explains still makes
//! a same-package edge when the package declares it: Java's own shadowing
//! isn't modelled, so those edges are likely.
use crate::{
    common::{hash_field, identity, Diagnostic},
    js_index::{Analysis, Edge, Evidence, Location},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    ops::ControlFlow,
    time::{Duration, Instant},
};
use tree_sitter::{Node, ParseOptions, Parser};

/// File pairs one extraction keeps (as Go's, LM3c review).
pub const PAIR_BUDGET: usize = 250_000;
/// Capitalized names kept per file.
const NAMES: usize = 4096;
/// Syntax nodes walked per file.
const NODES: usize = 400_000;
/// Source the code graph reads per build.
const SCAN_BYTES: usize = 256 * 1024 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct Import {
    name: String,
    #[serde(default)]
    is_static: bool,
    #[serde(default)]
    wildcard: bool,
    line: usize,
}

/// A file's parse: what resolution reads.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Parsed {
    package: Option<String>,
    /// Top-level type names, in order.
    types: Vec<String>,
    imports: Vec<Import>,
    /// Capitalized names the file uses, each with its first line, sorted.
    names: Vec<(String, usize)>,
    diagnostics: BTreeMap<String, usize>,
    cacheable: bool,
}

impl Parsed {
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    /// LM5c: the parse as another file's resolution reads it (its package and
    /// types), without its own imports and names.
    pub fn context(mut self) -> Self {
        self.imports.clear();
        self.names.clear();
        self
    }
}

pub fn supported(raw: &[u8]) -> bool {
    raw.ends_with(b".java")
}

pub fn parse_any(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
) -> Option<Parsed> {
    supported(raw).then(|| parse(source, deadline, file_time))
}

fn text<'a>(node: Node<'_>, source: &'a [u8]) -> &'a str {
    node.utf8_text(source).unwrap_or_default()
}

/// A dotted name without whitespace or comments between its parts.
fn dotted(node: Node<'_>, source: &[u8]) -> String {
    text(node, source)
        .split('.')
        .map(|part| part.split_whitespace().collect::<String>())
        .collect::<Vec<_>>()
        .join(".")
}

fn parse(source: &[u8], deadline: Instant, file_time: Duration) -> Parsed {
    let mut p = Parsed {
        cacheable: true,
        ..Default::default()
    };
    if std::str::from_utf8(source).is_err() {
        p.diagnostic("java_invalid_utf8");
        return p;
    }
    let mut parser = Parser::new();
    if parser
        .set_language(&tree_sitter_java::LANGUAGE.into())
        .is_err()
    {
        p.cacheable = false;
        p.diagnostic("java_analysis_unavailable");
        return p;
    }
    let parse_deadline = deadline.min(Instant::now() + file_time);
    let mut progress = |_: &tree_sitter::ParseState| {
        if Instant::now() >= parse_deadline {
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let Some(tree) = parser.parse_with_options(
        &mut |offset, _| &source[offset..],
        None,
        Some(ParseOptions::new().progress_callback(&mut progress)),
    ) else {
        p.cacheable = false;
        p.diagnostic("java_time_budget");
        return p;
    };
    let root = tree.root_node();
    // Newer syntax than the grammar knows still leaves the file's header and
    // most names readable: what parsed is kept, and the errors are counted.
    if root.has_error() {
        p.diagnostic("java_parse_errors");
    }
    let mut cursor = root.walk();
    for child in root.named_children(&mut cursor) {
        match child.kind() {
            "package_declaration" => {
                let mut inner = child.walk();
                p.package = child
                    .named_children(&mut inner)
                    .find(|n| matches!(n.kind(), "identifier" | "scoped_identifier"))
                    .map(|n| dotted(n, source));
            }
            "import_declaration" => {
                let mut inner = child.walk();
                let mut import = Import {
                    name: String::new(),
                    is_static: false,
                    wildcard: false,
                    line: child.start_position().row + 1,
                };
                for part in child.children(&mut inner) {
                    match part.kind() {
                        "static" => import.is_static = true,
                        "asterisk" => import.wildcard = true,
                        "identifier" | "scoped_identifier" => import.name = dotted(part, source),
                        _ => {}
                    }
                }
                if !import.name.is_empty() {
                    p.imports.push(import);
                }
            }
            "class_declaration"
            | "interface_declaration"
            | "enum_declaration"
            | "record_declaration"
            | "annotation_type_declaration" => {
                if let Some(name) = child.child_by_field_name("name") {
                    p.types.push(text(name, source).to_owned());
                }
            }
            _ => {}
        }
    }
    // The capitalized names it uses: types, and static calls' classes.
    let mut names: BTreeMap<String, usize> = BTreeMap::new();
    let mut stack = vec![root];
    let mut nodes = 0;
    while let Some(node) = stack.pop() {
        nodes += 1;
        if nodes > NODES || Instant::now() >= parse_deadline {
            p.cacheable = false;
            p.diagnostic("java_syntax_budget");
            break;
        }
        if matches!(node.kind(), "package_declaration" | "import_declaration") {
            continue;
        }
        if matches!(node.kind(), "type_identifier" | "identifier") {
            let name = text(node, source);
            if name.starts_with(|c: char| c.is_ascii_uppercase()) && names.len() < NAMES {
                let line = node.start_position().row + 1;
                names
                    .entry(name.to_owned())
                    .and_modify(|l| *l = (*l).min(line))
                    .or_insert(line);
            }
            continue;
        }
        let mut walk = node.walk();
        stack.extend(node.named_children(&mut walk));
    }
    p.names = names.into_iter().collect();
    p
}

fn parent(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map_or(b"", |i| &raw[..i])
}

/// How many leading folders two paths share.
fn shared_folders(a: &[u8], b: &[u8]) -> usize {
    parent(a)
        .split(|c| *c == b'/')
        .zip(parent(b).split(|c| *c == b'/'))
        .take_while(|(x, y)| x == y)
        .count()
}

pub struct Analyzer {
    deadline: Instant,
    file_time: Duration,
    remaining: usize,
    parsed: BTreeMap<Vec<u8>, Parsed>,
    diagnostics: BTreeMap<String, usize>,
    observations: crate::common::Observations,
    candidates: usize,
}

/// One resolved target of a file.
struct Found {
    likely: bool,
    resolver: &'static str,
    line: usize,
}

impl Analyzer {
    /// The code graph's analyzer: `deadline` and `file_time` are safety limits
    /// far above normal use.
    pub fn for_codegraph(deadline: Instant, file_time: Duration) -> Self {
        Self {
            deadline,
            file_time,
            remaining: SCAN_BYTES,
            parsed: BTreeMap::new(),
            diagnostics: BTreeMap::new(),
            observations: Default::default(),
            candidates: 0,
        }
    }

    fn diagnostic_at(&mut self, raw: &[u8], code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
        self.observations.record(raw, code, 1);
    }

    pub fn observe(
        &mut self,
        raw: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Parsed>,
        length: Option<usize>,
    ) -> anyhow::Result<Option<Parsed>> {
        if !supported(raw) {
            return Ok(None);
        }
        self.candidates += 1;
        let reason = if kind != "regular" {
            Some("java_nonregular_files")
        } else if length.is_none_or(|n| n > 1024 * 1024) {
            Some("java_file_budget")
        } else if length.unwrap() > self.remaining {
            Some("java_scan_budget")
        } else if Instant::now() >= self.deadline {
            Some("java_time_budget")
        } else {
            None
        };
        if let Some(code) = reason {
            self.diagnostic_at(raw, code);
            return Ok(None);
        }
        self.remaining -= length.unwrap();
        let p = if let Some(p) = retained {
            p
        } else if let Some(source) = source {
            parse(source, self.deadline, self.file_time)
        } else {
            self.diagnostic_at(raw, "java_analysis_unavailable");
            return Ok(None);
        };
        for (code, count) in &p.diagnostics {
            self.observations.record(raw, code, *count);
            *self.diagnostics.entry(code.clone()).or_default() += count;
        }
        let durable = p.cacheable.then(|| p.clone());
        self.parsed.insert(raw.to_vec(), p);
        Ok(durable)
    }

    pub fn finish(
        mut self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> Analysis {
        let parsed = std::mem::take(&mut self.parsed);
        // N7a review: the names of JVM sources whose types the index can't
        // see (not read: Kotlin, Groovy, Scala, a Java file over a budget or
        // not a regular file; read but unusable). Java names a public
        // top-level type after its file, so one of these may declare the same
        // type as a file the index has: that import is only likely.
        let mut unread: BTreeSet<String> = BTreeSet::new();
        for raw in files.keys() {
            let jvm = [".java", ".kt", ".groovy", ".scala"]
                .iter()
                .any(|e| raw.ends_with(e.as_bytes()));
            let unusable = parsed.get(raw).is_some_and(|p| {
                [
                    "java_invalid_utf8",
                    "java_time_budget",
                    "java_analysis_unavailable",
                ]
                .iter()
                .any(|code| p.diagnostics.contains_key(*code))
            });
            if jvm && (!parsed.contains_key(raw) || unusable) {
                let name = raw.rsplit(|b| *b == b'/').next().unwrap_or(raw);
                let stem = name.split(|b| *b == b'.').next().unwrap_or(name);
                unread.insert(String::from_utf8_lossy(stem).into_owned());
            }
        }
        // Each declared type's files, by qualified name and by package.
        let mut types: BTreeMap<String, Vec<&[u8]>> = BTreeMap::new();
        let mut packages: BTreeMap<&str, BTreeMap<&str, Vec<&[u8]>>> = BTreeMap::new();
        for (raw, p) in &parsed {
            if files.get(raw) != Some(&"regular") {
                continue;
            }
            let package = p.package.as_deref().unwrap_or("");
            for name in &p.types {
                let qualified = if package.is_empty() {
                    name.clone()
                } else {
                    format!("{package}.{name}")
                };
                types.entry(qualified).or_default().push(raw);
                packages
                    .entry(package)
                    .or_default()
                    .entry(name)
                    .or_default()
                    .push(raw);
            }
        }
        // One file of `candidates` for type `name`, and whether it is only
        // likely: the only one (likely when an unread file has its name), or
        // the one nearest `source`.
        let choose = |source: &[u8], name: &str, candidates: &[&[u8]]| -> Option<(Vec<u8>, bool)> {
            let others: Vec<&[u8]> = candidates
                .iter()
                .copied()
                .filter(|c| *c != source)
                .collect();
            if others.len() != candidates.len() {
                // The importer declares it itself.
                return None;
            }
            match others.as_slice() {
                [] => None,
                [one] => Some((one.to_vec(), unread.contains(name))),
                many => {
                    let best = many.iter().map(|c| shared_folders(source, c)).max()?;
                    let nearest: Vec<_> = many
                        .iter()
                        .filter(|c| shared_folders(source, c) == best)
                        .collect();
                    (nearest.len() == 1).then(|| (nearest[0].to_vec(), true))
                }
            }
        };
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        let mut pairs = 0usize;
        'files: for (source, p) in &parsed {
            if p.imports.is_empty() && p.names.is_empty() {
                continue;
            }
            if Instant::now() >= self.deadline {
                self.diagnostic_at(source, "java_time_budget");
                break;
            }
            let mut found: BTreeMap<Vec<u8>, Found> = BTreeMap::new();
            let mut add =
                |target: Vec<u8>, likely: bool, resolver: &'static str, line: usize| match found
                    .get_mut(&target)
                {
                    Some(f) if f.likely && !likely => {
                        *f = Found {
                            likely,
                            resolver,
                            line,
                        }
                    }
                    Some(_) => {}
                    None => {
                        found.insert(
                            target,
                            Found {
                                likely,
                                resolver,
                                line,
                            },
                        );
                    }
                };
            let mut outcomes: Vec<&'static str> = Vec::new();
            let names: BTreeMap<&str, usize> =
                p.names.iter().map(|(n, l)| (n.as_str(), *l)).collect();
            for import in &p.imports {
                // The longest declared type the name starts with: the type
                // itself, a nested type's, a static member's class.
                let segments: Vec<&str> = import.name.split('.').collect();
                // At least two segments: a type of the unnamed package can't be
                // imported (N7a review).
                let declared = (2..=segments.len())
                    .rev()
                    .find_map(|n| types.get(&segments[..n].join(".")).map(|files| (n, files)));
                match declared {
                    Some((n, candidates)) => match choose(source, segments[n - 1], candidates) {
                        Some((target, likely)) => add(
                            target,
                            likely,
                            match (likely, candidates.len()) {
                                (false, _) => "java_unique_type",
                                (true, 1) => "java_unique_read_type",
                                (true, _) => "java_nearest_type",
                            },
                            import.line,
                        ),
                        None if candidates.contains(&source.as_slice()) => {}
                        None => outcomes.push("java_ambiguous_types"),
                    },
                    None if import.wildcard && !import.is_static => {
                        // `a.b.*`: the package's types this file names.
                        let Some(declared) = packages.get(import.name.as_str()) else {
                            outcomes.push("java_external_imports");
                            continue;
                        };
                        for (name, candidates) in declared {
                            if names.contains_key(name) {
                                if let Some((target, _)) = choose(source, name, candidates) {
                                    add(target, true, "java_package_wildcard", import.line);
                                }
                            }
                        }
                    }
                    None => outcomes.push("java_external_imports"),
                }
            }
            // Its own package's types it names.
            if let Some(declared) = packages.get(p.package.as_deref().unwrap_or("")) {
                for (name, line) in &names {
                    if let Some(candidates) = declared.get(name) {
                        if let Some((target, _)) = choose(source, name, candidates) {
                            add(target, true, "java_same_package", *line);
                        }
                    }
                }
            }
            for code in outcomes {
                self.diagnostic_at(source, code);
            }
            let Some(source_area) = membership.get(source) else {
                continue;
            };
            for (target, f) in found {
                pairs += 1;
                if pairs > PAIR_BUDGET {
                    self.diagnostic_at(source, "java_record_budget");
                    break 'files;
                }
                let Some(target_area) = membership.get(&target) else {
                    continue;
                };
                let mut h = Sha256::new();
                for field in [
                    b"java-import-v1".as_slice(),
                    source_area.as_bytes(),
                    target_area.as_bytes(),
                ] {
                    hash_field(&mut h, field);
                }
                let edge = format!("edge:{project}:{:x}", h.finalize());
                evidence.entry(edge.clone()).or_default().push(Evidence {
                    id: String::new(),
                    source_file_id: identity("file", project, source),
                    source_location: Location {
                        line: f.line,
                        column: 1,
                    },
                    import_specifier: String::new(),
                    target_file_id: identity("file", project, &target),
                    resolver_kind: f.resolver.into(),
                    target_location: None,
                    module_evidence_file_id: None,
                    target_module: None,
                    symbol_usr: None,
                    configuration_file_ids: None,
                    specifier_suffix: None,
                    confidence: f.likely.then(|| "likely".to_owned()),
                });
                endpoints.insert(edge, (source_area.clone(), target_area.clone()));
            }
        }
        let edges = evidence
            .iter()
            .map(|(id, items)| Edge {
                id: id.clone(),
                source_area_id: endpoints[id].0.clone(),
                target_area_id: endpoints[id].1.clone(),
                kind: "java_import",
                evidence_count: items.len(),
                evidence_sample: items.iter().take(3).cloned().collect(),
            })
            .collect();
        Analysis {
            observations: self.observations,
            coverage: if self.candidates == 0 {
                "inventory_only"
            } else {
                "partial"
            },
            diagnostics: self
                .diagnostics
                .into_iter()
                .map(|(code, count)| Diagnostic {
                    message: diagnostic_message(&code).into(),
                    code,
                    count,
                })
                .collect(),
            edges,
            evidence,
        }
    }
}

pub fn diagnostic_message(code: &str) -> &'static str {
    match code {
        "java_invalid_utf8" => "Java source that isn't UTF-8 is inventory only.",
        "java_parse_errors" => "Java syntax the grammar doesn't know; what parsed is kept.",
        "java_time_budget" => "Java parsing exhausted its time budget.",
        "java_syntax_budget" => "Java syntax traversal exceeds 400,000 nodes per file.",
        "java_file_budget" => "Java source exceeds the 1 MiB parsing budget.",
        "java_scan_budget" => {
            "Java parsing exceeds 256 MiB per build; remaining files are inventory only."
        }
        "java_nonregular_files" => "Java symlinks and special files are never parsed.",
        "java_analysis_unavailable" => "A Java file couldn't be read for analysis.",
        "java_external_imports" => {
            "Imports of types no repository file declares (the JDK, libraries) make no connection."
        }
        "java_ambiguous_types" => {
            "Imports of a type several files declare, none nearest, make no connection."
        }
        "java_record_budget" => "Java connections exceed 250,000 file pairs; the rest are omitted.",
        _ => "Java analysis observation.",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn analyze(files: &[(&str, &str)]) -> BTreeMap<(String, String), (String, bool)> {
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut analyzer = Analyzer::for_codegraph(deadline, Duration::from_secs(5));
        let mut listed = BTreeMap::new();
        let mut membership = BTreeMap::new();
        for (path, source) in files {
            analyzer
                .observe(
                    path.as_bytes(),
                    "regular",
                    Some(source.as_bytes()),
                    None,
                    Some(source.len()),
                )
                .unwrap();
            listed.insert(path.as_bytes().to_vec(), "regular");
            membership.insert(path.as_bytes().to_vec(), format!("area:{path}"));
        }
        let analysis = analyzer.finish("p", &listed, &membership);
        let path = |id: &str| {
            String::from_utf8(
                base64::Engine::decode(
                    &base64::engine::general_purpose::URL_SAFE_NO_PAD,
                    id.rsplit(':').next().unwrap(),
                )
                .unwrap(),
            )
            .unwrap()
        };
        let mut out = BTreeMap::new();
        for items in analysis.evidence.values() {
            for e in items {
                out.insert(
                    (path(&e.source_file_id), path(&e.target_file_id)),
                    (e.resolver_kind.clone(), e.confidence.is_some()),
                );
            }
        }
        out
    }

    fn edge(a: &str, b: &str, resolver: &str, likely: bool) -> ((String, String), (String, bool)) {
        ((a.into(), b.into()), (resolver.into(), likely))
    }

    #[test]
    fn imports_resolve_to_the_files_declaring_their_types() {
        let found = analyze(&[
            (
                "src/main/java/org/x/owner/Owner.java",
                "package org.x.owner;\nimport org.x.model.Person;\nimport java.util.List;\npublic class Owner extends Person { Pet pet; }",
            ),
            (
                "src/main/java/org/x/owner/Pet.java",
                "package org.x.owner;\nimport static org.x.util.Text.trim;\nimport org.x.model.*;\npublic class Pet extends NamedEntity { }",
            ),
            ("src/main/java/org/x/model/Person.java", "package org.x.model;\npublic class Person { public static class Inner {} }"),
            ("src/main/java/org/x/model/NamedEntity.java", "package org.x.model;\npublic class NamedEntity {}"),
            ("src/main/java/org/x/model/Unused.java", "package org.x.model;\npublic class Unused {}"),
            ("src/main/java/org/x/util/Text.java", "package org.x.util;\npublic final class Text { static String trim(String s) { return s; } }"),
            (
                "src/test/java/org/x/owner/OwnerTests.java",
                "package org.x.owner;\nimport org.x.model.Person.Inner;\nclass OwnerTests { Owner owner; Inner inner; }",
            ),
        ]);
        let expected: BTreeMap<_, _> = [
            edge(
                "src/main/java/org/x/owner/Owner.java",
                "src/main/java/org/x/model/Person.java",
                "java_unique_type",
                false,
            ),
            edge(
                "src/main/java/org/x/owner/Owner.java",
                "src/main/java/org/x/owner/Pet.java",
                "java_same_package",
                true,
            ),
            edge(
                "src/main/java/org/x/owner/Pet.java",
                "src/main/java/org/x/util/Text.java",
                "java_unique_type",
                false,
            ),
            edge(
                "src/main/java/org/x/owner/Pet.java",
                "src/main/java/org/x/model/NamedEntity.java",
                "java_package_wildcard",
                true,
            ),
            edge(
                "src/test/java/org/x/owner/OwnerTests.java",
                "src/main/java/org/x/model/Person.java",
                "java_unique_type",
                false,
            ),
            edge(
                "src/test/java/org/x/owner/OwnerTests.java",
                "src/main/java/org/x/owner/Owner.java",
                "java_same_package",
                true,
            ),
        ]
        .into_iter()
        .collect();
        assert_eq!(found, expected);
    }

    #[test]
    fn a_type_several_modules_declare_resolves_to_the_nearest_only() {
        let found = analyze(&[
            (
                "a/src/org/x/Config.java",
                "package org.x;\npublic class Config {}",
            ),
            (
                "b/src/org/x/Config.java",
                "package org.x;\npublic class Config {}",
            ),
            (
                "a/src/org/y/Use.java",
                "package org.y;\nimport org.x.Config;\nclass Use {}",
            ),
            (
                "c/Use.java",
                "package org.z;\nimport org.x.Config;\nclass Use2 {}",
            ),
        ]);
        assert_eq!(
            found,
            [edge(
                "a/src/org/y/Use.java",
                "a/src/org/x/Config.java",
                "java_nearest_type",
                true
            )]
            .into_iter()
            .collect()
        );
    }

    /// N7a review: a type an unread file may also declare (Latin-1 source,
    /// a Kotlin file) is only likely; a default-package type is never an
    /// import's target.
    #[test]
    fn an_unread_namesake_or_the_unnamed_package_is_never_exact() {
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut analyzer = Analyzer::for_codegraph(deadline, Duration::from_secs(5));
        let files: Vec<(&str, &[u8])> = vec![
            (
                "a/src/org/x/Config.java",
                b"package org.x;\npublic class Config {}",
            ),
            (
                "b/src/org/x/Config.java",
                b"package org.x;\n// caf\xe9\npublic class Config {}",
            ),
            (
                "b/src/org/y/Use.java",
                b"package org.y;\nimport org.x.Config;\nclass Use {}",
            ),
            ("c/org/k/Tool.java", b"package org.k;\npublic class Tool {}"),
            ("d/org/k/Tool.kt", b"package org.k\nclass Tool"),
            (
                "c/org/k/UseTool.java",
                b"package org.m;\nimport org.k.Tool;\nclass UseTool {}",
            ),
            ("org.java", b"class org {}"),
            (
                "e/B.java",
                b"package e;\nimport org.unknown.Thing;\nclass B {}",
            ),
        ];
        let mut listed = BTreeMap::new();
        let mut membership = BTreeMap::new();
        for (path, source) in &files {
            analyzer
                .observe(
                    path.as_bytes(),
                    "regular",
                    Some(source),
                    None,
                    Some(source.len()),
                )
                .unwrap();
            listed.insert(path.as_bytes().to_vec(), "regular");
            membership.insert(path.as_bytes().to_vec(), format!("area:{path}"));
        }
        let analysis = analyzer.finish("p", &listed, &membership);
        let mut found: Vec<(String, String, bool)> = analysis
            .evidence
            .values()
            .flatten()
            .map(|e| {
                let source = e.source_file_id.rsplit(':').next().unwrap().to_owned();
                (source, e.resolver_kind.clone(), e.confidence.is_some())
            })
            .collect();
        found.sort();
        let id =
            |p: &str| base64::Engine::encode(&base64::engine::general_purpose::URL_SAFE_NO_PAD, p);
        assert_eq!(
            found,
            [
                (
                    id("b/src/org/y/Use.java"),
                    "java_unique_read_type".to_owned(),
                    true
                ),
                (
                    id("c/org/k/UseTool.java"),
                    "java_unique_read_type".to_owned(),
                    true
                ),
            ]
        );
    }

    #[test]
    fn odd_sources_parse_without_panics_and_context_drops_imports() {
        for source in [
            "",
            "package",
            "import ;",
            "class {",
            "\u{0}\u{1}",
            "package a.b; import a.b.*; @interface A {} record R(int x) {} enum E { X }",
        ] {
            let p = parse(
                source.as_bytes(),
                Instant::now() + Duration::from_secs(5),
                Duration::from_secs(5),
            );
            let _ = p.clone().context();
        }
        let p = parse(
            b"package a . b;\nimport a.b.C;\nrecord R(int x) {}\nenum E { X }\n@interface Note {}\ninterface I {}",
            Instant::now() + Duration::from_secs(5),
            Duration::from_secs(5),
        );
        assert_eq!(p.package.as_deref(), Some("a.b"));
        assert_eq!(p.types, ["R", "E", "Note", "I"]);
        let context = p.context();
        assert!(context.imports.is_empty() && context.names.is_empty());
        assert_eq!(context.types.len(), 4);
        assert!(parse(
            b"\xff\xfe",
            Instant::now() + Duration::from_secs(5),
            Duration::from_secs(5)
        )
        .diagnostics
        .contains_key("java_invalid_utf8"));
    }
}
