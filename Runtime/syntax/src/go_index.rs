//! Observed local Go package inputs, never a compiler or Go command result.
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
use tree_sitter::{ParseOptions, Parser};

pub const PREVIOUS_SETTINGS: &str = "go-v1/tree-sitter-go-0.25.0/observed-local-package-members/literal-mod-work/no-replace-vendor-build-cgo/1MiB-64KiB-32MiB/512-50000-16MiB/3s-100ms-200000";
pub const SETTINGS: &str = "go-v2/module-internal-build-tags-version-validation/tree-sitter-go-0.25.0/observed-local-package-members/literal-mod-work/no-replace-vendor-build-cgo/1MiB-64KiB-32MiB/512-50000-16MiB/3s-100ms-200000";
pub const SCOPE: &str = "Go static package inputs: located literal imports to every observed regular source member of an unambiguous local package, within the nearest go.mod or explicit nearest go.work use membership. Evidence includes package declarations and module/workspace configuration. Tests, platform/build-conditioned files, cgo, replacements, exclusions, vendoring, ambiguous/invalid packages, external/standard-library and unavailable inputs remain omissions. Non-domain module prefixes other than example/test/fixture are withheld to avoid standard-library collisions. This is observed inventory structure, not compiled package membership, symbols or runtime/build success. Ignored files, GOENV/GOWORK overrides, overlays and generated inputs are not proven. No Go command, repository program, build or fetch runs.";
const RECORDS: usize = 50_000;
/// LM3c review: file pairs one code graph extraction keeps (a Go import is a
/// pair with each file of its package), sized so the indexer child stays well
/// under its 512 MiB recycle limit (measured: `pair_memory`).
pub const PAIR_BUDGET: usize = 250_000;
const EVIDENCE_BYTES: usize = 16 * 1024 * 1024;
#[derive(Clone, Serialize, Deserialize)]
struct Import {
    path: String,
    location: Location,
    offset: usize,
}
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Parsed {
    imports: Vec<Import>,
    package: Option<(String, Location)>,
    module: Option<String>,
    uses: Option<Vec<String>>,
    diagnostics: BTreeMap<String, usize>,
    valid: bool,
    cacheable: bool,
}
impl Parsed {
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    /// LM5c: the parse as another file's resolution reads it (its package,
    /// module and workspace uses), without its own imports, so a context file
    /// costs no import budget and no work.
    pub fn context(mut self) -> Self {
        self.imports.clear();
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
    raw.ends_with(b".go") || matches!(basename(raw), b"go.mod" | b"go.work")
}
fn inactive(raw: &[u8]) -> bool {
    raw.split(|b| *b == b'/')
        .any(|p| p.starts_with(b".") || p.starts_with(b"_"))
        || raw.ends_with(b"_test.go")
}
fn platform(raw: &[u8]) -> bool {
    let stem = basename(raw).strip_suffix(b".go").unwrap_or(raw);
    let suffix = stem.rsplit(|b| *b == b'_').next().unwrap_or_default();
    stem.contains(&b'_')
        && matches!(
            suffix,
            b"aix"
                | b"android"
                | b"darwin"
                | b"dragonfly"
                | b"freebsd"
                | b"hurd"
                | b"illumos"
                | b"ios"
                | b"js"
                | b"linux"
                | b"nacl"
                | b"netbsd"
                | b"openbsd"
                | b"plan9"
                | b"solaris"
                | b"wasip1"
                | b"windows"
                | b"zos"
                | b"386"
                | b"amd64"
                | b"amd64p32"
                | b"arm"
                | b"arm64"
                | b"loong64"
                | b"mips"
                | b"mipsle"
                | b"mips64"
                | b"mips64le"
                | b"mips64p32"
                | b"mips64p32le"
                | b"ppc"
                | b"ppc64"
                | b"ppc64le"
                | b"riscv"
                | b"riscv64"
                | b"s390"
                | b"s390x"
                | b"sparc"
                | b"sparc64"
                | b"wasm"
        )
}
fn package_path(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 4096
        && s.split('/').all(|part| {
            !part.is_empty()
                && part != "."
                && part != ".."
                && !part.starts_with('.')
                && !part.ends_with('.')
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.' | b'~'))
        })
}
fn local_path(s: &str) -> Option<String> {
    let s = s.strip_prefix("./").unwrap_or(s);
    if s == "." {
        return Some(String::new());
    }
    (package_path(s) && !s.contains('~')).then(|| s.to_owned())
}
fn literal(s: &str) -> Option<String> {
    if s.starts_with('"') {
        // JSON's escaped slash and surrogate pairs are not Go escapes.
        // Other Go-only escapes stay outside this deliberately small subset.
        let mut bytes = s.bytes();
        while let Some(b) = bytes.next() {
            if b != b'\\' {
                continue;
            }
            match bytes.next()? {
                b'"' | b'\\' | b'b' | b'f' | b'n' | b'r' | b't' => {}
                b'u' => {
                    let digits: Vec<_> = bytes.by_ref().take(4).collect();
                    if digits.len() != 4 {
                        return None;
                    }
                    let code = u16::from_str_radix(std::str::from_utf8(&digits).ok()?, 16).ok()?;
                    if (0xd800..=0xdfff).contains(&code) {
                        return None;
                    }
                }
                _ => return None,
            }
        }
        serde_json::from_str::<String>(s).ok()
    } else if s.starts_with('`') && s.ends_with('`') {
        Some(s[1..s.len() - 1].replace('\r', ""))
    } else {
        None
    }
}
// Small strict manifest subset. Unknown directives and non-line grammar are
// withheld instead of interpreting replace/exclude/environment semantics.
fn tokens(line: &str) -> Option<Vec<String>> {
    let b = line.as_bytes();
    let mut i = 0;
    let mut out = vec![];
    while i < b.len() {
        if b[i].is_ascii_whitespace() {
            i += 1;
            continue;
        }
        if b[i..].starts_with(b"//") {
            break;
        }
        if b[i] == b'"' {
            let start = i;
            i += 1;
            while i < b.len() && b[i] != b'"' {
                if b[i] == b'\\' {
                    i += 1;
                }
                i += 1;
            }
            if i >= b.len() {
                return None;
            }
            i += 1;
            out.push(literal(&line[start..i])?);
        } else if matches!(b[i], b'(' | b')') {
            out.push((b[i] as char).to_string());
            i += 1;
        } else {
            let start = i;
            while i < b.len() && !b[i].is_ascii_whitespace() && !matches!(b[i], b'(' | b')') {
                i += 1;
            }
            let s = &line[start..i];
            if s.contains(['"', '`', ';']) || s.contains("/*") {
                return None;
            }
            out.push(s.to_string());
        }
    }
    Some(out)
}
fn version(s: &str, prefix: &str) -> bool {
    s.strip_prefix(prefix)
        .is_some_and(|s| !s.is_empty() && s.split('.').all(decimal))
}
fn decimal(s: &str) -> bool {
    !s.is_empty() && (s.len() == 1 || !s.starts_with('0')) && s.bytes().all(|b| b.is_ascii_digit())
}
// Numeric release subset of Go's module path-major rules. No prereleases,
// pseudo-versions, +incompatible or gopkg.in -unstable forms are interpreted.
fn module_major(name: &str) -> Option<Option<&str>> {
    if !package_path(name) {
        return None;
    }
    if name.starts_with("gopkg.in/") {
        let (_, major) = name.rsplit_once(".v")?;
        return decimal(major).then_some(Some(major));
    }
    if let Some(major) = name.rsplit('/').next()?.strip_prefix('v') {
        if !major.is_empty() && major.bytes().all(|b| b.is_ascii_digit() || b == b'.') {
            return (decimal(major) && major != "0" && major != "1").then_some(Some(major));
        }
    }
    Some(None)
}
fn requirement(name: &str, v: &str) -> bool {
    if !version(v, "v") || v.split('.').count() != 3 {
        return false;
    }
    let major = v.strip_prefix('v').unwrap().split('.').next().unwrap();
    match module_major(name) {
        Some(Some(expected)) => major == expected,
        Some(None) => matches!(major, "0" | "1"),
        None => false,
    }
}
fn manifest(raw: &[u8], text: &str, p: &mut Parsed) {
    if text.len() > 64 * 1024 {
        p.diagnostic("go_configuration_budget");
        return;
    }
    let work = basename(raw) == b"go.work";
    let mut block: Option<String> = None;
    let mut uses = vec![];
    let mut seen = BTreeSet::new();
    let mut requirements = BTreeSet::new();
    let mut ok = true;
    for line in text.lines() {
        let Some(ts) = tokens(line) else {
            ok = false;
            break;
        };
        if ts.is_empty() {
            continue;
        }
        if ts == [")"] {
            if block.take().is_none() {
                ok = false;
            }
            continue;
        }
        if ts.len() == 2
            && ts[1] == "("
            && block.is_none()
            && ((!work && ts[0] == "require") || (work && ts[0] == "use"))
        {
            block = Some(ts[0].clone());
            continue;
        }
        let (directive, args) = if let Some(ref block) = block {
            (block.as_str(), ts.as_slice())
        } else {
            (ts[0].as_str(), &ts[1..])
        };
        let valid = match (directive, args) {
            ("module", [name])
                if !work && seen.insert("module") && module_major(name).is_some() =>
            {
                p.module = Some(name.clone());
                true
            }
            ("go", [v]) if seen.insert("go") => {
                version(v, "") && v.starts_with("1.") && matches!(v.split('.').count(), 2 | 3)
            }
            ("toolchain", [v]) if seen.insert("toolchain") => {
                v == "default"
                    || (version(v, "go")
                        && v.starts_with("go1.")
                        && matches!(v.split('.').count(), 2 | 3))
            }
            ("require", [name, v]) if !work => {
                requirement(name, v) && requirements.insert(name.clone())
            }
            ("use", [path]) if work => {
                if let Some(path) = local_path(path) {
                    uses.push(path);
                    true
                } else {
                    false
                }
            }
            _ => false,
        };
        if !valid {
            ok = false;
            break;
        }
    }
    if block.is_some()
        || !seen.contains("go")
        || (!work && p.module.is_none())
        || (work && uses.is_empty())
    {
        ok = false;
    }
    if work {
        let n = uses.len();
        uses.sort();
        uses.dedup();
        if n != uses.len() {
            ok = false;
        }
        p.uses = Some(uses);
    }
    p.valid = ok;
    if !ok {
        p.diagnostic("go_configuration_unsupported");
    }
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
        p.diagnostic("go_invalid_utf8");
        return Ok(p);
    };
    if !raw.ends_with(b".go") {
        manifest(raw, text, &mut p);
        return Ok(p);
    }
    if inactive(raw) {
        p.diagnostic("go_inactive_files");
        return Ok(p);
    }
    if platform(raw)
        || text.lines().any(|l| {
            let l = l.trim_start();
            l.starts_with("//go:build")
                || l.strip_prefix("//")
                    .is_some_and(|comment| comment.trim_start().starts_with("+build"))
        })
    {
        p.diagnostic("go_build_constraints_unsupported");
        return Ok(p);
    }
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_go::LANGUAGE.into())?;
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
        p.diagnostic("go_time_budget");
        return Ok(p);
    };
    if tree.root_node().has_error() {
        p.diagnostic("go_parse_errors");
        return Ok(p);
    }
    let mut stack = vec![tree.root_node()];
    let mut nodes = 0;
    while let Some(node) = stack.pop() {
        nodes += 1;
        if nodes > 200_000 || Instant::now() >= parse_deadline {
            p.cacheable = false;
            p.imports.clear();
            p.diagnostic("go_syntax_budget");
            return Ok(p);
        }
        if node.kind() == "package_clause" {
            let mut cursor = node.walk();
            if let Some(n) = node
                .named_children(&mut cursor)
                .find(|n| n.kind() == "package_identifier")
            {
                p.package = Some((
                    n.utf8_text(source)?.to_string(),
                    Location {
                        line: n.start_position().row + 1,
                        column: n.start_position().column + 1,
                    },
                ));
            };
        }
        if node.kind() == "import_spec" {
            if let Some(n) = node.child_by_field_name("path") {
                match literal(n.utf8_text(source)?) {
                    Some(path) if path == "C" => {
                        p.imports.clear();
                        p.diagnostic("go_cgo_unsupported");
                        return Ok(p);
                    }
                    Some(path) if package_path(&path) => {
                        if p.imports.len() >= RECORDS {
                            p.cacheable = false;
                            p.diagnostic("go_record_budget");
                        } else {
                            p.imports.push(Import {
                                path,
                                location: Location {
                                    line: n.start_position().row + 1,
                                    column: n.start_position().column + 1,
                                },
                                offset: n.start_byte(),
                            });
                        }
                    }
                    _ => p.diagnostic("go_import_path_unsupported"),
                }
            }
        }
        let mut cursor = node.walk();
        stack.extend(node.named_children(&mut cursor));
    }
    p.imports.sort_by_key(|i| i.offset);
    p.valid = p.package.as_ref().is_some_and(|(name, _)| name != "_") && p.diagnostics.is_empty();
    if !p.valid && p.diagnostics.is_empty() {
        p.diagnostic("go_parse_errors");
    }
    Ok(p)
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
            records: PAIR_BUDGET,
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
        self.candidates += usize::from(raw.ends_with(b".go"));
        let reason = if kind != "regular" {
            Some("go_nonregular_files")
        } else if length.is_none_or(|n| n > 1024 * 1024) {
            Some("go_file_budget")
        } else if length.unwrap() > self.remaining {
            Some("go_scan_budget")
        } else if Instant::now() >= self.deadline {
            Some("go_time_budget")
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
            parse(raw, source, self.deadline, self.file_time)?
        } else {
            self.diagnostic_at(raw, "go_analysis_unavailable");
            return Ok(None);
        };
        if p.imports.len() > self.records {
            p.imports.truncate(self.records);
            p.cacheable = false;
            p.diagnostic("go_record_budget");
            p.valid = false;
        }
        self.records -= p.imports.len();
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
        let modules: BTreeMap<_, _> = files
            .keys()
            .filter(|r| basename(r) == b"go.mod")
            .map(|r| (parent(r).to_vec(), r.clone()))
            .collect();
        let works: BTreeMap<_, _> = files
            .keys()
            .filter(|r| basename(r) == b"go.work")
            .map(|r| (parent(r).to_vec(), r.clone()))
            .collect();
        let mut directories = BTreeMap::<Vec<u8>, Vec<Vec<u8>>>::new();
        for raw in files.keys().filter(|r| r.ends_with(b".go") && !inactive(r)) {
            directories
                .entry(parent(raw).to_vec())
                .or_default()
                .push(raw.clone());
        }
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        let mut bytes = 0;
        let mut work = 0;
        let mut count = 0;
        if modules.len() + works.len() > 512 {
            self.diagnostic_at(b"go.mod", "go_configuration_budget");
        } else {
            for (source, p) in &parsed {
                if !source.ends_with(b".go") || !p.valid {
                    continue;
                }
                let resolution = (|| {
                    let (root, source_mod) =
                        nearest(source, &modules).ok_or("go_module_unavailable")?;
                    let mut roots = vec![root.clone()];
                    let mut proof = vec![source_mod.clone()];
                    if let Some((work_root, work_file)) = nearest(source, &works) {
                        let wp = parsed
                            .get(work_file)
                            .filter(|p| p.valid)
                            .ok_or("go_workspace_unavailable")?;
                        roots = wp
                            .uses
                            .as_ref()
                            .ok_or("go_workspace_unavailable")?
                            .iter()
                            .map(|r| join(work_root, r.as_bytes()))
                            .collect();
                        if !roots.contains(root) {
                            return Err("go_workspace_membership_unsupported");
                        }
                        proof.push(work_file.clone());
                    }
                    let mut active = vec![];
                    for r in roots {
                        work += 1;
                        if work > 2_000_000 || Instant::now() >= self.deadline {
                            return Err("go_resolution_budget");
                        }
                        let m = modules.get(&r).ok_or("go_workspace_unavailable")?;
                        let name = parsed
                            .get(m)
                            .filter(|p| p.valid)
                            .and_then(|p| p.module.as_ref())
                            .ok_or("go_module_unavailable")?;
                        let first = name.split('/').next().unwrap_or_default();
                        if !first.contains('.') && !matches!(first, "example" | "test" | "fixture")
                        {
                            return Err("go_module_path_unsupported");
                        }
                        active.push((r, m.clone(), name.clone()));
                    }
                    for (i, a) in active.iter().enumerate() {
                        for b in &active[i + 1..] {
                            work += 1;
                            if work > 2_000_000 || Instant::now() >= self.deadline {
                                return Err("go_resolution_budget");
                            }
                            if prefix(&a.2, &b.2) || prefix(&b.2, &a.2) {
                                return Err("go_ambiguous_modules");
                            }
                        }
                    }
                    let source_name = &active.iter().find(|a| &a.0 == root).unwrap().2;
                    let relative = parent(source).strip_prefix(root.as_slice()).unwrap();
                    let relative = relative.strip_prefix(b"/").unwrap_or(relative);
                    let importer = join(source_name.as_bytes(), relative);
                    Ok((active, proof, importer))
                })();
                let (active, proof, importer) = match resolution {
                    Ok(r) => r,
                    Err(code) => {
                        self.diagnostic_at(source, code);
                        continue;
                    }
                };
                for import in &p.imports {
                    work += active.len();
                    if work > 2_000_000 || Instant::now() >= self.deadline {
                        self.diagnostic_at(source, "go_resolution_budget");
                        continue;
                    }
                    let resolved = (|| {
                        let (target_root, target_mod, name) = active
                            .iter()
                            .find(|a| prefix(&import.path, &a.2))
                            .ok_or("go_external_imports_unresolved")?;
                        let tail = import
                            .path
                            .strip_prefix(name)
                            .unwrap()
                            .trim_start_matches('/');
                        if join(target_root, tail.as_bytes())
                            .split(|b| *b == b'/')
                            .any(|p| p == b"vendor")
                            || source.split(|b| *b == b'/').any(|p| p == b"vendor")
                        {
                            return Err("go_vendor_unsupported");
                        }
                        let directory = join(target_root, tail.as_bytes());
                        if parent(source) == directory {
                            return Err("go_self_imports_unsupported");
                        }
                        // Module mode constrains import-path ancestry, not disk ancestry.
                        let components: Vec<_> =
                            import.path.as_bytes().split(|b| *b == b'/').collect();
                        for (i, component) in components.iter().enumerate() {
                            if *component == b"internal"
                                && !within(&importer, &components[..i].join(&b'/'))
                            {
                                return Err("go_internal_imports_unsupported");
                            }
                        }
                        let members = directories.get(&directory).ok_or("go_package_unresolved")?;
                        let mut names = BTreeSet::new();
                        for target in members {
                            work += 1;
                            if work > 2_000_000 || Instant::now() >= self.deadline {
                                return Err("go_resolution_budget");
                            }
                            if nearest(target, &modules).map(|r| r.0) != Some(target_root)
                                || files[target] != "regular"
                            {
                                return Err("go_package_unavailable");
                            }
                            let tp = parsed
                                .get(target)
                                .filter(|p| p.valid)
                                .ok_or("go_package_unavailable")?;
                            let (name, _) = tp.package.as_ref().ok_or("go_package_unavailable")?;
                            names.insert(name);
                        }
                        if names.len() != 1 || names.contains(&"main".to_string()) {
                            return Err("go_ambiguous_packages");
                        }
                        Ok((members, target_mod, names.into_iter().next().unwrap()))
                    })();
                    let (members, target_mod, package) = match resolved {
                        Ok(r) => r,
                        Err(code) => {
                            self.diagnostic_at(source, code);
                            continue;
                        }
                    };
                    let mut proof = proof.clone();
                    proof.push(target_mod.clone());
                    proof.sort();
                    proof.dedup();
                    for target in members {
                        count += 1;
                        if count > self.pair_budget.unwrap_or(RECORDS) {
                            self.diagnostic_at(source, "go_record_budget");
                            break;
                        }
                        // The code graph keeps the pair, not the proof (LM3c review).
                        let lean = self.pair_budget.is_some();
                        let sa = &membership[source];
                        let ta = &membership[target];
                        let mut h = Sha256::new();
                        for f in [
                            b"go-package-import-v1".as_slice(),
                            sa.as_bytes(),
                            ta.as_bytes(),
                        ] {
                            hash_field(&mut h, f);
                        }
                        let edge = format!("edge:{project}:{:x}", h.finalize());
                        // Lean (the code graph): only what it reads, no id to hash.
                        let id = if lean {
                            String::new()
                        } else {
                            let mut h = Sha256::new();
                            for f in [
                                b"go-package-evidence-v1".as_slice(),
                                project.as_bytes(),
                                source,
                                target,
                                import.path.as_bytes(),
                                &(import.offset as u64).to_be_bytes(),
                            ] {
                                hash_field(&mut h, f);
                            }
                            format!("evidence:{project}:{:x}", h.finalize())
                        };
                        let item = Evidence {
                            id,
                            source_file_id: identity("file", project, source),
                            source_location: import.location.clone(),
                            import_specifier: if lean {
                                String::new()
                            } else {
                                import.path.clone()
                            },
                            target_file_id: identity("file", project, target),
                            resolver_kind: "go_local_package_member".into(),
                            target_location: (!lean)
                                .then(|| parsed[target].package.as_ref().unwrap().1.clone()),
                            module_evidence_file_id: None,
                            target_module: (!lean).then(|| package.clone()),
                            symbol_usr: None,
                            configuration_file_ids: (!lean).then(|| {
                                proof.iter().map(|r| identity("file", project, r)).collect()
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
                            self.diagnostic_at(source, "go_evidence_budget");
                            break;
                        }
                        bytes += size;
                        evidence.entry(edge.clone()).or_default().push(item);
                        endpoints.insert(edge, (sa.clone(), ta.clone()));
                    }
                }
            }
        }
        let edges = evidence
            .iter()
            .map(|(id, items)| Edge {
                id: id.clone(),
                source_area_id: endpoints[id].0.clone(),
                target_area_id: endpoints[id].1.clone(),
                kind: "go_import",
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
fn nearest<'a>(
    raw: &[u8],
    roots: &'a BTreeMap<Vec<u8>, Vec<u8>>,
) -> Option<(&'a Vec<u8>, &'a Vec<u8>)> {
    let mut dir = parent(raw);
    loop {
        if let Some(pair) = roots.get_key_value(dir) {
            return Some(pair);
        }
        if dir.is_empty() {
            return None;
        }
        dir = parent(dir);
    }
}
fn prefix(path: &str, module: &str) -> bool {
    path == module
        || path
            .strip_prefix(module)
            .is_some_and(|r| r.starts_with('/'))
}
pub fn diagnostic_message(code: &str) -> &'static str {
    match code {
        "go_configuration_unsupported" => "Go configuration is malformed or outside the literal module/require/use subset; replacements, exclusions and unknown directives are withheld.",
        "go_configuration_budget" => "Go configuration exceeds 64 KiB or 512 scope boundaries; affected analysis is withheld.",
        "go_module_unavailable" => "The nearest observed Go module configuration is missing, unsafe or unavailable.",
        "go_workspace_unavailable" => "The nearest observed Go workspace or one of its explicitly listed modules is unavailable.",
        "go_workspace_membership_unsupported" => "The source module is not explicitly included in the nearest observed Go workspace.",
        "go_module_path_unsupported" => "Non-domain Go module prefixes outside example/test/fixture are withheld to avoid standard-library collisions.",
        "go_ambiguous_modules" => "Duplicate or overlapping workspace module paths make local package selection uncertain.",
        "go_external_imports_unresolved" => "Import is outside the observed local module/workspace; standard-library and external packages are not fetched or guessed.",
        "go_package_unresolved" => "No eligible local package directory matches this import.",
        "go_package_unavailable" => "An observed package member is unavailable, nonregular, conditional, invalid or belongs to a different nested module.",
        "go_ambiguous_packages" => "The target has multiple package names or is a main package, so no importable package is claimed.",
        "go_internal_imports_unsupported" => "The source is outside the target internal package's permitted parent directory.",
        "go_self_imports_unsupported" => "A package cannot import itself.",
        "go_vendor_unsupported" => "Vendored Go inputs are outside this adapter's local module subset.",
        "go_inactive_files" => "Go tests and dot/underscore-prefixed files/directories remain inventory without package input relationships.",
        "go_build_constraints_unsupported" => "Build tags and platform filename constraints are not evaluated; the file and affected target package are withheld.",
        "go_cgo_unsupported" => "Cgo package inputs are not evaluated; affected package relationships are withheld.",
        "go_import_path_unsupported" => "Import literal or path is outside the supported safe Go path subset.",
        "go_invalid_utf8" => "Go source/configuration is not valid UTF-8.",
        "go_parse_errors" => "Go source has syntax errors; no imports or package membership are inferred.",
        "go_file_budget" => "Go source exceeds the 1 MiB parse limit or source bytes are unavailable.",
        "go_scan_budget" => "Go analysis exceeds the 32 MiB input limit.",
        "go_nonregular_files" => "Go source/configuration is nonregular and is not followed.",
        "go_time_budget"|"go_syntax_budget"|"go_resolution_budget" => "Go parsing/resolution reached its time or work limit; omitted analysis stays explicit.",
        "go_record_budget" => "Go analysis reached its 50,000 import/evidence limit.",
        "go_evidence_budget" => "Go evidence reached its 16 MiB limit.",
        _ => "Go analysis is unavailable for this observed input.",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn deadline() -> Instant {
        Instant::now() + Duration::from_secs(10)
    }
    #[test]
    fn strict_manifest_subset_rejects_duplicates_and_invalid_versions() {
        for text in ["module example.com/app\ngo 1.23\nrequire example.com/lib v1.2\n", "module example.com/app\ngo 1.23\nrequire example.com/lib v1.2.3\nrequire example.com/lib v2.0.0\n", "module example.com/app\ngo 0.23\n", "module example.com/app\ngo 1.23\nreplace example.com/lib => ../lib\n"] {
            let p = parse(b"go.mod", text.as_bytes(), deadline(),    Duration::from_millis(100),).unwrap();
            assert!(!p.valid); assert!(p.diagnostics.contains_key("go_configuration_unsupported"));
        }
        assert!(
            parse(
                b"go.mod",
                b"module example.com/app\ngo 1.23\nrequire example.com/lib v1.2.3\n",
                deadline(),
                Duration::from_millis(100),
            )
            .unwrap()
            .valid
        );
    }
    #[test]
    fn literal_subset_rejects_json_only_escapes_and_surrogates() {
        assert_eq!(
            literal(r#""example.com/app/\u006cib""#).as_deref(),
            Some("example.com/app/lib")
        );
        assert!(literal(r#""example.com\/app/lib""#).is_none());
        assert!(literal(r#""\uD800\uDC00""#).is_none());
        assert!(literal(r#""\uDFFF""#).is_none());
        assert_eq!(literal(r#""a\\b""#).as_deref(), Some(r"a\b"));
        for name in [
            "example.com/lib/v1",
            "example.com/lib/v01",
            "example.com/lib/v2.0",
            "gopkg.in/yaml",
        ] {
            assert!(module_major(name).is_none(), "{name}");
        }
    }
    #[test]
    fn adapter_record_budget_applies_to_retained_imports_across_files() {
        let mut analyzer = Analyzer::new(deadline());
        let p = Parsed {
            imports: (0..30_000)
                .map(|offset| Import {
                    path: "example.com/app/lib".into(),
                    location: Location { line: 2, column: 8 },
                    offset,
                })
                .collect(),
            valid: true,
            cacheable: true,
            ..Default::default()
        };
        assert!(analyzer
            .observe(b"a.go", "regular", None, Some(p.clone()), Some(1))
            .unwrap()
            .is_some());
        assert!(analyzer
            .observe(b"b.go", "regular", None, Some(p), Some(1))
            .unwrap()
            .is_none());
        assert_eq!(
            analyzer
                .parsed
                .values()
                .map(|p| p.imports.len())
                .sum::<usize>(),
            RECORDS
        );
        assert!(analyzer.observations.paths[b"b.go".as_slice()].contains_key("go_record_budget"));
        assert!(!analyzer.parsed[b"b.go".as_slice()].valid);
    }
    #[test]
    fn timeout_scan_and_nonregular_limits_preserve_attribution() {
        let mut analyzer = Analyzer::new(deadline());
        analyzer.remaining = 1;
        assert!(analyzer
            .observe(
                b"app/main.go",
                "regular",
                Some(b"package main"),
                None,
                Some(12)
            )
            .unwrap()
            .is_none());
        assert!(
            analyzer.observations.paths[b"app/main.go".as_slice()].contains_key("go_scan_budget")
        );
        analyzer.deadline = Instant::now();
        assert!(analyzer
            .observe(b"tiny.go", "regular", Some(b""), None, Some(0))
            .unwrap()
            .is_none());
        assert!(analyzer.observations.paths[b"tiny.go".as_slice()].contains_key("go_time_budget"));
        assert!(analyzer
            .observe(b"go.mod", "symlink", None, None, None)
            .unwrap()
            .is_none());
        assert!(
            analyzer.observations.paths[b"go.mod".as_slice()].contains_key("go_nonregular_files")
        );
    }
    #[test]
    fn configuration_scope_budget_withholds_connections_without_losing_inventory_contract() {
        let mut analyzer = Analyzer::new(deadline());
        analyzer
            .observe(
                b"app/main.go",
                "regular",
                Some(b"package main\nimport \"example.com/app/lib\"\n"),
                None,
                Some(46),
            )
            .unwrap();
        let mut files = BTreeMap::new();
        for i in 0..513 {
            files.insert(format!("scope{i}/go.mod").into_bytes(), "regular");
        }
        files.insert(b"app/main.go".to_vec(), "regular");
        let result = analyzer.finish("fixture", &files, &BTreeMap::new());
        assert!(result.edges.is_empty());
        assert_eq!(result.coverage, "partial");
        assert!(result
            .diagnostics
            .iter()
            .any(|d| d.code == "go_configuration_budget"));
    }
    #[test]
    fn underscore_package_is_not_importable_and_escape_omissions_are_explicit() {
        let p = parse(
            b"lib/model.go",
            b"package _\n",
            deadline(),
            Duration::from_millis(100),
        )
        .unwrap();
        assert!(!p.valid);
        let p = parse(
            b"main.go",
            br#"package main
import "example.com/app/\x6cib"
"#,
            deadline(),
            Duration::from_millis(100),
        )
        .unwrap();
        assert!(p.diagnostics.contains_key("go_import_path_unsupported"));
        assert!(p.imports.is_empty());
    }
}
