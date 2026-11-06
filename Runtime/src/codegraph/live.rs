//! LM5b: the import edges of a task's overlaid files, resolved in the task's
//! view of the repository: the base without what the task changed, plus its
//! added and modified files.
//!
//! The analyzers are the base's (`extract`). Each delta runs them on two kinds
//! of files, in path order:
//! - the task's changed code files (up to [`MAX_SOURCES`]);
//! - the files their resolution reads:
//!   - JavaScript and TypeScript configuration: `package.json`,
//!     `tsconfig*.json`, `jsconfig*.json`, and every file their relative
//!     `extends` and `references` reach, followed as the resolver does
//!     (LM5b review);
//!   - Python's `pyproject.toml`, `setup.py` and `__init__.py`;
//!   - LM5c: every Go, Rust and Swift file, in its context form (without its
//!     own imports, `use`s or type references): a Go package's members, a
//!     crate's module tree and a Swift module's declarations are what the
//!     resolution reads.
//!
//! **Where parses come from.**
//! - A base file's parse comes from the base's parse cache when its digest is
//!   the base's.
//! - A changed file's parse comes from [`Parses`], this process's cache by
//!   path and digest, so a delta parses only the files whose digest moved
//!   (LM5b review).
//! - Anything else is read from the worktree, and is fingerprinted by the
//!   bytes read, never by its row's digest: the analyzers' own cache is keyed
//!   by that fingerprint (LM5b review).
//!
//! Every other file only needs to be present: the view's file list.
//!
//! **What is stored** are the changed files' outgoing edges, unresolved
//! imports included, as the base stores a file's.
//! - A file the task didn't change keeps the base's edges.
//! - An edge into a file the task deleted is the reader's to drop.
//! - An unchanged importer of a file the task added stays as the base resolved
//!   it.
//!
//! The analyzers' budgets apply to what one delta observes; context files,
//! in their context form, spend none of the import budgets. Nothing here
//! writes to the base's parse cache.

use super::extract::{
    self, Collect, Language, Resolving, DEADLINE, FILE_TIME, MAX_SOURCE, PROJECT,
};
use super::store::{Edge, Note, OverlayBatch, StoredFile};
use crate::architecture::inventory::Parents;
use crate::architecture::webimports::CODE;
use anyhow::Result;
use base64::Engine;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Instant;

/// At most this many changed files are resolved in one delta, in path order;
/// the rest keep the edges they had (`overlay_edges_budget`).
pub const MAX_SOURCES: usize = 1024;
/// Changed files' parses kept per language, oldest out first.
const KEPT_PARSES: usize = 4096;
/// LM5c review: context files' parses kept per language when the base's
/// parse cache doesn't hold them (a file that isn't cacheable, or a cache of
/// an older runtime build), so each is parsed once per process.
const KEPT_CONTEXT: usize = 16_384;
/// LM5c review: at most this many context files parsed afresh per language
/// in one delta; past it, the language's changed files keep their edges this
/// delta (`overlay_edges_deferred`), the parses done kept for the next.
const MAX_FRESH_CONTEXT: usize = 512;
/// Configuration files reached through `extends` and `references` at most, as
/// the resolver's profiles are (500).
const MAX_FOLLOWED: usize = 500;

/// Whether a changed file at `path` gets edges: JavaScript, TypeScript and
/// Python code (LM5b), Go, Rust and Swift code (LM5c). Configuration and
/// manifests have no imports, and aren't counted against [`MAX_SOURCES`].
pub fn resolves(path: &[u8]) -> bool {
    (crate::js_index::supported(path) && !path.ends_with(b".json") && !path.ends_with(b".jsonc"))
        || crate::python_index::supported(path)
        || path.ends_with(b".go")
        || path.ends_with(b".rs")
        || (path.ends_with(b".swift") && !crate::swift_index::manifest(path))
        || crate::java_index::supported(path)
}

fn name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

/// A JavaScript or TypeScript project file (whose `extends` and `references`
/// are followed).
fn project_file(path: &[u8]) -> bool {
    let name = name(path);
    (name.starts_with(b"tsconfig") || name.starts_with(b"jsconfig")) && name.ends_with(b".json")
}

/// A file whose parse the web resolution reads, by its name: package manifests
/// and project files.
fn web_context(path: &[u8]) -> bool {
    name(path) == b"package.json" || project_file(path)
}

/// Configuration an analyzer reads by its name in the file list, not among
/// its supported files, whose change still changes what resolves: Python's
/// `setup.cfg` (a package boundary, legacy setuptools), Rust's
/// `.cargo/config(.toml)` (custom roots). A delta touching one wakes its
/// language (LM5c review).
fn python_wakes(path: &[u8]) -> bool {
    name(path) == b"setup.cfg"
}
fn rust_wakes(path: &[u8]) -> bool {
    path.ends_with(b".cargo/config") || path.ends_with(b".cargo/config.toml")
}
fn nothing_wakes(_: &[u8]) -> bool {
    false
}

/// A file whose parse the Python resolution reads: project files and package
/// markers.
fn python_context(path: &[u8]) -> bool {
    matches!(name(path), b"pyproject.toml" | b"setup.py" | b"__init__.py")
}

/// MS4 review: the file a configuration's bare `extends` names inside its
/// package (`@acme/tsconfig/base.json` → `base.json`; no subpath →
/// `tsconfig.json`; `.json` appended as the resolver does).
fn bare_extends(config: &serde_json::Value) -> Option<String> {
    let extends = config.get("extends")?.as_str()?;
    if extends.starts_with('.') || extends.starts_with('/') {
        return None;
    }
    let mut parts = extends.split('/');
    let first = parts.next()?;
    if first.starts_with('@') {
        parts.next()?;
    }
    let rest: Vec<&str> = parts.collect();
    let mut file = if rest.is_empty() {
        "tsconfig.json".to_owned()
    } else {
        rest.join("/")
    };
    if file
        .split('/')
        .any(|s| s.is_empty() || s == "." || s == "..")
    {
        return None;
    }
    if !file.ends_with(".json") && !file.ends_with(".jsonc") {
        file.push_str(".json");
    }
    Some(file)
}

/// The files a configuration's `extends` and `references` name, as the
/// resolver reads them (`web_resolve::profile`): relative only, `.json`
/// appended to an extension-less `extends`, a reference's folder meaning its
/// `tsconfig.json`.
fn followed(path: &[u8], config: &serde_json::Value) -> Vec<Vec<u8>> {
    let dir = crate::web_resolve::base(path);
    let mut out = Vec::new();
    if let Some(extends) = config.get("extends").and_then(|e| e.as_str()) {
        if extends.starts_with("./") || extends.starts_with("../") {
            if let Some(mut target) = crate::swift_modules::relative(dir, extends) {
                if !target.ends_with(b".json") && !target.ends_with(b".jsonc") {
                    target.extend_from_slice(b".json");
                }
                out.push(target);
            }
        }
    }
    for reference in config
        .get("references")
        .and_then(|r| r.as_array())
        .into_iter()
        .flatten()
    {
        let Some(path) = reference.get("path").and_then(|p| p.as_str()) else {
            continue;
        };
        if path.is_empty() || path.starts_with('/') {
            continue;
        }
        if let Some(mut target) = crate::swift_modules::relative(dir, path) {
            if !target.ends_with(b".json") {
                if !target.is_empty() {
                    target.push(b'/');
                }
                target.extend_from_slice(b"tsconfig.json");
            }
            out.push(target);
        }
    }
    out
}

/// This process's parses of changed files by path and digest, for one
/// language: a delta parses only what moved (LM5b review).
pub(super) struct Parses<T> {
    map: HashMap<(Vec<u8>, String), T>,
    order: VecDeque<(Vec<u8>, String)>,
    kept: usize,
}

impl<T: Clone> Parses<T> {
    fn new() -> Self {
        Self::keeping(KEPT_PARSES)
    }
    fn keeping(kept: usize) -> Self {
        Self {
            map: HashMap::new(),
            order: VecDeque::new(),
            kept,
        }
    }
    fn get(&self, path: &[u8], digest: &str) -> Option<T> {
        self.map.get(&(path.to_vec(), digest.to_owned())).cloned()
    }
    fn put(&mut self, path: &[u8], digest: &str, value: T) {
        let key = (path.to_vec(), digest.to_owned());
        if self.map.insert(key.clone(), value).is_none() {
            self.order.push_back(key);
            while self.order.len() > self.kept {
                if let Some(old) = self.order.pop_front() {
                    self.map.remove(&old);
                }
            }
        }
    }
}

static WEB_PARSES: LazyLock<Mutex<Parses<Arc<crate::js_index::Parsed>>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static PYTHON_PARSES: LazyLock<Mutex<Parses<crate::python_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static GO_PARSES: LazyLock<Mutex<Parses<crate::go_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static RUST_PARSES: LazyLock<Mutex<Parses<crate::rust_loose::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static SWIFT_PARSES: LazyLock<Mutex<Parses<crate::swift_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static PYTHON_CONTEXT: LazyLock<Mutex<Parses<crate::python_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::keeping(KEPT_CONTEXT)));
static GO_CONTEXT: LazyLock<Mutex<Parses<crate::go_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::keeping(KEPT_CONTEXT)));
static RUST_CONTEXT: LazyLock<Mutex<Parses<crate::rust_loose::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::keeping(KEPT_CONTEXT)));
static SWIFT_CONTEXT: LazyLock<Mutex<Parses<crate::swift_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::keeping(KEPT_CONTEXT)));
static JAVA_PARSES: LazyLock<Mutex<Parses<crate::java_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::new()));
static JAVA_CONTEXT: LazyLock<Mutex<Parses<crate::java_index::Parsed>>> =
    LazyLock::new(|| Mutex::new(Parses::keeping(KEPT_CONTEXT)));

/// A cache's lock, also after a panic elsewhere left it poisoned (its entries
/// are whole: each is inserted at once).
fn lock<T>(parses: &Mutex<Parses<T>>) -> std::sync::MutexGuard<'_, Parses<T>> {
    parses
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// One delta's resolution.
#[derive(Default, Debug)]
pub struct Resolved {
    /// Each resolved changed file's edges (empty when it has none), in the
    /// store's order. A file whose language's analysis panicked is absent, and
    /// keeps the edges it had.
    pub edges: BTreeMap<Vec<u8>, Vec<Edge>>,
    /// Budget limits reached, an analyzer that panicked, changed files left
    /// for later.
    pub notes: Vec<Note>,
    /// TR1b: how many changed files it left without edges, kept per task.
    pub unresolved: super::store::Unresolved,
}

/// Which languages one delta resolves (LM5c review): those of the paths it
/// named or found (`touched`), or every one on a relist; Go, Rust and Swift not
/// while a base is being built (its rows are stale until the relist after it,
/// against a warm parse cache).
pub struct Scope<'a> {
    pub touched: &'a [Vec<u8>],
    /// LMF1 review: the touched paths whose presence or kind in the view
    /// changed (added, deleted, reverted; regular or not). A JavaScript or
    /// TypeScript import can reach any file (`./App.vue`, an `.svg`), so these
    /// wake the web analysis whatever their extension.
    pub appeared: &'a [Vec<u8>],
    pub relist: bool,
    pub building: bool,
}

/// Resolves the changed files `sources` (path, digest), all of them resolvable,
/// in the view `batch` holds, reading through `parents` (the task's worktree),
/// for the languages `scope` names.
pub fn resolve(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    sources: &[(Vec<u8>, String)],
    scope: Scope<'_>,
) -> Result<Resolved> {
    let mut resolved = Resolved::default();
    let all_sources = sources;
    let (sources, rest) = sources.split_at(sources.len().min(MAX_SOURCES));
    // TR1b: whether each language this delta evaluated resolved its files
    // (false: deferred, its analyzer failed, or skipped while a base builds).
    let mut evaluated: BTreeMap<String, bool> = BTreeMap::new();
    if !rest.is_empty() {
        resolved.notes.push(Note {
            code: "overlay_edges_budget".into(),
            message: format!(
                "{} changed files past the first {MAX_SOURCES} kept the edges they had.",
                rest.len()
            ),
        });
    }
    if sources.is_empty() {
        resolved.unresolved.all = true;
        return Ok(resolved);
    }
    let view = batch.view_rows()?;
    let files: BTreeMap<Vec<u8>, &'static str> = view
        .iter()
        .map(|(path, status, digest, _)| (path.clone(), extract::kind(*status, digest)))
        .collect();
    let membership: BTreeMap<Vec<u8>, String> = files
        .keys()
        .map(|path| (path.clone(), String::new()))
        .collect();
    let wanted: HashSet<&[u8]> = sources.iter().map(|(path, _)| path.as_slice()).collect();
    // Analyzers' file ids name their paths; only the view's files count.
    let path_of = |id: &str| -> Option<Vec<u8>> {
        let encoded = id.strip_prefix(&format!("file:{PROJECT}:"))?;
        let path = base64::engine::general_purpose::URL_SAFE_NO_PAD
            .decode(encoded)
            .ok()?;
        files.contains_key(&path).then_some(path)
    };
    let mut collect = Collect::default();
    let mut analyzed: Vec<Vec<u8>> = Vec::new();
    let wants = |supported: fn(&[u8]) -> bool, wakes: &dyn Fn(&[u8]) -> bool| {
        sources.iter().any(|(p, _)| supported(p))
            && (scope.relist || scope.touched.iter().any(|p| supported(p) || wakes(p)))
    };
    let appeared: HashSet<&[u8]> = scope.appeared.iter().map(Vec::as_slice).collect();
    let web_wakes = |path: &[u8]| appeared.contains(path);
    let deferred = |language: Language| {
        Note {
        code: "overlay_edges_deferred".into(),
        message: format!(
            "The {language:?} edges of the changed files wait: more than {MAX_FRESH_CONTEXT} files to parse first."
        ),
    }
    };

    if wants(crate::js_index::supported, &web_wakes) {
        let step = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            extract::test_panic(Language::Web);
            web(batch, parents, &view, &wanted, &files, &membership)
        }));
        match step {
            Ok(result) => {
                let (analysis, unresolved, observed) = result?;
                collect.add_analysis(&analysis, &unresolved, &path_of, |kind| {
                    CODE.contains(&kind)
                });
                resolved.notes.extend(extract::budget_notes(&analysis));
                analyzed.extend(observed);
                evaluated.insert("Web".into(), true);
            }
            Err(_) => {
                resolved.notes.push(extract::panic_note(Language::Web));
                evaluated.insert("Web".into(), false);
            }
        }
    }
    if wants(crate::python_index::supported, &python_wakes) {
        let step = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            extract::test_panic(Language::Python);
            one::<crate::python_index::Analyzer>(
                batch,
                parents,
                &view,
                &wanted,
                crate::python_index::supported,
                python_context,
                &PYTHON_PARSES,
                &PYTHON_CONTEXT,
                &files,
                &membership,
            )
        }));
        match step {
            Ok(result) => match result? {
                Some((analysis, unresolved, observed)) => {
                    collect.add_analysis(
                        &analysis,
                        &unresolved,
                        &path_of,
                        <crate::python_index::Analyzer as Resolving>::counts,
                    );
                    resolved.notes.extend(extract::budget_notes(&analysis));
                    analyzed.extend(observed);
                    evaluated.insert("Python".into(), true);
                }
                None => {
                    resolved.notes.push(deferred(Language::Python));
                    evaluated.insert("Python".into(), false);
                }
            },
            Err(_) => {
                resolved.notes.push(extract::panic_note(Language::Python));
                evaluated.insert("Python".into(), false);
            }
        }
    }
    // LM5c: Go, Rust and Swift resolve against every file of their language
    // (a package's members, the module tree, a module's declarations), each
    // observed in its context form.
    macro_rules! language {
        ($analyzer:ty, $language:expr, $supported:path, $wakes:expr, $parses:expr, $context:expr) => {
            // TR1b: skipped while a base builds, what this delta changed
            // of the language isn't resolved.
            if scope.building && wants($supported, &$wakes) {
                evaluated.insert(format!("{:?}", $language), false);
            }
            if !scope.building && wants($supported, &$wakes) {
                let step = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    extract::test_panic($language);
                    one::<$analyzer>(
                        batch,
                        parents,
                        &view,
                        &wanted,
                        $supported,
                        |_: &[u8]| true,
                        $parses,
                        $context,
                        &files,
                        &membership,
                    )
                }));
                match step {
                    Ok(result) => match result? {
                        Some((analysis, unresolved, observed)) => {
                            collect.add_analysis(
                                &analysis,
                                &unresolved,
                                &path_of,
                                <$analyzer as Resolving>::counts,
                            );
                            resolved.notes.extend(extract::budget_notes(&analysis));
                            analyzed.extend(observed);
                            evaluated.insert(format!("{:?}", $language), true);
                        }
                        None => {
                            resolved.notes.push(deferred($language));
                            evaluated.insert(format!("{:?}", $language), false);
                        }
                    },
                    Err(_) => {
                        resolved.notes.push(extract::panic_note($language));
                        evaluated.insert(format!("{:?}", $language), false);
                    }
                }
            }
        };
    }
    language!(
        crate::go_index::Analyzer,
        Language::Go,
        crate::go_index::supported,
        nothing_wakes,
        &GO_PARSES,
        &GO_CONTEXT
    );
    language!(
        crate::rust_loose::Analyzer,
        Language::Rust,
        crate::rust_index::supported,
        rust_wakes,
        &RUST_PARSES,
        &RUST_CONTEXT
    );
    language!(
        crate::swift_index::Analyzer,
        Language::Swift,
        crate::swift_index::supported,
        nothing_wakes,
        &SWIFT_PARSES,
        &SWIFT_CONTEXT
    );
    language!(
        crate::java_index::Analyzer,
        Language::Java,
        crate::java_index::supported,
        nothing_wakes,
        &JAVA_PARSES,
        &JAVA_CONTEXT
    );

    for path in analyzed {
        resolved.edges.entry(path).or_default();
    }
    for (source, targets) in collect.by_source {
        if let Some(edges) = resolved.edges.get_mut(&source) {
            let mut list: Vec<Edge> = targets.into_values().collect();
            extract::sort(&mut list);
            *edges = list;
        }
    }
    resolved
        .notes
        .sort_by(|a, b| (&a.code, &a.message).cmp(&(&b.code, &b.message)));
    resolved.notes.dedup();
    // TR1b: each language's changed files left without edges. One that
    // resolved: those past the cut; one that didn't (deferred, failed,
    // skipped while building): all of them; one this delta didn't evaluate:
    // at least those past the cut and what it had (files that left the cut
    // for it aren't resolved until it is evaluated).
    for (language, supported) in [
        (
            Language::Web,
            crate::js_index::supported as fn(&[u8]) -> bool,
        ),
        (Language::Python, crate::python_index::supported),
        (Language::Go, crate::go_index::supported),
        (Language::Rust, crate::rust_index::supported),
        (Language::Swift, crate::swift_index::supported),
        (Language::Java, crate::java_index::supported),
    ] {
        let name = format!("{language:?}");
        let count = |list: &[(Vec<u8>, String)]| list.iter().filter(|(p, _)| supported(p)).count();
        let (total, past) = (count(all_sources), count(rest));
        let unresolved = match evaluated.get(&name) {
            _ if total == 0 => super::store::Count::Exactly(0),
            Some(true) => super::store::Count::Exactly(past),
            Some(false) => super::store::Count::Exactly(total),
            None => super::store::Count::AtLeast { past, total },
        };
        resolved.unresolved.languages.insert(name, unresolved);
    }
    Ok(resolved)
}

type Analyzed = (
    crate::js_index::Analysis,
    Vec<crate::js_index::Unresolved>,
    Vec<Vec<u8>>,
);

/// Whether a view row can be read for analysis: a regular file within the
/// analyzers' per-file limit.
fn readable(row: &StoredFile) -> bool {
    extract::kind(row.1, &row.2) == "regular" && row.3 <= MAX_SOURCE
}

/// A file's parse for the web analyzer, and the fingerprint it was parsed
/// under: a changed file's from [`WEB_PARSES`], a base file's from the base's
/// parse cache, else its bytes read now (fingerprinted by their own digest).
struct WebParse {
    fingerprint: String,
    parsed: Option<Arc<crate::js_index::Parsed>>,
    content: Option<Vec<u8>>,
}

fn web_parse(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    key: &str,
    row: &StoredFile,
    source: bool,
) -> Result<WebParse> {
    let (path, _, digest, _) = row;
    let cached = if source {
        lock(&WEB_PARSES).get(path, digest)
    } else {
        batch
            .cached_parse(path, key, digest)?
            .and_then(|data| serde_json::from_slice::<crate::js_index::Parsed>(&data).ok())
            .map(Arc::new)
    };
    if let Some(parsed) = cached {
        return Ok(WebParse {
            fingerprint: digest.clone(),
            parsed: Some(parsed),
            content: None,
        });
    }
    let content = extract::read(parents, path, MAX_SOURCE);
    Ok(WebParse {
        fingerprint: content
            .as_deref()
            .map(extract::digest_of)
            .unwrap_or_default(),
        parsed: None,
        content,
    })
}

/// The web analysis of the changed files `wanted` and the configuration their
/// resolution reads; the changed files it observed.
/// Shared, bounded web configuration discovery for base and live scans.
/// Other JSON is data unless a configuration names it through inheritance.
pub(super) fn web_configuration_context(
    view: &[StoredFile],
    mut read_config: impl FnMut(&StoredFile) -> Result<Option<serde_json::Value>>,
) -> Result<BTreeSet<Vec<u8>>> {
    let rows: HashMap<&[u8], &StoredFile> = view
        .iter()
        .filter(|row| crate::js_index::supported(&row.0))
        .map(|row| (row.0.as_slice(), row))
        .collect();
    let mut context: BTreeSet<Vec<u8>> = rows
        .keys()
        .filter(|path| web_context(path))
        .map(|path| path.to_vec())
        .collect();
    let mut queue: Vec<Vec<u8>> = context
        .iter()
        .filter(|p| project_file(p))
        .cloned()
        .collect();
    let mut followed_count = 0;
    while let Some(path) = queue.pop() {
        let Some(row) = rows.get(path.as_slice()) else {
            continue;
        };
        let config = read_config(row)?;
        let mut targets = config
            .as_ref()
            .map(|config| followed(&path, config))
            .unwrap_or_default();
        // MS4 review: `"extends": "@acme/tsconfig/base.json"` names a workspace
        // package's file; the resolver picks it by the package's name, so each
        // file of that name beside a `package.json` (a few at most) is context.
        if let Some(file) = config.as_ref().and_then(bare_extends) {
            let suffix = [b"/".as_slice(), file.as_bytes()].concat();
            // Sorted, so every delta picks the same ones (MS4 review).
            let mut named: Vec<&&[u8]> = rows.keys().filter(|p| p.ends_with(&suffix)).collect();
            named.sort();
            targets.extend(
                named
                    .into_iter()
                    .filter(|p| {
                        let manifest =
                            [&p[..p.len() - file.len()], b"package.json".as_slice()].concat();
                        rows.contains_key(manifest.as_slice())
                    })
                    .take(8)
                    .map(|p| p.to_vec()),
            );
        }
        for target in targets {
            if followed_count < MAX_FOLLOWED
                && rows.contains_key(target.as_slice())
                && context.insert(target.clone())
            {
                followed_count += 1;
                queue.push(target);
            }
        }
    }
    Ok(context)
}

/// Configuration first, source next, data JSON last; each group keeps path order.
pub(super) fn web_scan_order<'a>(
    view: &'a [StoredFile],
    context: &BTreeSet<Vec<u8>>,
) -> Vec<&'a StoredFile> {
    let mut rows: Vec<_> = view
        .iter()
        .filter(|r| crate::js_index::supported(&r.0))
        .collect();
    rows.sort_by_key(|r| {
        if context.contains(&r.0) {
            0
        } else if !crate::web_resolve::metadata(&r.0) {
            1
        } else {
            2
        }
    });
    rows
}

fn web(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    view: &[StoredFile],
    wanted: &HashSet<&[u8]>,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
) -> Result<Analyzed> {
    let key = Language::Web.key();
    let mut parses: HashMap<Vec<u8>, WebParse> = HashMap::new();
    let context = web_configuration_context(view, |row| {
        if !readable(row) {
            return Ok(None);
        }
        let mut parse = web_parse(batch, parents, &key, row, wanted.contains(row.0.as_slice()))?;
        if parse.parsed.is_none() {
            if let Some(content) = &parse.content {
                parse.parsed =
                    crate::js_index::Analyzer::for_codegraph(Instant::now() + DEADLINE, FILE_TIME)
                        .observe_cached(
                            &row.0,
                            "regular",
                            parse.fingerprint.as_bytes(),
                            Some(content),
                            None,
                            Some(content.len()),
                        )
                        .ok()
                        .flatten();
            }
        }
        let config = parse.parsed.as_ref().and_then(|p| p.config.clone());
        parses.insert(row.0.clone(), parse);
        Ok(config)
    })?;

    let mut analyzer =
        crate::js_index::Analyzer::for_codegraph(Instant::now() + DEADLINE, FILE_TIME);
    let mut observed = Vec::new();
    for row in web_scan_order(view, &context) {
        let (path, status, digest, size) = row;
        let source = wanted.contains(path.as_slice());
        if !source && !context.contains(path) {
            continue;
        }
        if source {
            observed.push(path.clone());
        }
        let kind = extract::kind(*status, digest);
        if !readable(row) {
            let _ = analyzer.observe_cached(path, kind, digest.as_bytes(), None, None, None);
            continue;
        }
        let parse = match parses.remove(path) {
            Some(parse) => parse,
            None => web_parse(batch, parents, &key, row, source)?,
        };
        let result = match &parse.parsed {
            Some(parsed) => analyzer.observe_cached(
                path,
                kind,
                parse.fingerprint.as_bytes(),
                None,
                Some(parsed.clone()),
                Some(*size as usize),
            ),
            None => analyzer.observe_cached(
                path,
                kind,
                parse.fingerprint.as_bytes(),
                parse.content.as_deref(),
                None,
                parse.content.as_ref().map(Vec::len),
            ),
        };
        // A changed file parsed from its bytes is kept under their digest.
        if source && parse.content.is_some() {
            if let Ok(Some(parsed)) = result {
                lock(&WEB_PARSES).put(path, &parse.fingerprint, parsed);
            }
        }
    }
    let (analysis, unresolved) = analyzer.finish_collecting(PROJECT, files, membership);
    Ok((analysis, unresolved, observed))
}

/// The analysis by `A` (Python's, and LM5c's) of the changed files `wanted`
/// and the files `context` names; the changed files it observed. None when
/// more than [`MAX_FRESH_CONTEXT`] context files needed parsing afresh: the
/// parses done are kept for the next delta (LM5c review).
#[allow(clippy::too_many_arguments)]
fn one<A: Resolving>(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    view: &[StoredFile],
    wanted: &HashSet<&[u8]>,
    supported: impl Fn(&[u8]) -> bool,
    context: impl Fn(&[u8]) -> bool,
    parses: &Mutex<Parses<A::Parsed>>,
    contexts: &Mutex<Parses<A::Parsed>>,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
) -> Result<Option<Analyzed>>
where
    A::Parsed: Clone,
{
    let key = A::LANGUAGE.key();
    let mut analyzer = A::start(Instant::now() + DEADLINE);
    let mut observed = Vec::new();
    let mut fresh = 0;
    for row in view.iter().filter(|row| supported(&row.0)) {
        let (path, status, digest, size) = row;
        let source = wanted.contains(path.as_slice());
        if !source && !context(path) {
            continue;
        }
        if source {
            observed.push(path.clone());
        }
        let kind = extract::kind(*status, digest);
        if !readable(row) {
            let _ = analyzer.observe(path, kind, None, None, None);
            continue;
        }
        let mut length = *size as usize;
        let retained = if source {
            lock(parses).get(path, digest)
        } else {
            // A context file in its context form (LM5c): from the base's cache,
            // from this process's by the row's digest, or parsed now from its
            // bytes, once, cacheable or not (LM5c review).
            match batch
                .cached_parse(path, &key, digest)?
                .and_then(|data| serde_json::from_slice::<A::Parsed>(&data).ok())
            {
                Some(parsed) => Some(A::context(parsed)),
                None => {
                    // Bound first: the lookup's guard ends with this statement,
                    // before the `put` below takes the lock again.
                    let kept = lock(contexts).get(path, digest);
                    match kept {
                        Some(parsed) => Some(parsed),
                        None => {
                            fresh += 1;
                            if fresh > MAX_FRESH_CONTEXT {
                                return Ok(None);
                            }
                            extract::read(parents, path, MAX_SOURCE).and_then(|content| {
                                let parsed = A::parse_context(path, &content)?;
                                length = content.len();
                                lock(contexts).put(
                                    path,
                                    &extract::digest_of(&content),
                                    parsed.clone(),
                                );
                                Some(parsed)
                            })
                        }
                    }
                }
            }
        };
        match retained {
            Some(retained) => {
                let _ = analyzer.observe(path, kind, None, Some(retained), Some(length));
            }
            None => {
                let content = extract::read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let result = analyzer.observe(path, kind, content.as_deref(), None, length);
                // A changed file parsed from its bytes is kept under their digest.
                if let (true, Some(content), Ok(Some(parsed))) = (source, &content, result) {
                    lock(parses).put(path, &extract::digest_of(content), parsed);
                }
            }
        }
    }
    let (analysis, unresolved) = analyzer.resolve(files, membership);
    Ok(Some((analysis, unresolved, observed)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extends_and_references_are_followed_as_the_resolver_reads_them() {
        let config = serde_json::json!({
            "extends": "../config/base",
            "references": [{"path": "../lib"}, {"path": "./tsconfig.build.json"}, {"path": "/abs"}]
        });
        assert_eq!(
            followed(b"web/tsconfig.json", &config),
            [
                b"config/base.json".to_vec(),
                b"lib/tsconfig.json".to_vec(),
                b"web/tsconfig.build.json".to_vec()
            ]
        );
        // A package name isn't followed (the resolver doesn't either).
        assert!(followed(
            b"tsconfig.json",
            &serde_json::json!({"extends": "@tsconfig/node"})
        )
        .is_empty());
        assert!(resolves(b"a.ts") && resolves(b"a.py") && resolves(b"a.java"));
        assert!(!resolves(b"package.json") && !resolves(b"a.md"));
    }

    #[test]
    fn kept_parses_go_oldest_first() {
        let mut parses: Parses<u32> = Parses::new();
        for n in 0..(KEPT_PARSES + 2) {
            parses.put(format!("{n}").as_bytes(), "d", n as u32);
        }
        assert_eq!(parses.get(b"0", "d"), None);
        assert_eq!(parses.get(b"1", "d"), None);
        assert_eq!(parses.get(b"2", "d"), Some(2));
        assert_eq!(parses.get(b"2", "other"), None);
    }
}
