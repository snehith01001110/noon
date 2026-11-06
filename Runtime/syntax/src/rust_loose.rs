//! MS2: the code graph's permissive Rust resolver. The strict analyzer
//! (`rust_index`) proves imports only inside a literal Cargo subset and
//! withholds any file with attributes or macros, so typical crates get no
//! edges. This one builds each crate's module tree from its roots through
//! any manifest, follows `mod` declarations (`#[path]` and `cfg` included),
//! expanded `use` trees and `crate::`/`super::`/`self::`/local module paths
//! in bodies to the files they name. It runs beside the strict analyzer:
//! what that one proves stays `exact` (a plain `mod x;` naming exactly one
//! file is exact too); the rest is `likely`. Never runs Cargo or rustc.
use crate::common::{hash_field, identity};
use crate::js_index::{Analysis, Edge, Evidence, Location};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;
use std::time::{Duration, Instant};
use tree_sitter::{Node, ParseOptions, Parser};

pub const SETTINGS: &str = "rust-loose-v1/tree-sitter-rust-0.24.2/module-tree-any-manifest/mod-path-cfg/use-trees-expanded/body-paths-crate-super-self-local/500000-evidence";

/// Evidence items one analysis keeps at most (the rest are counted).
const MAX_EVIDENCE: usize = 500_000;
/// Per-file references kept at most.
const MAX_REFERENCES: usize = 20_000;

/// A `mod name;` (or an inline `mod name { … }`) declaration.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct ModDecl {
    /// Inline modules it sits in, outermost first.
    scope: Vec<String>,
    name: String,
    /// `#[path = "…"]`.
    path: Option<String>,
    /// Under an attribute naming `cfg` (or any attribute but `path`, `doc`).
    conditional: bool,
    /// `mod name { … }`: no file of its own.
    inline: bool,
    line: usize,
}

/// A path that may name a module: a `use` tree's leaf, or a qualified path in
/// a body.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct PathRef {
    scope: Vec<String>,
    segments: Vec<String>,
    line: usize,
    /// From a `use` (else a body path, which never counts as unresolved).
    used: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Manifest {
    /// The library's crate name (`[lib] name`, or the package's with `_`).
    lib_name: Option<String>,
    lib_path: Option<String>,
    bin_paths: Vec<String>,
    package: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct File {
    mods: Vec<ModDecl>,
    paths: Vec<PathRef>,
    manifest: Option<Manifest>,
    /// Parsed in full (a time budget or bad UTF-8 leaves it partial).
    complete: bool,
}

impl File {
    /// LM5c: as another file's resolution reads it (its module tree), without
    /// its own paths.
    pub fn context(mut self) -> Self {
        self.paths.clear();
        self
    }
}

fn basename(raw: &[u8]) -> &[u8] {
    raw.rsplit(|b| *b == b'/').next().unwrap_or(raw)
}
fn parent(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map_or(b"", |i| &raw[..i])
}
fn join(root: &[u8], tail: &str) -> Vec<u8> {
    let mut parts: Vec<Vec<u8>> = root
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty())
        .map(Vec::from)
        .collect();
    for p in tail.split('/') {
        match p {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            _ => parts.push(p.as_bytes().to_vec()),
        }
    }
    parts.join(&b'/')
}

pub fn supported(raw: &[u8]) -> bool {
    raw.ends_with(b".rs") || basename(raw) == b"Cargo.toml"
}

fn manifest(text: &str) -> Option<Manifest> {
    let value = text.parse::<toml::Value>().ok()?;
    let table = value.as_table()?;
    let mut m = Manifest::default();
    if let Some(package) = table.get("package").and_then(|p| p.as_table()) {
        m.package = true;
        if let Some(name) = package.get("name").and_then(|n| n.as_str()) {
            m.lib_name = Some(name.replace('-', "_"));
        }
    }
    if let Some(lib) = table.get("lib").and_then(|l| l.as_table()) {
        if let Some(name) = lib.get("name").and_then(|n| n.as_str()) {
            m.lib_name = Some(name.replace('-', "_"));
        }
        m.lib_path = lib.get("path").and_then(|p| p.as_str()).map(str::to_owned);
    }
    for bin in table
        .get("bin")
        .and_then(|b| b.as_array())
        .into_iter()
        .flatten()
    {
        if let Some(path) = bin.get("path").and_then(|p| p.as_str()) {
            m.bin_paths.push(path.to_owned());
        }
    }
    Some(m)
}

fn text<'a>(node: Node<'_>, source: &'a [u8]) -> &'a str {
    std::str::from_utf8(&source[node.byte_range()]).unwrap_or("")
}

/// The segments of a path node (`a::b::c`), or None for forms that aren't
/// plain paths (generics, macros).
fn segments(node: Node<'_>, source: &[u8], depth: usize) -> Option<Vec<String>> {
    if depth > 64 {
        return None;
    }
    match node.kind() {
        "identifier" | "crate" | "self" | "super" | "type_identifier" => {
            Some(vec![text(node, source).trim_start_matches("r#").to_owned()])
        }
        "scoped_identifier" | "scoped_type_identifier" => {
            let mut out = match node.child_by_field_name("path") {
                Some(prefix) => segments(prefix, source, depth + 1)?,
                None => vec![],
            };
            out.extend(segments(
                node.child_by_field_name("name")?,
                source,
                depth + 1,
            )?);
            Some(out)
        }
        _ => None,
    }
}

/// The leaves of a `use` tree, each with the prefix it sits under.
fn use_leaves(
    node: Node<'_>,
    source: &[u8],
    prefix: &[String],
    out: &mut Vec<Vec<String>>,
    depth: usize,
) {
    if depth > 64 || out.len() > MAX_REFERENCES {
        return;
    }
    let with = |tail: Vec<String>| {
        let mut path = prefix.to_vec();
        for segment in tail {
            // `a::{self, b}`: `self` is `a` itself.
            if segment == "self" && !path.is_empty() {
                continue;
            }
            path.push(segment);
        }
        path
    };
    match node.kind() {
        "identifier" | "crate" | "self" | "super" | "scoped_identifier" => {
            if let Some(tail) = segments(node, source, 0) {
                out.push(with(tail));
            }
        }
        "use_as_clause" => {
            if let Some(path) = node.child_by_field_name("path") {
                use_leaves(path, source, prefix, out, depth + 1);
            }
        }
        "use_wildcard" => {
            // `a::b::*` names module `a::b`.
            let mut cursor = node.walk();
            let path = node.named_children(&mut cursor).find(|n| {
                matches!(
                    n.kind(),
                    "identifier" | "scoped_identifier" | "crate" | "self" | "super"
                )
            });
            if let Some(path) = path {
                if let Some(tail) = segments(path, source, 0) {
                    out.push(with(tail));
                }
            }
        }
        "scoped_use_list" => {
            let base = match node.child_by_field_name("path") {
                Some(path) => match segments(path, source, 0) {
                    Some(tail) => with(tail),
                    None => return,
                },
                None => prefix.to_vec(),
            };
            if let Some(list) = node.child_by_field_name("list") {
                use_leaves(list, source, &base, out, depth + 1);
            }
        }
        "use_list" => {
            let mut cursor = node.walk();
            for child in node.named_children(&mut cursor) {
                use_leaves(child, source, prefix, out, depth + 1);
            }
        }
        _ => {}
    }
}

fn parse(raw: &[u8], source: &[u8], deadline: Instant, file_time: Duration) -> Result<File> {
    let mut file = File::default();
    let Ok(text_all) = std::str::from_utf8(source) else {
        return Ok(file);
    };
    if basename(raw) == b"Cargo.toml" {
        file.manifest = manifest(text_all);
        file.complete = true;
        return Ok(file);
    }
    let end = deadline.min(Instant::now() + file_time);
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_rust::LANGUAGE.into())?;
    let mut progress = |_: &tree_sitter::ParseState| {
        if Instant::now() >= end {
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
        return Ok(file);
    };
    // (node, inline module scope)
    let mut stack: Vec<(Node<'_>, Vec<String>)> = vec![(tree.root_node(), vec![])];
    let mut seen_paths = BTreeSet::<(Vec<String>, Vec<String>)>::new();
    let mut nodes = 0usize;
    while let Some((node, scope)) = stack.pop() {
        nodes += 1;
        if nodes > 400_000 || Instant::now() >= end || file.paths.len() > MAX_REFERENCES {
            return Ok(file);
        }
        match node.kind() {
            "line_comment" | "block_comment" | "string_literal" | "raw_string_literal"
            | "macro_definition" => continue,
            "mod_item" => {
                let Some(name) = node.child_by_field_name("name") else {
                    continue;
                };
                let name = text(name, source).trim_start_matches("r#").to_owned();
                // Its attributes are the item's preceding siblings.
                let (mut path, mut conditional) = (None, false);
                let mut sibling = node.prev_named_sibling();
                // Comments between an attribute and its item don't end the walk.
                while let Some(s) = sibling.filter(|s| {
                    matches!(
                        s.kind(),
                        "attribute_item" | "line_comment" | "block_comment"
                    )
                }) {
                    if s.kind() != "attribute_item" {
                        sibling = s.prev_named_sibling();
                        continue;
                    }
                    let attribute = text(s, source);
                    if let Some(rest) = attribute
                        .strip_prefix("#[path")
                        .and_then(|r| r.split('"').nth(1))
                    {
                        path = Some(rest.to_owned());
                    } else if !attribute.starts_with("#[doc") {
                        conditional = true;
                    }
                    sibling = s.prev_named_sibling();
                }
                let body = node.child_by_field_name("body");
                file.mods.push(ModDecl {
                    scope: scope.clone(),
                    name: name.clone(),
                    path,
                    conditional,
                    inline: body.is_some(),
                    line: node.start_position().row + 1,
                });
                if let Some(body) = body {
                    let mut inner = scope.clone();
                    inner.push(name);
                    stack.push((body, inner));
                }
                continue;
            }
            "use_declaration" => {
                if let Some(argument) = node.child_by_field_name("argument") {
                    let mut leaves = vec![];
                    use_leaves(argument, source, &[], &mut leaves, 0);
                    for segments in leaves {
                        if seen_paths.insert((scope.clone(), segments.clone())) {
                            file.paths.push(PathRef {
                                scope: scope.clone(),
                                segments,
                                line: node.start_position().row + 1,
                                used: true,
                            });
                        }
                    }
                }
                continue;
            }
            "scoped_identifier" | "scoped_type_identifier" => {
                if let Some(segments) = segments(node, source, 0).filter(|s| s.len() >= 2) {
                    if seen_paths.insert((scope.clone(), segments.clone())) {
                        file.paths.push(PathRef {
                            scope: scope.clone(),
                            segments,
                            line: node.start_position().row + 1,
                            used: false,
                        });
                    }
                    // Its inner prefixes are the same path, shorter.
                    continue;
                }
            }
            _ => {}
        }
        let mut cursor = node.walk();
        let children: Vec<_> = node.children(&mut cursor).collect();
        for child in children.into_iter().rev() {
            stack.push((child, scope.clone()));
        }
    }
    file.complete = !tree.root_node().has_error();
    Ok(file)
}

/// LM5c: a file's parse for the context of other files' resolution.
pub fn parse_any(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
) -> Option<File> {
    parse(raw, source, deadline, file_time).ok()
}

/// One module of a crate: the file holding it.
#[derive(Clone, Debug)]
struct Module {
    file: Vec<u8>,
}

/// The loose analysis over all files observed: what `finish` adds to the
/// strict analyzer's.
#[derive(Default)]
pub struct Loose {
    files: BTreeMap<Vec<u8>, File>,
}

impl Loose {
    pub fn insert(&mut self, raw: &[u8], file: File) {
        self.files.insert(raw.to_vec(), file);
    }

    /// The `likely` (and exact `mod`) edges as evidence on `analysis`, unless
    /// the strict analysis already has that file pair. Counts what it leaves
    /// out under `rust_loose_*` diagnostics.
    pub fn finish(
        &self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
        analysis: &mut Analysis,
        deadline: Instant,
    ) {
        let exists = |raw: &[u8]| files.contains_key(raw) && self.files.contains_key(raw);
        // Pairs the strict analysis has (kept exact).
        let mut strict = BTreeSet::<(String, String)>::new();
        for items in analysis.evidence.values() {
            for item in items {
                strict.insert((item.source_file_id.clone(), item.target_file_id.clone()));
            }
        }
        // 1. Crate roots, by package folder.
        let mut crates = BTreeMap::<Vec<u8>, Vec<Vec<u8>>>::new();
        let mut lib_roots = BTreeMap::<String, Vec<Vec<u8>>>::new();
        // Root candidates by folder, from one pass (MS2 review: not crates × files):
        // `<folder>/x.rs` under the folder, `<folder>/x/main.rs` under it too.
        let mut by_folder = BTreeMap::<&[u8], Vec<Vec<u8>>>::new();
        for raw in self.files.keys().filter(|raw| raw.ends_with(b".rs")) {
            by_folder.entry(parent(raw)).or_default().push(raw.clone());
            if basename(raw) == b"main.rs" {
                by_folder
                    .entry(parent(parent(raw)))
                    .or_default()
                    .push(raw.clone());
            }
        }
        for (raw, file) in &self.files {
            if Instant::now() >= deadline {
                break;
            }
            let Some(m) = &file.manifest else { continue };
            if !m.package {
                continue;
            }
            let dir = parent(raw).to_vec();
            let mut roots = vec![];
            let lib = join(&dir, m.lib_path.as_deref().unwrap_or("src/lib.rs"));
            if exists(&lib) {
                roots.push(lib.clone());
                if let Some(name) = &m.lib_name {
                    lib_roots.entry(name.clone()).or_default().push(lib);
                }
            }
            for bin in m
                .bin_paths
                .iter()
                .map(String::as_str)
                .chain(["src/main.rs", "build.rs"])
            {
                let path = join(&dir, bin);
                if exists(&path) {
                    roots.push(path);
                }
            }
            for folder in ["src/bin", "tests", "examples", "benches"] {
                let prefix = join(&dir, folder);
                roots.extend(
                    by_folder
                        .get(prefix.as_slice())
                        .into_iter()
                        .flatten()
                        .cloned(),
                );
            }
            roots.sort();
            roots.dedup();
            crates.insert(dir, roots);
        }
        // 2. Module trees: (root, module path) -> module; file -> (root, path).
        let mut modules = BTreeMap::<(Vec<u8>, Vec<String>), Module>::new();
        let mut of_file = BTreeMap::<Vec<u8>, (Vec<u8>, Vec<String>)>::new();
        let mut edges = Vec::<(Vec<u8>, Vec<u8>, usize, String, bool)>::new();
        for roots in crates.values() {
            for root in roots {
                let mut queue = vec![(root.clone(), vec![], parent(root).to_vec())];
                while let Some((raw, path, folder)) = queue.pop() {
                    if of_file.contains_key(&raw) || Instant::now() >= deadline {
                        continue;
                    }
                    of_file.insert(raw.clone(), (root.clone(), path.clone()));
                    modules.insert((root.clone(), path.clone()), Module { file: raw.clone() });
                    let Some(file) = self.files.get(&raw) else {
                        continue;
                    };
                    for m in &file.mods {
                        let mut child_path = path.clone();
                        child_path.extend(m.scope.iter().cloned());
                        child_path.push(m.name.clone());
                        let scope_folder = m.scope.iter().fold(folder.clone(), |f, s| join(&f, s));
                        if m.inline {
                            modules
                                .insert((root.clone(), child_path), Module { file: raw.clone() });
                            continue;
                        }
                        let candidates: Vec<Vec<u8>> = match &m.path {
                            Some(p) => vec![join(parent(&raw), p)],
                            None => vec![
                                join(&scope_folder, &format!("{}.rs", m.name)),
                                join(&scope_folder, &format!("{}/mod.rs", m.name)),
                            ],
                        };
                        let found: Vec<_> = candidates.into_iter().filter(|c| exists(c)).collect();
                        let Some(target) = found.first().cloned() else {
                            continue;
                        };
                        // Both `x.rs` and `x/mod.rs`: the other one too, likely.
                        for other in found.iter().skip(1) {
                            edges.push((
                                raw.clone(),
                                other.clone(),
                                m.line,
                                "rust_mod_declaration".into(),
                                false,
                            ));
                        }
                        let child_folder = if basename(&target) == b"mod.rs" || m.path.is_some() {
                            parent(&target).to_vec()
                        } else {
                            join(&scope_folder, &m.name)
                        };
                        let exact = found.len() == 1 && !m.conditional && m.path.is_none();
                        edges.push((
                            raw.clone(),
                            target.clone(),
                            m.line,
                            "rust_mod_declaration".into(),
                            exact,
                        ));
                        queue.push((target, child_path, child_folder));
                    }
                }
            }
        }
        // Inline modules hold no file of their own: the next path resolves to
        // their file; record them (step 2 put them in `modules`).
        // 3. Paths.
        let mut unresolved = 0usize;
        for (raw, file) in &self.files {
            if Instant::now() >= deadline {
                break;
            }
            let Some((root, path)) = of_file.get(raw) else {
                continue;
            };
            for r in &file.paths {
                let mut base = path.clone();
                base.extend(r.scope.iter().cloned());
                let mut segments = r.segments.iter().map(String::as_str).peekable();
                let (at_root, mut at): (Vec<u8>, Vec<String>) = match segments.peek().copied() {
                    Some("crate") => {
                        segments.next();
                        (root.clone(), vec![])
                    }
                    Some("self") => {
                        segments.next();
                        (root.clone(), base.clone())
                    }
                    Some("super") => {
                        let mut at = base.clone();
                        while segments.peek().copied() == Some("super") {
                            segments.next();
                            at.pop();
                        }
                        (root.clone(), at)
                    }
                    Some(first) => {
                        let mut child = base.clone();
                        child.push(first.to_owned());
                        if modules.contains_key(&(root.clone(), child)) {
                            (root.clone(), base.clone())
                        } else if modules.contains_key(&(root.clone(), vec![first.to_owned()])) {
                            (root.clone(), vec![])
                        } else if let Some([lib]) = lib_roots.get(first).map(Vec::as_slice) {
                            segments.next();
                            (lib.clone(), vec![])
                        } else {
                            unresolved += usize::from(r.used);
                            continue;
                        }
                    }
                    None => continue,
                };
                // The longest prefix that is a module.
                let mut target = modules
                    .get(&(at_root.clone(), at.clone()))
                    .map(|m| m.file.clone());
                for segment in segments {
                    at.push(segment.to_owned());
                    match modules.get(&(at_root.clone(), at.clone())) {
                        Some(m) => target = Some(m.file.clone()),
                        None => break,
                    }
                }
                if let Some(target) = target.filter(|t| t != raw) {
                    edges.push((
                        raw.clone(),
                        target,
                        r.line,
                        "rust_module_path".into(),
                        false,
                    ));
                }
            }
        }
        if unresolved > 0 {
            analysis.diagnostics.push(crate::js_index::diagnostic(
                "rust_external_crates",
                unresolved,
            ));
        }
        // 4. Evidence: one site a (source, target, resolver, line), exact if any
        // of its occurrences is (MS2 review: duplicate ids squared counts).
        let mut sites = BTreeMap::<(Vec<u8>, Vec<u8>, String, usize), bool>::new();
        for (source, target, line, resolver, exact) in edges {
            *sites.entry((source, target, resolver, line)).or_default() |= exact;
        }
        let mut kept = 0usize;
        let mut cut = 0usize;
        for ((source, target, resolver, line), exact) in sites {
            let (source_id, target_id) = (
                identity("file", project, &source),
                identity("file", project, &target),
            );
            if strict.contains(&(source_id.clone(), target_id.clone())) {
                continue;
            }
            let (Some(source_area), Some(target_area)) =
                (membership.get(&source), membership.get(&target))
            else {
                continue;
            };
            if kept >= MAX_EVIDENCE {
                cut += 1;
                continue;
            }
            kept += 1;
            let mut hash = Sha256::new();
            for field in [
                b"rust-loose-v1".as_slice(),
                project.as_bytes(),
                &source,
                &target,
                resolver.as_bytes(),
                &(line as u64).to_be_bytes(),
            ] {
                hash_field(&mut hash, field);
            }
            let id = format!("{:x}", hash.finalize());
            let edge_id = format!("edge:{project}:rust-loose:{id}");
            analysis
                .evidence
                .entry(edge_id.clone())
                .or_default()
                .push(Evidence {
                    id: format!("evidence:{project}:{id}"),
                    source_file_id: source_id,
                    source_location: Location { line, column: 1 },
                    import_specifier: String::new(),
                    target_file_id: target_id,
                    resolver_kind: resolver,
                    target_location: None,
                    module_evidence_file_id: None,
                    target_module: None,
                    symbol_usr: None,
                    configuration_file_ids: None,
                    specifier_suffix: None,
                    confidence: (!exact).then(|| "likely".to_owned()),
                });
            analysis.edges.push(Edge {
                id: edge_id,
                source_area_id: source_area.clone(),
                target_area_id: target_area.clone(),
                kind: "rust_use",
                evidence_count: 1,
                evidence_sample: vec![],
            });
        }
        if cut > 0 {
            analysis
                .diagnostics
                .push(crate::js_index::diagnostic("rust_loose_budget", cut));
        }
    }
}

/// MS2: the code graph's Rust analysis: the strict analyzer's (its edges
/// stay exact) and the loose one's, from one parse each a file.
pub struct Analyzer {
    strict: crate::rust_index::Analyzer,
    loose: Loose,
    deadline: Instant,
    file_time: Duration,
}

/// What the code graph caches a file: both parses.
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Parsed {
    strict: crate::rust_index::Parsed,
    loose: File,
}

impl Parsed {
    /// LM5c: both parses' context forms.
    pub fn context(self) -> Self {
        Self {
            strict: self.strict.context(),
            loose: self.loose.context(),
        }
    }
}

/// LM5c: a file's parse (both forms), cacheable or not.
pub fn parse_both(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
) -> Option<Parsed> {
    Some(Parsed {
        strict: crate::rust_index::parse_any(raw, source, deadline, file_time).unwrap_or_default(),
        loose: parse(raw, source, deadline, file_time).ok()?,
    })
}

impl Analyzer {
    pub fn for_codegraph(deadline: Instant, file_time: Duration) -> Self {
        Self {
            strict: crate::rust_index::Analyzer::for_architecture(deadline, file_time),
            loose: Loose::default(),
            deadline,
            file_time,
        }
    }

    pub fn observe(
        &mut self,
        raw: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Parsed>> {
        if !supported(raw) {
            return Ok(None);
        }
        let (strict_retained, loose_retained) = match retained {
            Some(p) => (Some(p.strict), Some(p.loose)),
            None => (None, None),
        };
        let strict = self
            .strict
            .observe(raw, kind, source, strict_retained, length)?;
        let loose = match (loose_retained, source) {
            (Some(file), _) => Some(file),
            // The strict analyzer's per-file limit (1 MiB) bounds this one too.
            (None, Some(bytes)) if kind == "regular" && bytes.len() <= 1024 * 1024 => {
                Some(parse(raw, bytes, self.deadline, self.file_time)?)
            }
            _ => None,
        };
        if let Some(file) = &loose {
            self.loose.insert(raw, file.clone());
        }
        // Cached only when both are (the strict one says when it is).
        Ok(match (strict, loose) {
            (Some(strict), Some(loose)) if loose.complete || basename(raw) == b"Cargo.toml" => {
                Some(Parsed { strict, loose })
            }
            _ => None,
        })
    }

    pub fn finish(
        self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> Analysis {
        let mut analysis = self.strict.finish(project, files, membership);
        self.loose
            .finish(project, files, membership, &mut analysis, self.deadline);
        analysis
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(sources: &[(&str, &str)]) -> BTreeSet<(String, String, String)> {
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut loose = Loose::default();
        let mut files = BTreeMap::new();
        for (path, text) in sources {
            loose.insert(
                path.as_bytes(),
                parse(
                    path.as_bytes(),
                    text.as_bytes(),
                    deadline,
                    Duration::from_secs(2),
                )
                .unwrap(),
            );
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let membership = files
            .keys()
            .map(|raw| (raw.clone(), "area".to_owned()))
            .collect();
        let mut analysis = Analysis {
            observations: Default::default(),
            coverage: "partial",
            diagnostics: vec![],
            edges: vec![],
            evidence: BTreeMap::new(),
        };
        loose.finish("p", &files, &membership, &mut analysis, deadline);
        let path = |id: &str| {
            sources
                .iter()
                .find(|(p, _)| identity("file", "p", p.as_bytes()) == id)
                .unwrap()
                .0
                .to_owned()
        };
        analysis
            .evidence
            .values()
            .flatten()
            .map(|e| {
                (
                    path(&e.source_file_id),
                    path(&e.target_file_id),
                    e.confidence.clone().unwrap_or_else(|| "exact".into()),
                )
            })
            .collect()
    }
    fn edge(a: &str, b: &str, c: &str) -> (String, String, String) {
        (a.into(), b.into(), c.into())
    }
    const MANIFEST: (&str, &str) = (
        "app/Cargo.toml",
        "[package]\nname = \"my-app\"\nversion.workspace = true\nedition = \"2021\"\n[features]\nx = []\n[profile.release]\nlto = true\n[[bin]]\nname = \"tool\"\npath = \"src/tool.rs\"\n",
    );

    #[test]
    fn modules_uses_and_body_paths_resolve_through_any_manifest() {
        let found = run(&[
            MANIFEST,
            ("app/src/main.rs", "#![allow(dead_code)]\nmod util;\n#[cfg(test)]\nmod tests;\nuse crate::util::{helper, deep::{self, Thing}};\nfn main() { crate::net::send(); }\nmod net;\n"),
            ("app/src/util.rs", "pub mod deep;\npub fn helper() {}\n"),
            ("app/src/util/deep.rs", "pub struct Thing;\nuse super::helper;\n"),
            ("app/src/net/mod.rs", "use std::io;\npub fn send() { super::util::helper(); }\n"),
            ("app/src/tests.rs", "use super::*;\n"),
            ("app/src/tool.rs", "use my_app_missing::x;\n"),
        ]);
        assert!(
            found.contains(&edge("app/src/main.rs", "app/src/util.rs", "exact")),
            "{found:?}"
        );
        assert!(found.contains(&edge("app/src/main.rs", "app/src/net/mod.rs", "exact")));
        assert!(
            found.contains(&edge("app/src/main.rs", "app/src/tests.rs", "likely")),
            "cfg: likely"
        );
        assert!(found.contains(&edge("app/src/util.rs", "app/src/util/deep.rs", "exact")));
        // `use crate::util::deep::{self, Thing}` names the deep module.
        assert!(found.contains(&edge("app/src/main.rs", "app/src/util/deep.rs", "likely")));
        assert!(found.contains(&edge("app/src/util/deep.rs", "app/src/util.rs", "likely")));
        assert!(found.contains(&edge("app/src/net/mod.rs", "app/src/util.rs", "likely")));
        assert!(found.contains(&edge("app/src/tests.rs", "app/src/main.rs", "likely")));
        assert!(
            !found.iter().any(|(s, _, _)| s == "app/src/tool.rs"),
            "an outside crate is no edge"
        );
    }

    #[test]
    fn a_use_group_is_one_site_and_edge_ids_are_unique() {
        // MS2 review: three leaves of one `use` on one line are one site.
        let deadline = Instant::now() + Duration::from_secs(5);
        let sources = [
            ("Cargo.toml", "[package]\nname = \"x\"\n"),
            ("src/lib.rs", "mod util;\nmod b;\n"),
            ("src/util.rs", "pub struct A; pub struct B; pub struct C;\n"),
            ("src/b.rs", "use crate::util::{A, B, C};\n"),
        ];
        let mut loose = Loose::default();
        let mut files = BTreeMap::new();
        for (path, text) in sources {
            loose.insert(
                path.as_bytes(),
                parse(
                    path.as_bytes(),
                    text.as_bytes(),
                    deadline,
                    Duration::from_secs(2),
                )
                .unwrap(),
            );
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let membership = files
            .keys()
            .map(|raw| (raw.clone(), "area".to_owned()))
            .collect();
        let mut analysis = Analysis {
            observations: Default::default(),
            coverage: "partial",
            diagnostics: vec![],
            edges: vec![],
            evidence: BTreeMap::new(),
        };
        loose.finish("p", &files, &membership, &mut analysis, deadline);
        let ids: BTreeSet<_> = analysis.edges.iter().map(|e| e.id.clone()).collect();
        assert_eq!(ids.len(), analysis.edges.len(), "unique edge ids");
        let from_b = analysis
            .evidence
            .values()
            .flatten()
            .filter(|e| e.source_file_id == identity("file", "p", b"src/b.rs"))
            .count();
        assert_eq!(from_b, 1, "one site");
    }

    #[test]
    fn a_comment_between_cfg_and_mod_keeps_it_conditional() {
        let found = run(&[
            ("Cargo.toml", "[package]\nname = \"x\"\n"),
            ("src/lib.rs", "#[cfg(test)]\n/// Tests.\nmod tests;\n"),
            ("src/tests.rs", "\n"),
        ]);
        assert!(
            found.contains(&edge("src/lib.rs", "src/tests.rs", "likely")),
            "{found:?}"
        );
    }

    #[test]
    fn other_local_crates_resolve_by_their_library_name() {
        let found = run(&[
            ("core/Cargo.toml", "[package]\nname = \"my-core\"\n"),
            ("core/src/lib.rs", "pub mod model;\n"),
            ("core/src/model.rs", "pub struct M;\n"),
            (
                "cli/Cargo.toml",
                "[package]\nname = \"cli\"\n[dependencies]\nmy-core = { workspace = true }\n",
            ),
            (
                "cli/src/main.rs",
                "use my_core::model::M;\nfn main() { my_core::model::M; }\n",
            ),
        ]);
        assert!(
            found.contains(&edge("cli/src/main.rs", "core/src/model.rs", "likely")),
            "{found:?}"
        );
    }

    #[test]
    fn path_attributes_and_inline_modules() {
        let found = run(&[
            ("Cargo.toml", "[package]\nname = \"x\"\n"),
            (
                "src/lib.rs",
                "#[path = \"platform/unix.rs\"]\nmod sys;\nmod outer {\n    pub mod inner;\n}\n",
            ),
            ("src/platform/unix.rs", "pub fn go() {}\n"),
            ("src/outer/inner.rs", "use crate::sys::go;\n"),
        ]);
        assert!(
            found.contains(&edge("src/lib.rs", "src/platform/unix.rs", "likely")),
            "{found:?}"
        );
        assert!(found.contains(&edge("src/lib.rs", "src/outer/inner.rs", "exact")));
        assert!(found.contains(&edge(
            "src/outer/inner.rs",
            "src/platform/unix.rs",
            "likely"
        )));
    }
}
