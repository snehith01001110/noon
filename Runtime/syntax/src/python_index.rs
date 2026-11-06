//! Static Python import evidence. Repository Python/configuration is never executed.
use crate::{
    common::{hash_field, identity, Diagnostic},
    js_index::{Analysis, Edge, Evidence, Location},
};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    ops::ControlFlow,
    time::{Duration, Instant},
};
use tree_sitter::{Node, ParseOptions, Parser};

pub const SETTINGS: &str = "python-v2/tree-sitter-python-0.25.0/static-regular-packages/top-level-imports/nearest-package-boundary/hatch-membership-setuptools-literal/CPython312-reserved/1MiB-32MiB-50000/3s-100ms/nodes-200000";
pub const SCOPE: &str = "Python static syntax: unconditional module-level import/from statements resolved to exact inventory-local .py modules or regular package __init__.py files. Root/conventional src layouts and bounded literal Hatch/setuptools roots are supported within the nearest package configuration boundary; explicit package names/paths restrict targets. Legacy setup.py/setup.cfg, custom build backends, unsupported package filters/rewrites and unavailable configuration withhold that scope. Evidence records manifest/initializer provenance. From-import evidence names the base module, not guessed symbol/submodule bindings. Namespace packages, conditional/function imports, dynamic loaders, observed custom import state, ambiguous roots and external modules remain unresolved/partial. Known CPython 3.12 built-in/frozen names are conservatively reserved. Direct imported aliases are checked for sys import-state access; arbitrary data flow and runtime behavior are not evaluated. This is a static source relationship, not proof of interpreter search paths or execution. No Python, setup.py, package manager, build or repository script is run.";
const RECORDS: usize = 50_000;
const EVIDENCE_BYTES: usize = 16 * 1024 * 1024;

#[derive(Clone, Serialize, Deserialize)]
struct Import {
    module: String,
    location: Location,
    offset: usize,
    from: bool,
    /// MS3: an import only the code graph's permissive mode reads (inside a
    /// function, a condition or a `try`; in a file that changes the import
    /// machinery): resolved as `likely`.
    #[serde(default)]
    likely: bool,
}
#[derive(Default, Clone, Serialize, Deserialize)]
pub struct Parsed {
    imports: Vec<Import>,
    diagnostics: BTreeMap<String, usize>,
    roots: Option<Vec<String>>,
    #[serde(default)]
    packages: Option<BTreeSet<String>>,
    #[serde(default)]
    allowed_paths: Option<Vec<String>>,
    unsafe_scope: bool,
    cacheable: bool,
}
impl Parsed {
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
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
pub fn supported(raw: &[u8]) -> bool {
    raw.ends_with(b".py") || basename(raw) == b"pyproject.toml"
}
fn within(path: &[u8], root: &[u8]) -> bool {
    root.is_empty()
        || path
            .strip_prefix(root)
            .is_some_and(|rest| rest.first() == Some(&b'/'))
}
fn join(root: &[u8], tail: &[u8]) -> Vec<u8> {
    if tail.is_empty() {
        root.to_vec()
    } else if root.is_empty() {
        tail.to_vec()
    } else {
        [root, b"/", tail].concat()
    }
}
fn valid_path(path: &str) -> bool {
    path.is_empty()
        || (path.len() <= 4096
            && path.split('/').all(|s| {
                !s.is_empty()
                    && s != "."
                    && s != ".."
                    && s.bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
            }))
}
fn identifier(s: &str) -> bool {
    let mut bytes = s.bytes();
    bytes
        .next()
        .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
        && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'_')
}
fn module_text(n: Node<'_>, source: &[u8]) -> Option<String> {
    let s: String = n
        .utf8_text(source)
        .ok()?
        .chars()
        .filter(|c| !c.is_ascii_whitespace())
        .collect();
    let rest = s.trim_start_matches('.');
    (s.len() <= 4096
        && s.bytes().filter(|b| *b == b'.').count() <= 64
        && (rest.is_empty() || rest.split('.').all(identifier)))
    .then_some(s)
}
fn record(p: &mut Parsed, n: Node<'_>, source: &[u8], from: bool, starts: &[usize]) {
    let Some(module) = module_text(n, source) else {
        p.diagnostic("python_module_name_unsupported");
        return;
    };
    if p.imports.len() >= RECORDS {
        p.diagnostic("python_record_budget");
        return;
    }
    // Tree-sitter uses LF rows; Python universal newlines include lone CR too.
    let offset = n.start_byte();
    let line = starts.partition_point(|s| *s <= offset);
    let start = starts[line - 1];
    p.imports.push(Import {
        module,
        location: Location {
            line,
            column: offset - start + 1,
        },
        offset,
        from,
        likely: false,
    });
}
fn config(source: &[u8]) -> Parsed {
    let mut p = Parsed {
        cacheable: true,
        ..Parsed::default()
    };
    if source.len() > 64 * 1024 {
        p.diagnostic("python_configuration_unsupported");
        return p;
    }
    let Some(v) = std::str::from_utf8(source)
        .ok()
        .and_then(|s| s.parse::<toml::Value>().ok())
    else {
        p.diagnostic("python_configuration_unsupported");
        return p;
    };
    let at = |keys: &[&str]| keys.iter().try_fold(&v, |value, key| value.get(*key));
    if let Some(build) = v.get("build-system") {
        let supported_backend = build
            .get("build-backend")
            .and_then(|v| v.as_str())
            .is_some_and(|b| {
                matches!(
                    b,
                    "hatchling.build"
                        | "setuptools.build_meta"
                        | "setuptools.build_meta:__legacy__"
                )
            });
        if !build.is_table() || !supported_backend || build.get("backend-path").is_some() {
            p.diagnostic("python_configuration_unsupported");
            return p;
        }
    }
    // Only the supported nested tables may influence package roots. Invalid
    // table types and unimplemented rewrites must not fall back to src guesses.
    for keys in [
        vec!["tool"],
        vec!["tool", "hatch"],
        vec!["tool", "hatch", "build"],
        vec!["tool", "hatch", "build", "targets"],
    ] {
        if at(&keys).is_some_and(|v| !v.is_table()) {
            p.diagnostic("python_configuration_unsupported");
            return p;
        }
    }
    let mut roots = vec![String::new(), "src".into()];
    let hatch = at(&["tool", "hatch", "build", "targets", "wheel"]);
    let setuptools = at(&["tool", "setuptools"]);
    // Unsupported rewrites/custom layouts must not silently use conventional roots.
    if hatch.is_some_and(|v| !v.is_table())
        || setuptools.is_some_and(|v| !v.is_table())
        || at(&["tool", "poetry"]).is_some()
        || at(&["tool", "pdm", "build"]).is_some()
        || at(&["tool", "hatch", "build", "sources"]).is_some()
        || at(&["tool", "hatch", "build", "hooks"]).is_some()
        || (hatch.is_some() && setuptools.is_some())
        || at(&["tool", "hatch", "build"])
            .and_then(|v| v.as_table())
            .is_some_and(|t| t.keys().any(|k| k != "targets"))
    {
        p.diagnostic("python_configuration_unsupported");
        return p;
    }
    if let Some(wheel) = hatch {
        if wheel
            .as_table()
            .is_some_and(|t| t.keys().any(|k| k != "packages"))
        {
            p.diagnostic("python_configuration_unsupported");
            return p;
        }
        if let Some(packages) = wheel.get("packages") {
            let Some(values) = packages
                .as_array()
                .filter(|a| !a.is_empty() && a.len() <= 128)
            else {
                p.diagnostic("python_configuration_unsupported");
                return p;
            };
            roots = vec![String::new()];
            let mut packages = BTreeSet::new();
            let mut allowed_paths = Vec::new();
            for value in values {
                let Some(path) = value.as_str().filter(|s| !s.is_empty() && valid_path(s)) else {
                    p.diagnostic("python_configuration_unsupported");
                    return p;
                };
                let base = path.rsplit_once('/').map_or("", |(base, _)| base);
                let name = path.rsplit('/').next().unwrap();
                if !identifier(name) {
                    p.diagnostic("python_configuration_unsupported");
                    return p;
                }
                packages.insert(name.to_owned());
                allowed_paths.push(path.to_owned());
                roots.push(base.into());
            }
            p.packages = Some(packages);
            p.allowed_paths = Some(allowed_paths);
        }
    }
    if let Some(s) = setuptools {
        if s.get("ext-modules").is_some() {
            p.diagnostic("python_configuration_unsupported");
            return p;
        }
        if let Some(packages) = s.get("packages") {
            let supported = packages.as_table().is_some_and(|t| {
                t.len() == 1
                    && t.get("find").and_then(|v| v.as_table()).is_some_and(|f| {
                        f.keys()
                            .all(|k| matches!(k.as_str(), "where" | "namespaces"))
                            && f.get("namespaces").is_none_or(|v| v.is_bool())
                    })
            });
            if !supported {
                p.diagnostic("python_configuration_unsupported");
                return p;
            }
        }
        if let Some(dirs) = s.get("package-dir") {
            let Some(dirs) = dirs
                .as_table()
                .filter(|t| t.len() == 1 && t.contains_key(""))
            else {
                p.diagnostic("python_configuration_unsupported");
                return p;
            };
            let Some(path) = dirs[""].as_str().filter(|s| valid_path(s)) else {
                p.diagnostic("python_configuration_unsupported");
                return p;
            };
            roots = vec![String::new(), path.into()];
            p.allowed_paths = Some(vec![path.into()]);
        }
        if let Some(where_) = s
            .get("packages")
            .and_then(|v| v.get("find"))
            .and_then(|v| v.get("where"))
        {
            let Some(values) = where_
                .as_array()
                .filter(|a| !a.is_empty() && a.len() <= 128)
            else {
                p.diagnostic("python_configuration_unsupported");
                return p;
            };
            let mut found = vec![String::new()];
            let mut allowed_paths = Vec::new();
            for value in values {
                let Some(path) = value.as_str().filter(|s| valid_path(s)) else {
                    p.diagnostic("python_configuration_unsupported");
                    return p;
                };
                found.push(path.into());
                allowed_paths.push(path.into());
            }
            found.sort();
            found.dedup();
            roots.sort();
            roots.dedup();
            if s.get("package-dir").is_some() && found != roots {
                p.diagnostic("python_configuration_unsupported");
                return p;
            }
            roots = found;
            p.allowed_paths = Some(allowed_paths);
        }
    }
    roots.sort();
    roots.dedup();
    if roots.len() > 128 {
        p.diagnostic("python_configuration_unsupported");
        return p;
    }
    p.roots = Some(roots);
    p
}
fn parse(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
    permissive: bool,
) -> Result<Parsed> {
    if basename(raw) == b"pyproject.toml" {
        return Ok(config(source));
    }
    let mut p = Parsed {
        cacheable: true,
        ..Parsed::default()
    };
    if source.len() > 1024 * 1024 {
        p.diagnostic("python_file_budget");
        return Ok(p);
    }
    let Ok(source_text) = std::str::from_utf8(source) else {
        p.diagnostic("python_invalid_utf8");
        return Ok(p);
    };
    // Do not reinterpret Python encoding declarations with a UTF-8 parser.
    let logical_source = source_text.replace("\r\n", "\n").replace('\r', "\n");
    for line in logical_source
        .trim_start_matches('\u{feff}')
        .split('\n')
        .take(2)
        .filter(|l| l.trim_start().starts_with('#'))
    {
        if let Some(pos) = line
            .find("coding")
            .filter(|pos| matches!(line.as_bytes().get(pos + 6), Some(b':' | b'=')))
        {
            let encoding = line[pos + 7..]
                .trim_start()
                .split(|c: char| !(c.is_ascii_alphanumeric() || c == '-' || c == '_'))
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();
            if !matches!(
                encoding.as_str(),
                "utf-8" | "utf8" | "utf_8" | "ascii" | "us-ascii"
            ) {
                p.diagnostic("python_encoding_unsupported");
                return Ok(p);
            }
            if matches!(encoding.as_str(), "ascii" | "us-ascii") && !source.is_ascii() {
                p.diagnostic("python_encoding_unsupported");
                return Ok(p);
            }
        }
    }
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_python::LANGUAGE.into())?;
    let parse_deadline = deadline.min(Instant::now() + file_time);
    let mut progress = |_: &tree_sitter::ParseState| {
        if Instant::now() >= parse_deadline {
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    // Universal newlines: equal-length adaptation preserves evidence offsets.
    let mut normalized = source.to_vec();
    for i in 0..normalized.len() {
        if source[i] == b'\r' {
            normalized[i] = if source.get(i + 1) == Some(&b'\n') {
                b' '
            } else {
                b'\n'
            };
        }
    }
    let Some(tree) = parser.parse_with_options(
        &mut |offset, _| &normalized[offset..],
        None,
        Some(ParseOptions::new().progress_callback(&mut progress)),
    ) else {
        p.cacheable = false;
        p.diagnostic("python_time_budget");
        return Ok(p);
    };
    if tree.root_node().has_error() {
        p.diagnostic("python_parse_errors");
        return Ok(p);
    }
    let mut starts = vec![0];
    for (i, b) in source.iter().enumerate() {
        if *b == b'\n' || (*b == b'\r' && source.get(i + 1) != Some(&b'\n')) {
            starts.push(i + 1);
        }
    }
    let mut nodes = vec![tree.root_node()];
    let mut visited = 0;
    let mut sys_aliases = BTreeSet::from(["sys".to_string()]);
    let mut builtin_aliases = BTreeSet::from(["builtins".to_string()]);
    let mut attributes = Vec::new();
    while let Some(n) = nodes.pop() {
        visited += 1;
        if visited > 200_000 || Instant::now() >= deadline {
            p.imports.clear();
            p.cacheable = false;
            p.diagnostic("python_time_budget");
            return Ok(p);
        }
        match n.kind() {
            "print_statement" | "exec_statement" => {
                p.imports.clear();
                p.diagnostic("python_legacy_syntax_unsupported");
                return Ok(p);
            }
            "import_statement" | "import_from_statement" => {
                // Collect imported aliases before checking attributes, independent
                // of traversal order. Merely importing a path hook is uncertain.
                if n.kind() == "import_statement" {
                    let mut c = n.walk();
                    for item in n.children_by_field_name("name", &mut c) {
                        if item.kind() == "aliased_import" {
                            if let (Some(name), Some(alias)) = (
                                item.child_by_field_name("name"),
                                item.child_by_field_name("alias"),
                            ) {
                                let alias = alias.utf8_text(source).unwrap_or("").to_string();
                                match name.utf8_text(source).unwrap_or("") {
                                    "sys" => {
                                        sys_aliases.insert(alias);
                                    }
                                    "builtins" => {
                                        builtin_aliases.insert(alias);
                                    }
                                    _ => {}
                                }
                            }
                        }
                    }
                } else if n
                    .child_by_field_name("module_name")
                    .and_then(|m| module_text(m, source))
                    .as_deref()
                    == Some("sys")
                {
                    let mut c = n.walk();
                    for item in n.children_by_field_name("name", &mut c) {
                        let name = if item.kind() == "aliased_import" {
                            item.child_by_field_name("name").unwrap_or(item)
                        } else {
                            item
                        };
                        if import_state_attribute(name.utf8_text(source).unwrap_or("")) {
                            p.unsafe_scope = true;
                        }
                    }
                }
                let nested = n.parent().is_none_or(|parent| parent.kind() != "module");
                let before = p.imports.len();
                if nested && !permissive {
                    p.diagnostic("python_nested_imports_unsupported");
                } else if n.kind() == "import_from_statement" {
                    if let Some(module) = n.child_by_field_name("module_name") {
                        record(&mut p, module, source, true, &starts);
                    }
                    let mut cursor = n.walk();
                    if n.named_children(&mut cursor)
                        .any(|c| c.kind() == "wildcard_import")
                    {
                        p.diagnostic("python_star_bindings_unresolved");
                    }
                } else {
                    let mut cursor = n.walk();
                    for name in n.children_by_field_name("name", &mut cursor) {
                        if name.kind() == "aliased_import" {
                            if let Some(module) = name.child_by_field_name("name") {
                                record(&mut p, module, source, false, &starts);
                            }
                        } else {
                            record(&mut p, name, source, false, &starts);
                        }
                    }
                }
                if nested && permissive {
                    p.diagnostic("python_nested_imports_unsupported");
                    for import in &mut p.imports[before..] {
                        import.likely = true;
                    }
                }
            }
            "call" => {
                if let Some(f) = n.child_by_field_name("function") {
                    if matches!(
                        f.utf8_text(source).unwrap_or(""),
                        "__import__"
                            | "importlib.import_module"
                            | "importlib.util.spec_from_file_location"
                    ) {
                        p.diagnostic("python_dynamic_imports_unsupported");
                    }
                }
            }
            "identifier"
                if matches!(
                    n.utf8_text(source).unwrap_or(""),
                    "__path__" | "__package__" | "__spec__" | "__builtins__"
                ) =>
            {
                p.unsafe_scope = true;
            }
            "attribute" => {
                if let (Some(object), Some(attribute)) = (
                    n.child_by_field_name("object"),
                    n.child_by_field_name("attribute"),
                ) {
                    attributes.push((
                        object.utf8_text(source).unwrap_or("").to_owned(),
                        attribute.utf8_text(source).unwrap_or("").to_owned(),
                    ));
                }
            }
            _ => {}
        }
        let mut cursor = n.walk();
        nodes.extend(n.named_children(&mut cursor));
    }
    if attributes.iter().any(|(object, attr)| {
        (sys_aliases.contains(object) && import_state_attribute(attr))
            || (builtin_aliases.contains(object) && attr == "__import__")
    }) {
        p.unsafe_scope = true;
    }
    if p.unsafe_scope && permissive {
        // MS3: kept, as likely: the import machinery may change them.
        for import in &mut p.imports {
            import.likely = true;
        }
        p.diagnostic("python_custom_paths_unsupported");
    } else if p.unsafe_scope {
        p.imports.clear();
        p.diagnostic("python_custom_paths_unsupported");
    }
    p.imports.sort_by_key(|i| i.offset);
    Ok(p)
}
fn import_state_attribute(name: &str) -> bool {
    matches!(
        name,
        "path" | "meta_path" | "path_hooks" | "path_importer_cache" | "modules"
    )
}

pub struct Analyzer {
    deadline: Instant,
    /// Parse time per file: 100 ms for the legacy graph; generous in the
    /// architecture mode, where the deterministic budgets decide (SM22).
    file_time: Duration,
    remaining: usize,
    candidates: usize,
    records_remaining: usize,
    parsed: BTreeMap<Vec<u8>, Parsed>,
    diagnostics: BTreeMap<String, usize>,
    observations: crate::common::Observations,
    /// MS3: the code graph's mode (`for_codegraph`).
    permissive: bool,
    /// MS3 review: imports only the permissive mode reads, at most.
    likely_remaining: usize,
}

/// MS3: the module an absolute import names beside the importing file (a
/// script's own folder comes first on Python's search path): `x` as
/// `<folder>/x.py` or `<folder>/x/__init__.py`, `x.y` under `<folder>/x/`.
fn sibling(
    source: &[u8],
    module: &str,
    files: &BTreeMap<Vec<u8>, &'static str>,
) -> Option<Vec<u8>> {
    if module.starts_with('.') || module.is_empty() {
        return None;
    }
    let folder = parent(source);
    let relative = module.replace('.', "/");
    let base = if folder.is_empty() {
        relative.into_bytes()
    } else {
        [folder, b"/", relative.as_bytes()].concat()
    };
    let candidates = [
        [base.as_slice(), b".py"].concat(),
        [base.as_slice(), b"/__init__.py"].concat(),
    ];
    let found: Vec<_> = candidates
        .into_iter()
        .filter(|c| files.get(c) == Some(&"regular"))
        .collect();
    (found.len() == 1).then(|| found[0].clone())
}

impl Analyzer {
    pub fn new(deadline: Instant) -> Self {
        Self {
            deadline: deadline.min(Instant::now() + Duration::from_secs(3)),
            file_time: Duration::from_millis(100),
            remaining: 32 * 1024 * 1024,
            candidates: 0,
            records_remaining: RECORDS,
            parsed: BTreeMap::new(),
            diagnostics: BTreeMap::new(),
            observations: Default::default(),
            permissive: false,
            likely_remaining: RECORDS,
        }
    }
    /// MS3: the code graph's mode. The systems map's rules, whose edges stay
    /// exact, plus `likely` edges: imports inside functions, conditions and
    /// `try` blocks, imports of files that change the import machinery, and
    /// an import no package resolves found beside the importing file.
    pub fn for_codegraph(deadline: Instant, file_time: Duration) -> Self {
        Self {
            permissive: true,
            ..Self::for_architecture(deadline, file_time)
        }
    }
    /// The systems map's mode (SM22): the caller's deadline and per-file time are
    /// safety limits far above normal use, so the byte, record, node and
    /// resolution budgets (deterministic) decide what is read, not the
    /// machine's speed.
    pub fn for_architecture(deadline: Instant, file_time: Duration) -> Self {
        Self {
            deadline,
            file_time,
            ..Self::new(deadline)
        }
    }
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    fn diagnostic_at(&mut self, raw: &[u8], code: &str) {
        self.diagnostic(code);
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
        self.candidates += usize::from(raw.ends_with(b".py"));
        let reason = if kind != "regular" {
            Some("python_nonregular_files")
        } else if length.is_none_or(|n| n > 1024 * 1024) {
            Some("python_file_budget")
        } else if length.unwrap() > self.remaining {
            Some("python_scan_budget")
        } else if Instant::now() >= self.deadline {
            Some("python_time_budget")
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
        } else if let Some(source) = source {
            parse(raw, source, self.deadline, self.file_time, self.permissive)?
        } else {
            self.diagnostic_at(raw, "python_analysis_unavailable");
            return Ok(None);
        };
        // MS3 review: likely imports have a budget of their own, so they never
        // push out an import the strict rules read.
        let strict = p.imports.iter().filter(|i| !i.likely).count();
        let likely = p.imports.len() - strict;
        if strict > self.records_remaining || likely > self.likely_remaining {
            let (mut keep_strict, mut keep_likely) =
                (self.records_remaining, self.likely_remaining);
            p.imports.retain(|i| {
                let budget = if i.likely {
                    &mut keep_likely
                } else {
                    &mut keep_strict
                };
                let kept = *budget > 0;
                *budget = budget.saturating_sub(1);
                kept
            });
            p.cacheable = false;
            if strict > self.records_remaining {
                p.diagnostic("python_record_budget");
            }
        }
        let strict = p.imports.iter().filter(|i| !i.likely).count();
        self.records_remaining -= strict;
        self.likely_remaining -= p.imports.len() - strict;
        for (code, count) in &p.diagnostics {
            self.observations.record(raw, code, *count);
            *self.diagnostics.entry(code.clone()).or_default() += count;
        }
        let durable = p.cacheable.then(|| p.clone());
        self.parsed.insert(raw.to_vec(), p);
        Ok(durable)
    }
    pub fn finish(
        self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> Analysis {
        self.finish_collecting(project, files, membership).0
    }

    /// `finish`, with the imports that didn't resolve (LM3b: the code graph
    /// keeps them; everything else is unchanged).
    pub fn finish_collecting(
        mut self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (Analysis, Vec<crate::js_index::Unresolved>) {
        let mut unresolved = Vec::new();
        let manifests: Vec<_> = files
            .keys()
            .filter(|r| basename(r) == b"pyproject.toml")
            .cloned()
            .collect();
        let boundaries: BTreeSet<_> = files
            .keys()
            .filter(|r| matches!(basename(r), b"pyproject.toml" | b"setup.py" | b"setup.cfg"))
            .map(|r| parent(r))
            .collect();
        if boundaries.len() > 512 {
            return (Analysis {
            observations: self.observations,
                coverage: if self.candidates == 0 {
                    "inventory_only"
                } else {
                    "partial"
                },
                diagnostics: vec![Diagnostic {
                    code: "python_configuration_budget".into(),
                    count: boundaries.len(),
                    message:
                        "Python scope discovery exceeds 512 configuration boundaries; resolution is withheld."
                            .into(),
                }],
                edges: vec![],
                evidence: BTreeMap::new(),
            }, unresolved);
        }
        let mut scopes = BTreeMap::<Vec<u8>, Option<Scope>>::new();
        scopes.insert(
            vec![],
            Some(Scope {
                roots: vec![vec![]],
                manifest: vec![],
                packages: None,
                allowed_paths: None,
            }),
        );
        for raw in &manifests {
            let roots = self
                .parsed
                .get(raw)
                .and_then(|p| p.roots.as_ref())
                .map(|roots| Scope {
                    roots: roots
                        .iter()
                        .map(|r| join(parent(raw), r.as_bytes()))
                        .collect(),
                    manifest: raw.clone(),
                    packages: self.parsed[raw].packages.clone(),
                    allowed_paths: self.parsed[raw].allowed_paths.as_ref().map(|paths| {
                        paths
                            .iter()
                            .map(|r| join(parent(raw), r.as_bytes()))
                            .collect()
                    }),
                });
            scopes.insert(parent(raw).to_vec(), roots);
        }
        // Legacy configuration can redefine package_dir and is not executed or
        // interpreted by this adapter. It also separates nested project scopes.
        for raw in files
            .keys()
            .filter(|r| matches!(basename(r), b"setup.py" | b"setup.cfg"))
        {
            scopes.insert(parent(raw).to_vec(), None);
        }
        let scope_for = |raw: &[u8]| {
            let mut directory = parent(raw);
            loop {
                if scopes.contains_key(directory) {
                    return directory.to_vec();
                }
                if directory.is_empty() {
                    return vec![];
                }
                directory = parent(directory);
            }
        };
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        // MS3 review: two passes. The first is exactly the strict rules' (their
        // imports, budgets and evidence bytes); the second, the permissive
        // mode's only, reads likely imports and looks beside scripts, with
        // budgets of its own, so it never costs an exact edge.
        struct Item<'a> {
            source: &'a Vec<u8>,
            import: &'a Import,
            configuration: Option<&'a Scope>,
            scope: Vec<u8>,
            /// Only a module beside the file can resolve it (the strict
            /// rules' failure code otherwise).
            beside: Option<&'static str>,
        }
        // A script's folder: no regular package initializer beside it.
        let script = |source: &[u8]| {
            let folder = parent(source);
            let init = if folder.is_empty() {
                b"__init__.py".to_vec()
            } else {
                [folder, b"/__init__.py"].concat()
            };
            files.get(&init) != Some(&"regular")
        };
        let mut attempts = [0usize; 2];
        let mut bytes = [0usize; 2];
        let mut budgets = [
            ResolutionBudget {
                deadline: self.deadline,
                work: 0,
            },
            ResolutionBudget {
                deadline: self.deadline,
                work: 0,
            },
        ];
        let parsed_files = std::mem::take(&mut self.parsed);
        let mut first = Vec::new();
        let mut second = Vec::new();
        for (source, p) in &parsed_files {
            if !source.ends_with(b".py") {
                continue;
            }
            let scope = scope_for(source);
            let configuration = scopes[&scope].as_ref();
            if configuration.is_none() {
                self.diagnostic_at(source, "python_configuration_unavailable");
                // LM3b: the code graph keeps each of the file's imports, unresolved
                // (MS3: unless a script's neighbour has it).
                for import in &p.imports {
                    if self.permissive && script(source) && !import.module.starts_with('.') {
                        second.push(Item {
                            source,
                            import,
                            configuration,
                            scope: scope.clone(),
                            beside: Some("python_configuration_unavailable"),
                        });
                        continue;
                    }
                    unresolved.push(crate::js_index::Unresolved {
                        source: source.clone(),
                        line: import.location.line,
                        specifier: import.module.clone(),
                        kind: "import".into(),
                        code: "python_configuration_unavailable",
                    });
                }
                continue;
            }
            for import in &p.imports {
                let item = Item {
                    source,
                    import,
                    configuration,
                    scope: scope.clone(),
                    beside: None,
                };
                if import.likely {
                    second.push(item)
                } else {
                    first.push(item)
                }
            }
        }
        for pass in 0..2 {
            let items = if pass == 0 {
                std::mem::take(&mut first)
            } else {
                std::mem::take(&mut second)
            };
            for item in items {
                attempts[pass] += 1;
                if attempts[pass] > RECORDS {
                    self.diagnostic_at(item.source, "python_record_budget");
                    // An import the strict rules couldn't resolve keeps its reason.
                    if let Some(code) = item.beside {
                        unresolved.push(crate::js_index::Unresolved {
                            source: item.source.clone(),
                            line: item.import.location.line,
                            specifier: item.import.module.clone(),
                            kind: "import".into(),
                            code,
                        });
                    }
                    continue;
                }
                if Instant::now() >= self.deadline {
                    self.diagnostic_at(item.source, "python_time_budget");
                    continue;
                }
                let resolved = match (item.beside, item.configuration) {
                    (Some(code), _) => Err(code),
                    (None, Some(configuration)) => resolve(
                        item.source,
                        item.import,
                        configuration,
                        files,
                        &scope_for,
                        &item.scope,
                        &mut budgets[pass],
                    ),
                    (None, None) => Err("python_configuration_unavailable"),
                };
                let mut likely = pass == 1;
                let mut resolver = "python_static_import";
                let first_segment = item.import.module.split('.').next().unwrap_or("");
                // Only "not found" in a script's folder looks beside it; built-in
                // modules never do.
                let looks_beside = self.permissive
                    && matches!(
                        resolved,
                        Err("python_unresolved_imports" | "python_configuration_unavailable")
                    )
                    && script(item.source)
                    && !interpreter_module(first_segment);
                let resolved = match resolved {
                    Err(code) if looks_beside && pass == 0 => {
                        // Tried in the second pass, under its own budgets.
                        second.push(Item {
                            beside: Some(code),
                            ..item
                        });
                        continue;
                    }
                    Err(code) if looks_beside => {
                        match sibling(item.source, &item.import.module, files) {
                            Some(target) => {
                                likely = true;
                                resolver = "python_sibling_module";
                                Ok((target, vec![]))
                            }
                            None => Err(code),
                        }
                    }
                    other => other,
                };
                let (target, mut proof) = match resolved {
                    Ok(r) => r,
                    Err(code) => {
                        self.diagnostic_at(item.source, code);
                        unresolved.push(crate::js_index::Unresolved {
                            source: item.source.clone(),
                            line: item.import.location.line,
                            specifier: item.import.module.clone(),
                            kind: "import".into(),
                            code,
                        });
                        continue;
                    }
                };
                // Initializers that customize __path__ invalidate that package's static search.
                if proof.iter().any(|raw| {
                    parsed_files
                        .get(raw)
                        .is_none_or(|p| p.unsafe_scope || !p.diagnostics.is_empty())
                }) && self.permissive
                {
                    likely = true;
                } else if proof.iter().any(|raw| {
                    parsed_files
                        .get(raw)
                        .is_none_or(|p| p.unsafe_scope || !p.diagnostics.is_empty())
                }) {
                    self.diagnostic_at(item.source, "python_package_scope_unavailable");
                    unresolved.push(crate::js_index::Unresolved {
                        source: item.source.clone(),
                        line: item.import.location.line,
                        specifier: item.import.module.clone(),
                        kind: "import".into(),
                        code: "python_package_scope_unavailable",
                    });
                    continue;
                }
                if let Some(configuration) = item.configuration.filter(|c| !c.manifest.is_empty()) {
                    proof.push(configuration.manifest.clone());
                }
                proof.sort();
                proof.dedup();
                if item.import.from && target.ends_with(b"/__init__.py") {
                    self.diagnostic_at(item.source, "python_from_bindings_unresolved");
                }
                let source_area = membership[item.source].clone();
                let target_area = membership[&target].clone();
                let mut hash = Sha256::new();
                for field in [
                    b"python-import-v1".as_slice(),
                    source_area.as_bytes(),
                    target_area.as_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let edge_id = format!("edge:{project}:{:x}", hash.finalize());
                let mut hash = Sha256::new();
                for field in [
                    b"python-evidence-v1".as_slice(),
                    project.as_bytes(),
                    item.source,
                    &target,
                    item.import.module.as_bytes(),
                    &(item.import.offset as u64).to_be_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let found = Evidence {
                    id: format!("evidence:{project}:{:x}", hash.finalize()),
                    source_file_id: identity("file", project, item.source),
                    source_location: item.import.location.clone(),
                    import_specifier: item.import.module.clone(),
                    target_file_id: identity("file", project, &target),
                    resolver_kind: resolver.into(),
                    target_location: None,
                    module_evidence_file_id: None,
                    target_module: None,
                    symbol_usr: None,
                    configuration_file_ids: (!proof.is_empty()).then(|| {
                        proof
                            .iter()
                            .map(|raw| identity("file", project, raw))
                            .collect()
                    }),
                    specifier_suffix: None,
                    confidence: likely.then(|| "likely".to_owned()),
                };
                let size = serde_json::to_vec(&found)
                    .expect("serializable evidence")
                    .len();
                if bytes[pass] + size > EVIDENCE_BYTES {
                    self.diagnostic_at(item.source, "python_evidence_budget");
                    continue;
                }
                bytes[pass] += size;
                evidence.entry(edge_id.clone()).or_default().push(found);
                endpoints.insert(edge_id, (source_area, target_area));
            }
        }
        let edges = evidence
            .iter()
            .map(|(id, items)| Edge {
                id: id.clone(),
                source_area_id: endpoints[id].0.clone(),
                target_area_id: endpoints[id].1.clone(),
                kind: "import",
                evidence_count: items.len(),
                evidence_sample: items.iter().take(3).cloned().collect(),
            })
            .collect();
        let analysis = Analysis {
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
        };
        (analysis, unresolved)
    }
}
type Resolution = std::result::Result<(Vec<u8>, Vec<Vec<u8>>), &'static str>;
struct Scope {
    roots: Vec<Vec<u8>>,
    manifest: Vec<u8>,
    packages: Option<BTreeSet<String>>,
    allowed_paths: Option<Vec<Vec<u8>>>,
}
struct ResolutionBudget {
    deadline: Instant,
    work: usize,
}
impl ResolutionBudget {
    fn tick(&mut self) -> std::result::Result<(), &'static str> {
        self.work += 1;
        if self.work > 2_000_000 || Instant::now() >= self.deadline {
            Err("python_resolution_budget")
        } else {
            Ok(())
        }
    }
}
fn resolve(
    source: &[u8],
    import: &Import,
    configuration: &Scope,
    files: &BTreeMap<Vec<u8>, &'static str>,
    scope_for: &impl Fn(&[u8]) -> Vec<u8>,
    scope: &[u8],
    budget: &mut ResolutionBudget,
) -> Resolution {
    let roots = &configuration.roots;
    let level = import.module.bytes().take_while(|b| *b == b'.').count();
    let mut names = Vec::new();
    if level > 0 {
        let mut packages = Vec::new();
        for root in roots {
            budget.tick()?;
            if !within(source, root) {
                continue;
            }
            let relative = if root.is_empty() {
                source
            } else {
                &source[root.len() + 1..]
            };
            let parts: Vec<_> = parent(relative)
                .split(|b| *b == b'/')
                .filter(|p| !p.is_empty())
                .collect();
            if parts.is_empty() || level > parts.len() {
                continue;
            }
            // Every package component must be a regular package.
            let mut prefix = root.clone();
            let mut regular = true;
            for part in &parts {
                budget.tick()?;
                prefix = join(&prefix, part);
                if files.get(&join(&prefix, b"__init__.py")) != Some(&"regular") {
                    regular = false;
                    break;
                }
            }
            if !regular {
                continue;
            }
            let mut name: Vec<String> = parts[..parts.len() + 1 - level]
                .iter()
                .map(|p| String::from_utf8_lossy(p).into_owned())
                .collect();
            name.extend(
                import.module[level..]
                    .split('.')
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned),
            );
            packages.push(name);
        }
        packages.sort();
        packages.dedup();
        if packages.len() != 1 {
            return Err("python_relative_scope_unresolved");
        }
        names = packages.pop().unwrap();
    } else {
        names.extend(import.module.split('.').map(str::to_owned));
    }
    if names.is_empty() || !names.iter().all(|s| identifier(s)) {
        return Err("python_module_name_unsupported");
    }
    // These interpreter-provided modules cannot be replaced by same-name
    // repository files in ordinary Python path lookup.
    if interpreter_module(&names[0]) {
        return Err("python_builtin_imports");
    }
    if configuration
        .packages
        .as_ref()
        .is_some_and(|names_| !names_.contains(&names[0]))
    {
        return Err("python_package_membership_unsupported");
    }
    let mut results = Vec::new();
    // Search-path ordering is unknown. Two roots owning the top-level name
    // are ambiguous even if only one has the requested descendant.
    let mut owners = 0;
    for root in roots {
        budget.tick()?;
        let top = join(root, names[0].as_bytes());
        if files.contains_key(&[top.as_slice(), b".py"].concat())
            || files.contains_key(&join(&top, b"__init__.py"))
        {
            owners += 1;
        }
    }
    if owners > 1 {
        return Err("python_ambiguous_imports");
    }
    for root in roots {
        let mut path = root.clone();
        let mut proof = Vec::new();
        let mut viable = true;
        for (i, name) in names.iter().enumerate() {
            budget.tick()?;
            path = join(&path, name.as_bytes());
            let module = [path.as_slice(), b".py"].concat();
            let init = join(&path, b"__init__.py");
            let m = files.get(&module);
            let p = files.get(&init);
            if m.is_some() && p.is_some() {
                return Err("python_ambiguous_imports");
            }
            if i + 1 < names.len() {
                if m.is_some() {
                    viable = false;
                    break;
                }
                if p.is_some_and(|kind| *kind != "regular") {
                    return Err("python_nonregular_targets");
                }
                if p != Some(&"regular") {
                    viable = false;
                    break;
                }
                if scope_for(&init) != scope {
                    viable = false;
                    break;
                }
                proof.push(init);
            } else {
                let target = if m.is_some() { module } else { init };
                if files.get(&target).is_some_and(|kind| *kind != "regular") {
                    return Err("python_nonregular_targets");
                }
                if files.get(&target) == Some(&"regular") && scope_for(&target) == scope {
                    if configuration
                        .allowed_paths
                        .as_ref()
                        .is_some_and(|paths| !paths.iter().any(|p| within(&target, p)))
                    {
                        return Err("python_package_membership_unsupported");
                    }
                    if target.ends_with(b"/__init__.py") {
                        proof.push(target.clone());
                    }
                    results.push((target, proof));
                    break;
                }
            }
        }
        if !viable {
            continue;
        }
    }
    results.sort();
    results.dedup();
    if results.len() > 1 {
        Err("python_ambiguous_imports")
    } else {
        results.pop().ok_or("python_unresolved_imports")
    }
}
// Conservative CPython 3.12 built-in/frozen reservation, drawn from
// Modules/{Setup.bootstrap.in,config.c.in} and Python/frozen.c. Frozen modules
// can vary by interpreter/build: omit these names rather than select a decoy.
fn interpreter_module(name: &str) -> bool {
    matches!(
        name,
        "sys"
            | "builtins"
            | "atexit"
            | "faulthandler"
            | "posix"
            | "nt"
            | "pwd"
            | "errno"
            | "itertools"
            | "time"
            | "marshal"
            | "gc"
            | "_signal"
            | "_tracemalloc"
            | "_codecs"
            | "_collections"
            | "_io"
            | "_sre"
            | "_thread"
            | "_typing"
            | "_weakref"
            | "_abc"
            | "_functools"
            | "_locale"
            | "_operator"
            | "_stat"
            | "_symtable"
            | "_imp"
            | "_ast"
            | "_tokenize"
            | "_warnings"
            | "_string"
            | "_frozen_importlib"
            | "_frozen_importlib_external"
            | "zipimport"
            | "abc"
            | "codecs"
            | "io"
            | "_collections_abc"
            | "_sitebuiltins"
            | "genericpath"
            | "ntpath"
            | "posixpath"
            | "os"
            | "site"
            | "stat"
            | "importlib"
            | "runpy"
            | "__hello__"
            | "__phello__"
    )
}
pub fn diagnostic_message(code: &str) -> &str {
    match code {
        "python_unresolved_imports"=>"Import has no exact local regular-package/module target; external and namespace imports remain unresolved.",
        "python_builtin_imports"=>"Names reserved for known CPython built-in/frozen modules do not establish repository-file dependencies; interpreter configuration is not inferred.",
        "python_package_membership_unsupported"=>"Import names an undeclared package outside the supported literal package configuration.",
        "python_ambiguous_imports"=>"Multiple local roots or module/package names could satisfy this import; no target is selected.",
        "python_relative_scope_unresolved"=>"Relative import has no unique regular package context, or escapes its package root.",
        "python_configuration_unsupported"|"python_configuration_unavailable"=>"Python package configuration is unsupported/unavailable; affected scope resolution is withheld.",
        "python_from_bindings_unresolved"|"python_star_bindings_unresolved"=>"From-import evidence establishes the base module only; symbol, star and possible submodule bindings are not resolved.",
        "python_nested_imports_unsupported"=>"Conditional, function and class imports are retained as omissions rather than unconditional relationships.",
        "python_dynamic_imports_unsupported"=>"Dynamic Python loaders do not establish static import relationships.",
        "python_custom_paths_unsupported"|"python_package_scope_unavailable"=>"Custom import paths or unavailable/uncertain package initializers withhold affected static resolution.",
        "python_parse_errors"|"python_invalid_utf8"|"python_encoding_unsupported"|"python_legacy_syntax_unsupported"=>"Unsupported Python 3 syntax/encoding contributes no import observations.",
        "python_nonregular_files"|"python_nonregular_targets"=>"Python symlinks and other nonregular files are not read or selected as import targets.",
        "python_file_budget"=>"Python source exceeds the 1 MiB file budget.",
        "python_scan_budget"=>"Python source exceeds the 32 MiB adapter budget.",
        "python_record_budget"=>"Python imports exceed the 50,000 attempted-reference budget.",
        "python_evidence_budget"=>"Python evidence exceeds the 16 MiB adapter budget.",
        "python_time_budget"=>"Python analysis exceeded its bounded parse/traversal/resolution time; coverage is partial.",
        "python_resolution_budget"=>"Python resolution exceeded its shared time or two-million-operation budget; remaining targets are withheld.",
        _=>"Python static analysis is unavailable or outside its supported scope.",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// MS3: `(source, target, confidence)` of every resolved import.
    fn resolved(permissive: bool, sources: &[(&str, &str)]) -> BTreeSet<(String, String, String)> {
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut analyzer = if permissive {
            Analyzer::for_codegraph(deadline, Duration::from_secs(2))
        } else {
            Analyzer::for_architecture(deadline, Duration::from_secs(2))
        };
        let mut files = BTreeMap::new();
        for (path, text) in sources {
            analyzer
                .observe(
                    path.as_bytes(),
                    "regular",
                    Some(text.as_bytes()),
                    None,
                    Some(text.len()),
                )
                .unwrap();
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let membership = files
            .keys()
            .map(|raw| (raw.clone(), "area".into()))
            .collect();
        let (analysis, _) = analyzer.finish_collecting("p", &files, &membership);
        let path = |id: &str| {
            sources
                .iter()
                .find(|(p, _)| identity("file", "p", p.as_bytes()) == id)
                .unwrap()
                .0
                .to_owned()
        };
        let found: BTreeSet<_> = analysis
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
            .collect();
        if permissive {
            let exact: BTreeSet<_> = found.iter().filter(|e| e.2 == "exact").cloned().collect();
            assert_eq!(
                exact,
                resolved(false, sources),
                "exact edges are the strict rules'"
            );
        }
        found
    }
    fn edge(a: &str, b: &str, c: &str) -> (String, String, String) {
        (a.into(), b.into(), c.into())
    }

    #[test]
    fn scripts_import_their_neighbours_as_likely() {
        let sources = [
            (
                "tools/a.py",
                "import b\nfrom c import x\ndef f():\n    import d\nimport os\n",
            ),
            ("tools/b.py", "y = 1\n"),
            ("tools/c.py", "x = 1\n"),
            ("tools/d.py", "z = 1\n"),
        ];
        assert!(resolved(false, &sources).is_empty());
        let found = resolved(true, &sources);
        for target in ["tools/b.py", "tools/c.py", "tools/d.py"] {
            assert!(
                found.contains(&edge("tools/a.py", target, "likely")),
                "{found:?}"
            );
        }
        assert_eq!(found.len(), 3, "os is no neighbour: {found:?}");
    }

    #[test]
    fn a_package_s_imports_stay_exact() {
        let sources = [
            ("pkg/__init__.py", ""),
            (
                "pkg/mod.py",
                "from .other import x\ndef f():\n    from . import other\n",
            ),
            ("pkg/other.py", "x = 1\n"),
        ];
        let found = resolved(true, &sources);
        assert!(
            found.contains(&edge("pkg/mod.py", "pkg/other.py", "exact")),
            "{found:?}"
        );
    }

    #[test]
    fn inside_a_package_a_neighbour_never_shadows_the_standard_library() {
        // MS3 review: in a package, `import logging` is the stdlib's (Python
        // 3 has no implicit relative imports), and `import helper` resolves
        // through the package or not at all.
        let sources = [
            ("mypkg/__init__.py", ""),
            ("mypkg/logging.py", "x = 1\n"),
            ("mypkg/helper.py", "x = 1\n"),
            ("mypkg/core.py", "import logging\nimport helper\n"),
        ];
        let found = resolved(true, &sources);
        assert!(
            !found.iter().any(|(s, _, _)| s == "mypkg/core.py"),
            "{found:?}"
        );
        // Built-in names are never looked for beside a script either.
        let found = resolved(
            true,
            &[
                ("tools/run.py", "import sys\nimport time\n"),
                ("tools/time.py", "x = 1\n"),
                ("tools/sys.py", ""),
            ],
        );
        assert!(found.is_empty(), "{found:?}");
    }

    #[test]
    fn likely_imports_never_use_the_strict_budget() {
        // MS3 review: nested imports (likely) ahead of a top-level one must
        // not push it out of the records budget.
        let sources: [(&str, &str); 3] = [
            ("pkg/__init__.py", ""),
            (
                "pkg/a.py",
                "def f():\n    import os\n    import json\n    import re\nfrom . import b\n",
            ),
            ("pkg/b.py", "x = 1\n"),
        ];
        let run = |permissive: bool| {
            let deadline = Instant::now() + Duration::from_secs(5);
            let mut analyzer = if permissive {
                Analyzer::for_codegraph(deadline, Duration::from_secs(2))
            } else {
                Analyzer::for_architecture(deadline, Duration::from_secs(2))
            };
            analyzer.records_remaining = 1;
            let mut files = BTreeMap::new();
            for (path, text) in sources {
                analyzer
                    .observe(
                        path.as_bytes(),
                        "regular",
                        Some(text.as_bytes()),
                        None,
                        Some(text.len()),
                    )
                    .unwrap();
                files.insert(path.as_bytes().to_vec(), "regular");
            }
            let membership = files
                .keys()
                .map(|raw| (raw.clone(), "area".into()))
                .collect();
            let (analysis, _) = analyzer.finish_collecting("p", &files, &membership);
            analysis
                .evidence
                .values()
                .flatten()
                .filter(|e| e.confidence.is_none())
                .map(|e| e.target_file_id.clone())
                .collect::<BTreeSet<_>>()
        };
        let strict = run(false);
        assert_eq!(
            strict.len(),
            1,
            "the strict rules resolve `from . import b`"
        );
        assert_eq!(run(true), strict);
    }

    #[test]
    fn a_file_changing_sys_path_keeps_its_imports_as_likely() {
        let sources = [
            (
                "tools/run.py",
                "import sys\nsys.path.insert(0, '.')\nimport helper\n",
            ),
            ("tools/helper.py", "x = 1\n"),
        ];
        let found = resolved(true, &sources);
        assert!(
            found.contains(&edge("tools/run.py", "tools/helper.py", "likely")),
            "{found:?}"
        );
    }

    #[test]
    fn shared_reference_budget_bounds_retained_analysis_and_does_not_cache_truncation() {
        let parsed = Parsed {
            cacheable: true,
            imports: (0..30_000)
                .map(|i| Import {
                    module: "target".into(),
                    location: Location {
                        line: i + 1,
                        column: 8,
                    },
                    offset: i * 14 + 7,
                    from: false,
                    likely: false,
                })
                .collect(),
            ..Parsed::default()
        };
        let mut analyzer = Analyzer::new(Instant::now() + Duration::from_secs(3));
        let first = analyzer
            .observe(
                b"first.py",
                "regular",
                None,
                Some(parsed.clone()),
                Some(420_000),
            )
            .unwrap();
        assert!(
            first.is_some(),
            "Complete extraction should remain reusable"
        );
        let second = analyzer
            .observe(b"second.py", "regular", None, Some(parsed), Some(420_000))
            .unwrap();
        assert!(
            second.is_none(),
            "Truncated extraction must be retried, not persisted as complete"
        );
        assert_eq!(
            analyzer
                .parsed
                .values()
                .map(|p| p.imports.len())
                .sum::<usize>(),
            50_000
        );
        assert_eq!(analyzer.diagnostics["python_record_budget"], 1);
    }

    #[test]
    fn encoding_cookies_use_physical_lines_including_crlf_and_bom() {
        let deadline = Instant::now() + Duration::from_secs(1);
        for source in [
            b"#!/usr/bin/python\r\n# coding: latin-1\r\nimport target\n".as_slice(),
            b"\xef\xbb\xbf# coding: latin-1\nimport target\n",
        ] {
            let p = parse(
                b"main.py",
                source,
                deadline,
                Duration::from_millis(100),
                false,
            )
            .unwrap();
            assert!(p.imports.is_empty());
            assert!(p.diagnostics.contains_key("python_encoding_unsupported"));
        }
        let p = parse(
            b"main.py",
            b"#!/usr/bin/python\r\n# coding: utf-8\r\nimport target\n",
            deadline,
            Duration::from_millis(100),
            false,
        )
        .unwrap();
        assert_eq!(p.imports.len(), 1);
        assert_eq!(p.imports[0].location.line, 3);
    }
}
