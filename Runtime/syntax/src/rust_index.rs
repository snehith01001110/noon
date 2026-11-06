//! Bounded observed Rust module/crate inputs. Never invokes Cargo or rustc.
use crate::{
    common::{hash_field, identity, Diagnostic},
    js_index::{Analysis, Edge, Evidence, Location},
};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    ops::ControlFlow,
    time::{Duration, Instant},
};
use tree_sitter::{Node, ParseOptions, Parser};

pub const PREVIOUS_SETTINGS: &str = "rust-v1/tree-sitter-rust-0.24.2/conventional-cargo/file-mod-qualified-use/path-crate-input/no-attrs-macros-build/1MiB-64KiB-32MiB/512-50000-16MiB/3s-100ms-200000/64-20000-2000000";
pub const SETTINGS: &str = "rust-v2/tree-sitter-rust-0.24.2/semver-1.0.28/complete-ownership/supported-aliases/conventional-cargo/file-mod-qualified-use/path-crate-input/no-attrs-macros-build/1MiB-64KiB-32MiB/512-50000-16MiB/3s-100ms-200000/64-20000-2000000";
pub const SCOPE: &str = "Rust static inputs: conventional explicit-edition Cargo crate roots, unconditional file modules, qualified crate/self/super use module prefixes and literal local Cargo dependency crate roots. Evidence retains module declarations and Cargo proof; trailing items, visibility and compiler/build success are unverified. Attributes/conditional configuration, macros, inline/nested imports, grouped/glob/unsupported identifiers, custom targets/build scripts/configuration, external/generated/ignored/ambiguous inputs remain omissions. Observed inventory cannot prove missing competing or generated files. No Cargo, rustc, repository program, build or fetch runs.";
const RECORDS: usize = 50_000;
/// LM3c review: file pairs one code graph extraction keeps (a Go import is a
/// pair with each file of its package), sized so the indexer child stays well
/// under its 512 MiB recycle limit (measured: `pair_memory`).
pub const PAIR_BUDGET: usize = 250_000;
const EVIDENCE_BYTES: usize = 16 * 1024 * 1024;
fn parent(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map_or(b"", |i| &raw[..i])
}
fn basename(raw: &[u8]) -> &[u8] {
    raw.rsplit(|b| *b == b'/').next().unwrap_or(raw)
}
fn within(path: &[u8], root: &[u8]) -> bool {
    root.is_empty()
        || path == root
        || path
            .strip_prefix(root)
            .is_some_and(|r| r.first() == Some(&b'/'))
}
fn join(root: &[u8], tail: &[u8]) -> Vec<u8> {
    if root.is_empty() {
        tail.to_vec()
    } else if tail.is_empty() {
        root.to_vec()
    } else {
        [root, b"/", tail].concat()
    }
}
pub fn supported(raw: &[u8]) -> bool {
    raw.ends_with(b".rs") || basename(raw) == b"Cargo.toml"
}
fn identifier(s: &str) -> bool {
    let mut b = s.bytes();
    b.next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == b'_')
        && b.all(|c| c.is_ascii_alphanumeric() || c == b'_')
        && s != "_"
}
fn relative(root: &[u8], path: &str) -> Option<Vec<u8>> {
    if path.is_empty()
        || path.len() > 4096
        || path.starts_with('/')
        || !path
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b'.' | b'_' | b'-'))
    {
        return None;
    }
    let mut parts: Vec<_> = root
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty())
        .map(Vec::from)
        .collect();
    for p in path.split('/') {
        match p {
            "." => {}
            ".." => {
                parts.pop()?;
            }
            "" => return None,
            _ => parts.push(p.as_bytes().to_vec()),
        }
    }
    Some(parts.join(&b'/'))
}
fn nearest<'a>(
    raw: &[u8],
    roots: &'a BTreeMap<Vec<u8>, Vec<u8>>,
) -> Option<(&'a Vec<u8>, &'a Vec<u8>)> {
    roots
        .iter()
        .filter(|(r, _)| within(raw, r))
        .max_by_key(|(r, _)| r.len())
}
#[derive(Clone, Serialize, Deserialize)]
struct Reference {
    path: Vec<String>,
    absolute: bool,
    location: Location,
    offset: usize,
}
#[derive(Clone, Serialize, Deserialize)]
struct Dependency {
    path: String,
    package: String,
}
#[derive(Clone, Default, Serialize, Deserialize)]
struct Configuration {
    name: Option<String>,
    dependencies: BTreeMap<String, Dependency>,
    workspace: Option<Vec<String>>,
    build_disabled: bool,
}
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Parsed {
    modules: Vec<Reference>,
    uses: Vec<Reference>,
    bindings: BTreeMap<String, usize>,
    opaque_bindings: bool,
    configuration: Option<Configuration>,
    diagnostics: BTreeMap<String, usize>,
    valid: bool,
    cacheable: bool,
}
impl Parsed {
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    fn binding(&mut self, name: String) {
        *self.bindings.entry(name).or_default() += 1;
    }
    /// LM5c: the parse as another file's resolution reads it (its modules,
    /// bindings and configuration: the module tree), without its own `use`s.
    pub fn context(mut self) -> Self {
        self.uses.clear();
        self
    }
}
fn manifest(text: &str, p: &mut Parsed) {
    if text.len() > 64 * 1024 {
        p.diagnostic("rust_configuration_budget");
        return;
    }
    let parsed = (|| {
        let value = text.parse::<toml::Value>().ok()?;
        let table = value.as_table()?;
        if table
            .keys()
            .any(|k| !matches!(k.as_str(), "package" | "dependencies" | "workspace"))
        {
            return None;
        }
        let mut c = Configuration::default();
        if let Some(package) = table.get("package") {
            let package = package.as_table()?;
            if package
                .keys()
                .any(|k| !matches!(k.as_str(), "name" | "version" | "edition" | "build"))
            {
                return None;
            }
            let name = package.get("name")?.as_str()?;
            if !identifier(&name.replace('-', "_")) {
                return None;
            }
            semver::Version::parse(package.get("version")?.as_str()?).ok()?;
            if !matches!(package.get("edition")?.as_str()?, "2018" | "2021" | "2024") {
                return None;
            }
            if let Some(build) = package.get("build") {
                if build.as_bool() != Some(false) {
                    return None;
                }
                c.build_disabled = true;
            }
            c.name = Some(name.to_owned());
        }
        if let Some(workspace) = table.get("workspace") {
            let w = workspace.as_table()?;
            if w.keys()
                .any(|k| !matches!(k.as_str(), "members" | "resolver"))
            {
                return None;
            }
            if w.get("resolver")
                .is_some_and(|r| !matches!(r.as_str(), Some("2" | "3")))
            {
                return None;
            }
            let mut members = vec![];
            let mut seen = BTreeSet::new();
            for v in w.get("members")?.as_array()? {
                let path = v.as_str()?;
                if path.split('/').any(|p| p == "..") {
                    return None;
                }
                let path = relative(b"", path)?;
                if !seen.insert(path.clone()) {
                    return None;
                }
                members.push(String::from_utf8(path).ok()?);
            }
            if members.is_empty() {
                return None;
            }
            c.workspace = Some(members);
        }
        if c.name.is_none() && c.workspace.is_none() {
            return None;
        }
        if let Some(deps) = table.get("dependencies") {
            c.name.as_ref()?;
            let mut keys = BTreeSet::new();
            for (name, value) in deps.as_table()? {
                let key = name.replace('-', "_");
                if !identifier(&key) || !keys.insert(key.clone()) {
                    return None;
                }
                if let Some(version) = value.as_str() {
                    semver::VersionReq::parse(version).ok()?;
                    p.diagnostic("rust_external_dependencies_unresolved");
                    continue;
                }
                let d = value.as_table()?;
                if d.keys().any(|k| !matches!(k.as_str(), "path" | "package")) {
                    return None;
                }
                let path = d.get("path")?.as_str()?;
                if path.is_empty()
                    || path.len() > 4096
                    || path.starts_with('/')
                    || path.split('/').any(str::is_empty)
                    || !path.bytes().all(|b| {
                        b.is_ascii_alphanumeric() || matches!(b, b'/' | b'.' | b'_' | b'-')
                    })
                {
                    return None;
                }
                let package = d
                    .get("package")
                    .map(|v| v.as_str())
                    .unwrap_or(Some(name.as_str()))?;
                if !identifier(&package.replace('-', "_")) {
                    return None;
                }
                c.dependencies.insert(
                    key,
                    Dependency {
                        path: path.into(),
                        package: package.into(),
                    },
                );
            }
        }
        Some(c)
    })();
    if let Some(c) = parsed {
        p.configuration = Some(c);
        p.valid = true;
    } else {
        p.diagnostic("rust_configuration_unsupported");
    }
}
fn location(node: Node<'_>) -> Location {
    Location {
        line: node.start_position().row + 1,
        column: node.start_position().column + 1,
    }
}
fn path(node: Node<'_>, source: &[u8]) -> Option<(Vec<String>, bool)> {
    let mut parts = vec![];
    let mut absolute = false;
    fn walk(
        node: Node<'_>,
        source: &[u8],
        parts: &mut Vec<String>,
        absolute: &mut bool,
        depth: usize,
    ) -> Option<()> {
        if depth > 64 {
            return None;
        }
        match node.kind() {
            "identifier" | "crate" | "self" | "super" => {
                let s = node.utf8_text(source).ok()?;
                if !identifier(s) {
                    return None;
                }
                parts.push(s.into());
            }
            "scoped_identifier" => {
                if let Some(prefix) = node.child_by_field_name("path") {
                    walk(prefix, source, parts, absolute, depth + 1)?;
                } else {
                    *absolute = true;
                }
                walk(
                    node.child_by_field_name("name")?,
                    source,
                    parts,
                    absolute,
                    depth + 1,
                )?;
            }
            _ => return None,
        }
        Some(())
    }
    walk(node, source, &mut parts, &mut absolute, 0)?;
    (parts.len() <= 64).then_some((parts, absolute))
}
/// LM5c review: a file's parse, cacheable or not (the code graph keeps
/// context forms of both).
pub fn parse_any(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
) -> Option<Parsed> {
    parse(raw, source, deadline, file_time).ok()
}
fn parse(raw: &[u8], source: &[u8], deadline: Instant, file_time: Duration) -> Result<Parsed> {
    let mut p = Parsed {
        cacheable: true,
        ..Default::default()
    };
    let Ok(text) = std::str::from_utf8(source) else {
        p.diagnostic("rust_invalid_utf8");
        return Ok(p);
    };
    if basename(raw) == b"Cargo.toml" {
        manifest(text, &mut p);
        return Ok(p);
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
        p.cacheable = false;
        p.diagnostic("rust_time_budget");
        return Ok(p);
    };
    if tree.root_node().has_error() {
        p.diagnostic("rust_parse_errors");
        return Ok(p);
    }
    let mut stack = vec![tree.root_node()];
    let mut nodes = 0;
    let mut excluded = false;
    while let Some(n) = stack.pop() {
        nodes += 1;
        if nodes > 200_000 || Instant::now() >= end {
            p.cacheable = false;
            p.diagnostic("rust_syntax_budget");
            return Ok(p);
        }
        if matches!(
            n.kind(),
            "attribute_item"
                | "inner_attribute_item"
                | "macro_invocation"
                | "macro_definition"
                | "extern_crate_declaration"
        ) {
            excluded = true;
            p.diagnostic("rust_attributes_macros_unsupported");
        }
        let top = n.parent().is_some_and(|p| p.kind() == "source_file");
        if n.kind() == "mod_item" {
            if !top
                || n.child_by_field_name("body").is_some()
                || n.utf8_text(source)?.trim_start().starts_with("unsafe")
            {
                excluded = true;
                p.diagnostic("rust_inline_nested_modules_unsupported");
            } else if let Some(name) = n.child_by_field_name("name") {
                if let Some((parts, absolute)) = path(name, source) {
                    p.binding(parts[0].clone());
                    p.modules.push(Reference {
                        path: parts,
                        absolute,
                        location: location(name),
                        offset: name.start_byte(),
                    });
                } else {
                    excluded = true;
                    p.diagnostic("rust_identifiers_unsupported");
                }
            }
        } else if n.kind() == "use_declaration" {
            if !top {
                p.diagnostic("rust_nested_uses_unsupported");
            } else if let Some(mut arg) = n.child_by_field_name("argument") {
                let alias = if arg.kind() == "use_as_clause" {
                    let name = arg
                        .child_by_field_name("alias")
                        .and_then(|v| v.utf8_text(source).ok())
                        .map(str::to_owned);
                    arg = arg.child_by_field_name("path").unwrap_or(arg);
                    name
                } else {
                    None
                };
                if let Some((parts, absolute)) = path(arg, source) {
                    let binding = alias.unwrap_or_else(|| parts.last().unwrap().clone());
                    if binding != "_" && !identifier(&binding) {
                        p.opaque_bindings = true;
                        p.diagnostic("rust_identifiers_unsupported");
                        // The path alone is insufficient: the complete use form
                        // must be inside the declared subset, even when absolute.
                        continue;
                    } else {
                        p.binding(binding);
                    }
                    p.uses.push(Reference {
                        path: parts,
                        absolute,
                        location: location(arg),
                        offset: arg.start_byte(),
                    });
                } else {
                    p.opaque_bindings = true;
                    p.diagnostic("rust_use_forms_unsupported");
                }
            }
        } else if top {
            if let Some(name) = n.child_by_field_name("name") {
                let name = name.utf8_text(source)?;
                if identifier(name) {
                    p.binding(name.into());
                } else {
                    p.opaque_bindings = true;
                }
            }
        }
        if p.modules.len() + p.uses.len() > RECORDS {
            p.cacheable = false;
            p.diagnostic("rust_record_budget");
            excluded = true;
            break;
        }
        let mut cursor = n.walk();
        stack.extend(n.named_children(&mut cursor));
    }
    p.modules.sort_by_key(|r| r.offset);
    p.uses.sort_by_key(|r| r.offset);
    p.valid = !excluded;
    Ok(p)
}
#[derive(Clone)]
struct Context {
    package: Vec<u8>,
    root: Vec<u8>,
    file: Vec<u8>,
    module: Vec<String>,
    directory: Vec<u8>,
    proof: Vec<Vec<u8>>,
    declaration: Option<Vec<u8>>,
}
struct Input {
    source: Vec<u8>,
    target: Vec<u8>,
    reference: Reference,
    kind: &'static str,
    resolver: &'static str,
    module: String,
    proof: Vec<Vec<u8>>,
    target_location: Option<Vec<u8>>,
}
fn retain_input(inputs: &mut Vec<Input>, input: Input, bytes: &mut usize) -> bool {
    let size = input.source.len()
        + input.target.len()
        + input.module.len()
        + input.reference.path.iter().map(String::len).sum::<usize>()
        + input.proof.iter().map(Vec::len).sum::<usize>()
        + 256;
    if inputs.len() >= RECORDS || *bytes + size > EVIDENCE_BYTES {
        return false;
    }
    *bytes += size;
    inputs.push(input);
    true
}
pub struct Analyzer {
    deadline: Instant,
    remaining: usize,
    records: usize,
    candidates: usize,
    parsed: BTreeMap<Vec<u8>, Parsed>,
    diagnostics: BTreeMap<String, usize>,
    observations: crate::common::Observations,
    /// A file's own parse time (100 ms; the code graph gives more, LM3c review).
    file_time: Duration,
    /// LM3c review: the code graph counts file pairs, not evidence bytes (None:
    /// the project graph's budgets).
    pair_budget: Option<usize>,
}
impl Analyzer {
    /// The code graph's analyzer (LM3c): its results depend on its input only,
    /// `deadline` and `file_time` being safety limits the caller sets far above
    /// normal use, not the 3-second scan and 100 ms file budgets (a background
    /// child parses slowly). It counts file pairs up to `PAIR_BUDGET` instead of
    /// evidence bytes; the byte and resolution budgets are unchanged.
    pub fn for_architecture(deadline: Instant, file_time: Duration) -> Self {
        Self {
            deadline,
            file_time,
            pair_budget: Some(PAIR_BUDGET),
            ..Self::new(deadline)
        }
    }
    pub fn new(deadline: Instant) -> Self {
        Self {
            deadline: deadline.min(Instant::now() + Duration::from_secs(3)),
            remaining: 32 * 1024 * 1024,
            records: RECORDS,
            candidates: 0,
            parsed: BTreeMap::new(),
            diagnostics: BTreeMap::new(),
            observations: Default::default(),
            file_time: Duration::from_millis(100),
            pair_budget: None,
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
    ) -> Result<Option<Parsed>> {
        if !supported(raw) {
            return Ok(None);
        }
        self.candidates += usize::from(raw.ends_with(b".rs"));
        let reason = if kind != "regular" {
            Some("rust_nonregular_files")
        } else if length.is_none_or(|n| n > 1024 * 1024) {
            Some("rust_file_budget")
        } else if length.unwrap() > self.remaining {
            Some("rust_scan_budget")
        } else if Instant::now() >= self.deadline {
            Some("rust_time_budget")
        } else {
            None
        };
        if let Some(code) = reason {
            self.diagnostic_at(raw, code);
            return Ok(None);
        }
        self.remaining -= length.unwrap();
        let mut p = if let Some(p) = retained {
            p
        } else if let Some(bytes) = source {
            parse(raw, bytes, self.deadline, self.file_time)?
        } else {
            self.diagnostic_at(raw, "rust_analysis_unavailable");
            return Ok(None);
        };
        let count = p.modules.len() + p.uses.len();
        if count > self.records {
            p.modules.clear();
            p.uses.clear();
            p.valid = false;
            p.cacheable = false;
            p.diagnostic("rust_record_budget");
        } else {
            self.records -= count;
        }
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
        let manifests: BTreeMap<_, _> = files
            .keys()
            .filter(|r| basename(r) == b"Cargo.toml")
            .map(|r| (parent(r).to_vec(), r.clone()))
            .collect();
        let works: BTreeMap<_, _> = manifests
            .iter()
            .filter(|(_, m)| {
                parsed
                    .get(*m)
                    .and_then(|p| p.configuration.as_ref())
                    .is_some_and(|c| c.workspace.is_some())
            })
            .map(|(r, m)| (r.clone(), m.clone()))
            .collect();
        let custom_roots: BTreeSet<_> = files
            .keys()
            .filter(|raw| raw.ends_with(b".cargo/config") || raw.ends_with(b".cargo/config.toml"))
            .map(|raw| parent(parent(raw)).to_vec())
            .collect();
        let mut configs = BTreeMap::new();
        let mut proofs = BTreeMap::new();
        if manifests.len() > 512 {
            self.diagnostic_at(b"Cargo.toml", "rust_configuration_budget");
        } else {
            for (root, manifest) in &manifests {
                if Instant::now() >= self.deadline {
                    self.diagnostic_at(manifest, "rust_time_budget");
                    break;
                }
                let result = (|| {
                    let p = parsed
                        .get(manifest)
                        .filter(|p| p.valid)
                        .ok_or("rust_configuration_unavailable")?;
                    let c = p
                        .configuration
                        .as_ref()
                        .ok_or("rust_configuration_unavailable")?;
                    c.name.as_ref().ok_or("rust_virtual_workspace")?;
                    if !c.build_disabled && files.contains_key(&join(root, b"build.rs")) {
                        return Err("rust_build_configuration_unsupported");
                    }
                    if custom_roots.iter().any(|r| within(root, r)) {
                        return Err("rust_custom_configuration_unsupported");
                    }
                    if manifests.iter().any(|(ancestor, m)| {
                        ancestor != root
                            && within(root, ancestor)
                            && !parsed.get(m).is_some_and(|p| p.valid)
                    }) {
                        return Err("rust_workspace_unavailable");
                    }
                    let mut proof = vec![manifest.clone()];
                    if let Some((wr, wm)) = nearest(root, &works) {
                        let w = parsed
                            .get(wm)
                            .filter(|p| p.valid)
                            .and_then(|p| p.configuration.as_ref())
                            .ok_or("rust_workspace_unavailable")?;
                        let members = w.workspace.as_ref().ok_or("rust_workspace_unavailable")?;
                        let roots: Vec<_> =
                            members.iter().map(|p| join(wr, p.as_bytes())).collect();
                        if !(roots.contains(root) || wr == root && w.name.is_some()) {
                            return Err("rust_workspace_membership_unsupported");
                        }
                        if roots.iter().any(|r| {
                            manifests
                                .get(r)
                                .and_then(|m| parsed.get(m))
                                .filter(|p| p.valid)
                                .and_then(|p| p.configuration.as_ref())
                                .and_then(|c| c.name.as_ref())
                                .is_none()
                        }) {
                            return Err("rust_workspace_unavailable");
                        }
                        proof.push(wm.clone());
                    }
                    Ok((c.clone(), proof))
                })();
                match result {
                    Ok((c, p)) => {
                        configs.insert(root.clone(), c);
                        proofs.insert(root.clone(), p);
                    }
                    Err("rust_virtual_workspace") => {}
                    Err(code) => self.diagnostic_at(manifest, code),
                }
            }
        }
        let mut contexts = BTreeMap::<Vec<u8>, Vec<Context>>::new();
        let mut by_module = BTreeMap::<(Vec<u8>, Vec<String>), Context>::new();
        let mut inputs = vec![];
        let mut input_bytes = 0usize;
        let mut work = 0usize;
        let mut queue = VecDeque::new();
        let mut ownership_complete = true;
        for root in configs.keys() {
            for name in [b"src/lib.rs".as_slice(), b"src/main.rs"] {
                let file = join(root, name);
                if files.contains_key(&file) {
                    queue.push_back(Context {
                        package: root.clone(),
                        root: file.clone(),
                        file,
                        module: vec![],
                        directory: join(root, b"src"),
                        proof: proofs[root].clone(),
                        declaration: None,
                    });
                }
            }
        }
        while let Some(c) = queue.pop_front() {
            work += 1;
            if work > 20_000 || Instant::now() >= self.deadline {
                self.diagnostic_at(&c.file, "rust_module_budget");
                ownership_complete = false;
                break;
            }
            let Some(p) = parsed
                .get(&c.file)
                .filter(|p| p.valid && files.get(&c.file) == Some(&"regular"))
            else {
                self.diagnostic_at(&c.file, "rust_module_unavailable");
                continue;
            };
            if nearest(&c.file, &manifests).map(|x| x.0) != Some(&c.package) {
                self.diagnostic_at(&c.file, "rust_nested_package_unsupported");
                continue;
            }
            contexts.entry(c.file.clone()).or_default().push(c.clone());
            by_module.insert((c.root.clone(), c.module.clone()), c.clone());
            for r in &p.modules {
                work += 1;
                if work > 2_000_000
                    || Instant::now() >= self.deadline
                    || queue.len() + by_module.len() >= 20_000
                {
                    self.diagnostic_at(&c.file, "rust_module_budget");
                    ownership_complete = false;
                    break;
                }
                if c.module.len() >= 64 {
                    self.diagnostic_at(&c.file, "rust_module_budget");
                    ownership_complete = false;
                    continue;
                }
                let name = &r.path[0];
                if p.bindings.get(name) != Some(&1) || p.opaque_bindings {
                    self.diagnostic_at(&c.file, "rust_binding_ambiguity");
                    continue;
                }
                let base = join(&c.directory, name.as_bytes());
                let a = [base.as_slice(), b".rs"].concat();
                let b = join(&base, b"mod.rs");
                let candidates: Vec<_> = [a, b]
                    .into_iter()
                    .filter(|v| files.contains_key(v))
                    .collect();
                if candidates.len() != 1 {
                    self.diagnostic_at(
                        &c.file,
                        if candidates.is_empty() {
                            "rust_module_unresolved"
                        } else {
                            "rust_ambiguous_modules"
                        },
                    );
                    continue;
                }
                let target = &candidates[0];
                if files[target] != "regular"
                    || !parsed.get(target).is_some_and(|p| p.valid)
                    || nearest(target, &manifests).map(|x| x.0) != Some(&c.package)
                {
                    self.diagnostic_at(&c.file, "rust_module_unavailable");
                    continue;
                }
                let mut module = c.module.clone();
                module.push(name.clone());
                let mut proof = c.proof.clone();
                proof.push(c.file.clone());
                let input = Input {
                    source: c.file.clone(),
                    target: target.clone(),
                    reference: r.clone(),
                    kind: "rust_module",
                    resolver: "rust_file_module",
                    module: format!("crate::{}", module.join("::")),
                    proof: proof.clone(),
                    target_location: Some(c.file.clone()),
                };
                if !retain_input(&mut inputs, input, &mut input_bytes) {
                    self.diagnostic_at(&c.file, "rust_evidence_budget");
                    ownership_complete = false;
                    break;
                }
                queue.push_back(Context {
                    package: c.package.clone(),
                    root: c.root.clone(),
                    file: target.clone(),
                    module,
                    directory: base,
                    proof,
                    declaration: Some(c.file.clone()),
                });
            }
        }
        if !ownership_complete {
            // Unvisited declarations may establish additional owners for files
            // already visited. Never publish uniqueness from a partial walk.
            contexts.clear();
            by_module.clear();
            inputs.clear();
        }
        for (source, p) in &parsed {
            if !source.ends_with(b".rs") {
                continue;
            }
            let Some(cs) = contexts.get(source) else {
                if !p.modules.is_empty() || !p.uses.is_empty() {
                    self.diagnostic_at(source, "rust_crate_membership_unavailable");
                }
                continue;
            };
            if cs.len() != 1 {
                self.diagnostic_at(source, "rust_ambiguous_ownership");
                continue;
            }
            let c = &cs[0];
            for r in &p.uses {
                work += 1;
                if work > 2_000_000 || Instant::now() >= self.deadline {
                    self.diagnostic_at(source, "rust_resolution_budget");
                    break;
                }
                let result = (|| {
                    let first = r.path.first().ok_or("rust_use_unresolved")?;
                    if !r.absolute && matches!(first.as_str(), "crate" | "self" | "super") {
                        let mut logical = if first == "crate" {
                            vec![]
                        } else {
                            c.module.clone()
                        };
                        let mut skip = 1;
                        if first == "super" {
                            logical.pop().ok_or("rust_use_unresolved")?;
                            while r.path.get(skip).is_some_and(|s| s == "super") {
                                logical.pop().ok_or("rust_use_unresolved")?;
                                skip += 1;
                            }
                        }
                        logical.extend_from_slice(&r.path[skip..]);
                        while !logical.is_empty() {
                            if let Some(target) = by_module.get(&(c.root.clone(), logical.clone()))
                            {
                                if contexts[&target.file].len() != 1 {
                                    return Err("rust_ambiguous_ownership");
                                }
                                let mut proof = c.proof.clone();
                                proof.extend(target.proof.clone());
                                return Ok((
                                    target.file.clone(),
                                    format!("crate::{}", logical.join("::")),
                                    proof,
                                    target.declaration.clone(),
                                    "rust_qualified_module_input",
                                ));
                            }
                            logical.pop();
                        }
                        return Err("rust_use_unresolved");
                    }
                    if matches!(first.as_str(), "std" | "core" | "alloc") {
                        return Err("rust_external_uses_unresolved");
                    }
                    if !r.absolute && !c.module.is_empty() {
                        return Err("rust_nested_dependency_use_unsupported");
                    }
                    if !r.absolute
                        && (p.bindings.contains_key(first)
                            || p.opaque_bindings
                            || c.module.iter().any(|s| s == first))
                    {
                        return Err("rust_binding_ambiguity");
                    }
                    let dep = configs[&c.package]
                        .dependencies
                        .get(first)
                        .ok_or("rust_external_uses_unresolved")?;
                    let root = relative(&c.package, &dep.path)
                        .ok_or("rust_dependency_path_unsupported")?;
                    let config = configs
                        .get(&root)
                        .ok_or("rust_dependency_configuration_unavailable")?;
                    if config.name.as_ref() != Some(&dep.package) {
                        return Err("rust_dependency_package_mismatch");
                    }
                    if nearest(&root, &works).map(|x| x.0)
                        != nearest(&c.package, &works).map(|x| x.0)
                    {
                        return Err("rust_workspace_membership_unsupported");
                    }
                    let target = join(&root, b"src/lib.rs");
                    if contexts.get(&target).is_none_or(|cs| cs.len() != 1) {
                        return Err("rust_dependency_root_unavailable");
                    }
                    let mut proof = c.proof.clone();
                    proof.extend(proofs[&root].clone());
                    Ok((target, first.clone(), proof, None, "rust_local_crate_input"))
                })();
                match result {
                    Ok((target, module, proof, loc, resolver)) => {
                        if source == &target {
                            self.diagnostic_at(source, "rust_self_inputs_omitted");
                            continue;
                        }
                        let input = Input {
                            source: source.clone(),
                            target,
                            reference: r.clone(),
                            kind: "rust_use",
                            resolver,
                            module,
                            proof,
                            target_location: loc,
                        };
                        if !retain_input(&mut inputs, input, &mut input_bytes) {
                            self.diagnostic_at(source, "rust_evidence_budget");
                            break;
                        }
                    }
                    Err(code) => self.diagnostic_at(source, code),
                }
            }
        }
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        let mut kinds = BTreeMap::new();
        let mut bytes = 0;
        let mut count = 0;
        for mut input in inputs {
            if contexts.get(&input.source).is_none_or(|c| c.len() != 1)
                || contexts.get(&input.target).is_none_or(|c| c.len() != 1)
            {
                self.diagnostic_at(&input.source, "rust_ambiguous_ownership");
                continue;
            }
            count += 1;
            if count > self.pair_budget.unwrap_or(RECORDS) || Instant::now() >= self.deadline {
                self.diagnostic_at(&input.source, "rust_evidence_budget");
                break;
            }
            // The code graph keeps the pair, not the proof (LM3c review).
            let lean = self.pair_budget.is_some();
            input.proof.sort();
            input.proof.dedup();
            let sa = &membership[&input.source];
            let ta = &membership[&input.target];
            let mut h = Sha256::new();
            for f in [
                b"rust-input-edge-v1".as_slice(),
                sa.as_bytes(),
                ta.as_bytes(),
                input.kind.as_bytes(),
            ] {
                hash_field(&mut h, f);
            }
            let edge = format!("edge:{project}:{:x}", h.finalize());
            let mut h = Sha256::new();
            for f in [
                b"rust-input-evidence-v1".as_slice(),
                project.as_bytes(),
                &input.source,
                &input.target,
                input.kind.as_bytes(),
                &(input.reference.offset as u64).to_be_bytes(),
            ] {
                hash_field(&mut h, f);
            }
            let item = Evidence {
                id: format!("evidence:{project}:{:x}", h.finalize()),
                source_file_id: identity("file", project, &input.source),
                source_location: input.reference.location,
                import_specifier: format!(
                    "{}{}",
                    if input.reference.absolute { "::" } else { "" },
                    input.reference.path.join("::")
                ),
                target_file_id: identity("file", project, &input.target),
                resolver_kind: input.resolver.into(),
                target_location: None,
                module_evidence_file_id: input
                    .target_location
                    .as_ref()
                    .map(|r| identity("file", project, r)),
                target_module: Some(input.module),
                symbol_usr: None,
                configuration_file_ids: (!lean).then(|| {
                    input
                        .proof
                        .iter()
                        .map(|r| identity("file", project, r))
                        .collect()
                }),
                specifier_suffix: None,
                confidence: None,
            };
            let size = if lean {
                0
            } else {
                serde_json::to_vec(&item)
                    .expect("serializable evidence")
                    .len()
            };
            if bytes + size > EVIDENCE_BYTES {
                self.diagnostic_at(&input.source, "rust_evidence_budget");
                break;
            }
            bytes += size;
            evidence.entry(edge.clone()).or_default().push(item);
            endpoints.insert(edge.clone(), (sa.clone(), ta.clone()));
            kinds.insert(edge, input.kind);
        }
        let edges = evidence
            .iter()
            .map(|(id, items)| Edge {
                id: id.clone(),
                source_area_id: endpoints[id].0.clone(),
                target_area_id: endpoints[id].1.clone(),
                kind: kinds[id],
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
        "rust_configuration_unsupported" => "Cargo configuration is outside the literal package/dependency/workspace subset; this scope is withheld.",
        "rust_configuration_unavailable" | "rust_dependency_configuration_unavailable" => "The required regular supported Cargo manifest is unavailable.",
        "rust_workspace_unavailable" => "An ancestor workspace or one of its explicit members is unsupported or unavailable; member resolution is withheld.",
        "rust_workspace_membership_unsupported" => "This package or dependency is outside explicit supported workspace membership.",
        "rust_build_configuration_unsupported" => "An observed build.rs can change crate inputs; build scripts are unsupported unless explicitly disabled.",
        "rust_custom_configuration_unsupported" => "Observed ancestor .cargo configuration can change build flags and inputs; this scope is withheld.",
        "rust_attributes_macros_unsupported" => "Attributes, conditional configuration, macros or extern crate make file membership/bindings uncertain; the file is withheld.",
        "rust_inline_nested_modules_unsupported" => "Inline, nested or unsafe module forms are outside the file-module subset.",
        "rust_identifiers_unsupported" => "Raw or non-ASCII identifiers are outside this static input subset.",
        "rust_use_forms_unsupported" => "Grouped, glob or unsupported use paths are omitted; their bindings are not inferred.",
        "rust_nested_uses_unsupported" => "Function/block imports are outside unconditional module-level input analysis.",
        "rust_nested_dependency_use_unsupported" => "Bare dependency paths in nested modules are omitted; only explicit absolute dependency paths are supported there.",
        "rust_binding_ambiguity" => "Observed bindings can shadow or duplicate this module/crate name; no target is guessed.",
        "rust_ambiguous_modules" => "Both name.rs and name/mod.rs are observed; module-file selection is ambiguous.",
        "rust_ambiguous_ownership" => "A source file belongs to several observed crate/module contexts; its relationships are withheld.",
        "rust_crate_membership_unavailable" => "This source is not reachable from a supported conventional Cargo root through proven file modules.",
        "rust_module_unavailable" | "rust_nested_package_unsupported" => "A module input is invalid, nonregular, unavailable or crosses a nested Cargo boundary.",
        "rust_module_unresolved" | "rust_use_unresolved" => "No supported observed module-file prefix resolves this declaration/use.",
        "rust_dependency_package_mismatch" => "The path dependency's explicit package name does not match the target Cargo package.",
        "rust_dependency_path_unsupported" => "The literal dependency path is unsafe or escapes the repository.",
        "rust_dependency_root_unavailable" => "The dependency lacks an unambiguous regular supported src/lib.rs crate root.",
        "rust_external_dependencies_unresolved" | "rust_external_uses_unresolved" => "External/standard crates are not resolved, fetched or inferred from matching names.",
        "rust_self_inputs_omitted" => "Inputs pointing to the source file itself are omitted.",
        "rust_invalid_utf8" | "rust_parse_errors" => "Invalid UTF-8 or Rust syntax withholds the entire affected file.",
        "rust_nonregular_files" => "Rust source/configuration symlinks and gitlinks are never parsed or followed.",
        "rust_file_budget" => "Rust source exceeds the 1 MiB parse limit or its bytes are unavailable.",
        "rust_configuration_budget" => "Rust manifests exceed 64 KiB or 512 observed Cargo boundaries; affected resolution is withheld.",
        "rust_scan_budget" => "Rust input exceeds the shared 32 MiB scan allowance.",
        "rust_time_budget" | "rust_syntax_budget" => "Rust parsing exceeded the 3-second adapter, 100-ms file or 200,000-node allowance.",
        "rust_record_budget" => "Retained Rust references exceed the shared 50,000-record allowance; truncated extraction is retried later.",
        "rust_module_budget" | "rust_resolution_budget" => "Rust module resolution reached its time, depth, context or work allowance; further inputs are omitted.",
        "rust_evidence_budget" => "Rust inputs reached the 50,000-record or 16 MiB retained-input/evidence allowance.",
        _ => "Rust static input analysis is unavailable for this observation; compiler/build membership remains unverified.",
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn incomplete_ownership_walk_cannot_publish_unique_owners() {
        let mut a = Analyzer::new(deadline());
        let mut files = BTreeMap::new();
        let mut membership = BTreeMap::new();
        let mut lib = Parsed {
            valid: true,
            ..Default::default()
        };
        for i in 0..10_000 {
            let name = format!("m{i}");
            lib.binding(name.clone());
            lib.modules.push(Reference {
                path: vec![name.clone()],
                absolute: false,
                location: Location {
                    line: i + 1,
                    column: 5,
                },
                offset: i,
            });
            a.parsed.insert(
                format!("src/{name}.rs").into_bytes(),
                Parsed {
                    valid: true,
                    ..Default::default()
                },
            );
        }
        let mut main = Parsed {
            valid: true,
            ..Default::default()
        };
        main.binding("m0".into());
        main.modules.push(lib.modules[0].clone());
        a.parsed.insert(b"src/lib.rs".to_vec(), lib);
        a.parsed.insert(b"src/main.rs".to_vec(), main);
        a.parsed.insert(
            b"Cargo.toml".to_vec(),
            parse(
                b"Cargo.toml",
                b"[package]\nname='app'\nversion='1.0.0'\nedition='2021'",
                deadline(),
                Duration::from_millis(100),
            )
            .unwrap(),
        );
        for raw in a.parsed.keys() {
            files.insert(raw.clone(), "regular");
            membership.insert(raw.clone(), "area".to_owned());
        }
        let result = a.finish("fixture", &files, &membership);
        assert!(result
            .diagnostics
            .iter()
            .any(|d| d.code == "rust_module_budget"));
        assert!(
            result.edges.is_empty(),
            "partial traversal cannot establish unique ownership"
        );
    }
    use super::*;
    fn deadline() -> Instant {
        Instant::now() + Duration::from_secs(3)
    }
    #[test]
    fn literal_configuration_rejects_unknown_targets_and_accepts_renaming() {
        let positive=b"[package]\nname=\"app\"\nversion=\"0.1.0\"\nedition=\"2021\"\n[dependencies]\ndata={path=\"../model\",package=\"model\"}\n";
        let p = parse(
            b"Cargo.toml",
            positive,
            deadline(),
            Duration::from_millis(100),
        )
        .unwrap();
        assert!(p.valid);
        assert_eq!(
            p.configuration.unwrap().dependencies["data"].package,
            "model"
        );
        for suffix in [
            "[features]\nyes=[]\n",
            "[lib]\npath=\"src/lib.rs\"\n",
            "[workspace]\nmembers=[\"crates/*\"]\n",
        ] {
            let mut p = Parsed::default();
            manifest(
                &format!("[package]\nname=\"app\"\nversion=\"1\"\nedition=\"2021\"\n{suffix}"),
                &mut p,
            );
            assert!(!p.valid);
        }
    }
    #[test]
    fn parser_separates_top_level_paths_from_nested_and_conditional_forms() {
        let p = parse(
            b"src/lib.rs",
            b"mod model; use crate::model::Store as Alias; fn run(){use crate::model::Store;}",
            deadline(),
            Duration::from_millis(100),
        )
        .unwrap();
        assert!(p.valid);
        assert_eq!(p.modules.len(), 1);
        assert_eq!(p.uses.len(), 1);
        assert_eq!(p.uses[0].path, ["crate", "model", "Store"]);
        assert!(p.bindings.contains_key("Alias"));
        assert!(p.diagnostics.contains_key("rust_nested_uses_unsupported"));
        assert!(
            !parse(
                b"src/lib.rs",
                b"#[cfg(unix)] mod model;",
                deadline(),
                Duration::from_millis(100),
            )
            .unwrap()
            .valid
        );
        let deep = format!("use crate::{}::Store;", vec!["module"; 1000].join("::"));
        let p = parse(
            b"src/lib.rs",
            deep.as_bytes(),
            deadline(),
            Duration::from_millis(100),
        )
        .unwrap();
        assert!(p.uses.is_empty());
        assert!(p.diagnostics.contains_key("rust_use_forms_unsupported"));
    }
    #[test]
    fn retained_reference_limit_is_shared_across_observations() {
        let r = Reference {
            path: vec!["model".into()],
            absolute: false,
            location: Location { line: 1, column: 5 },
            offset: 0,
        };
        let p = Parsed {
            modules: vec![r; 30_000],
            valid: true,
            cacheable: true,
            ..Default::default()
        };
        let mut a = Analyzer::new(deadline());
        assert!(a
            .observe(b"first.rs", "regular", None, Some(p.clone()), Some(1))
            .unwrap()
            .is_some());
        assert!(a
            .observe(b"second.rs", "regular", None, Some(p), Some(1))
            .unwrap()
            .is_none());
        assert!(!a.parsed[b"second.rs".as_slice()].valid);
        assert!(a.observations.paths[b"second.rs".as_slice()].contains_key("rust_record_budget"));
        assert_eq!(a.records, 20_000);
    }
    #[test]
    fn resource_and_configuration_limits_keep_source_attribution() {
        let mut a = Analyzer::new(deadline());
        a.remaining = 0;
        assert!(a
            .observe(b"main.rs", "regular", Some(b"mod m;"), None, Some(6))
            .unwrap()
            .is_none());
        assert!(a.observations.paths[b"main.rs".as_slice()].contains_key("rust_scan_budget"));
        a.deadline = Instant::now();
        assert!(a
            .observe(b"tiny.rs", "regular", Some(b""), None, Some(0))
            .unwrap()
            .is_none());
        assert!(a.observations.paths[b"tiny.rs".as_slice()].contains_key("rust_time_budget"));
        let files = (0..513)
            .map(|i| (format!("pkg{i}/Cargo.toml").into_bytes(), "regular"))
            .collect();
        let a = Analyzer::new(deadline());
        let result = a.finish("fixture", &files, &BTreeMap::new());
        assert!(result.edges.is_empty());
        assert!(result
            .diagnostics
            .iter()
            .any(|d| d.code == "rust_configuration_budget"));
    }
    #[test]
    fn local_path_normalization_and_pending_input_bytes_are_bounded() {
        assert_eq!(
            relative(b"crates/app", "../model"),
            Some(b"crates/model".to_vec())
        );
        assert!(relative(b"", "../outside").is_none());
        assert!(relative(b"app", "/outside").is_none());
        assert!(relative(b"app", "../bad?path").is_none());
        let input = Input {
            source: b"a.rs".to_vec(),
            target: b"b.rs".to_vec(),
            reference: Reference {
                path: vec!["b".into()],
                absolute: false,
                location: Location { line: 1, column: 1 },
                offset: 0,
            },
            kind: "rust_module",
            resolver: "rust_file_module",
            module: "crate::b".into(),
            proof: vec![],
            target_location: None,
        };
        let mut inputs = vec![];
        let mut bytes = EVIDENCE_BYTES;
        assert!(!retain_input(&mut inputs, input, &mut bytes));
        assert!(inputs.is_empty());
    }
}
