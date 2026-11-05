//! LM5b: the import edges of a task's overlaid files, resolved in the task's
//! view of the repository: the base without what the task changed, plus its
//! added and modified files.
//!
//! The analyzers are the base's (`extract`). Each delta runs them on two kinds
//! of files, in path order:
//! - the task's changed files (up to [`MAX_SOURCES`]), read from its worktree;
//! - the files their resolution reads: JavaScript and TypeScript configuration
//!   (`package.json`, `tsconfig*.json`, `jsconfig*.json`), and Python's
//!   `pyproject.toml`, `setup.py` and `__init__.py`. These are taken from the
//!   base's parse cache, or read when uncached or changed.
//!
//! Every other file only needs to be present: the view's file list.
//!
//! What is stored are the changed files' outgoing edges, unresolved imports
//! included, as the base stores a file's. A file the task didn't change keeps
//! the base's edges: an edge into a file the task deleted is the reader's to
//! drop, and an unchanged importer of a file the task added stays as the base
//! resolved it.
//!
//! Go, Rust and Swift are LM5c. The analyzers' budgets apply to what one delta
//! observes. Nothing here writes to the parse cache: it is the base's.

use super::extract::{
    self, Collect, Language, Resolving, DEADLINE, FILE_TIME, MAX_SOURCE, PROJECT,
};
use super::store::{Edge, Note, OverlayBatch, StoredFile};
use crate::architecture::inventory::Parents;
use crate::architecture::webimports::CODE;
use anyhow::Result;
use base64::Engine;
use std::collections::{BTreeMap, HashSet};
use std::sync::Arc;
use std::time::Instant;

/// At most this many changed files are resolved in one delta, in path order;
/// the rest keep the edges they had (`overlay_edges_budget`).
pub const MAX_SOURCES: usize = 1024;

/// Whether a changed file at `path` gets edges in LM5b.
pub fn resolves(path: &[u8]) -> bool {
    crate::js_index::supported(path) || crate::python_index::supported(path)
}

fn name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

/// A file whose parse the web resolution reads: package manifests and
/// TypeScript or JavaScript project files.
fn web_context(path: &[u8]) -> bool {
    let name = name(path);
    name == b"package.json"
        || ((name.starts_with(b"tsconfig") || name.starts_with(b"jsconfig"))
            && name.ends_with(b".json"))
}

/// A file whose parse the Python resolution reads: project files and package
/// markers.
fn python_context(path: &[u8]) -> bool {
    matches!(name(path), b"pyproject.toml" | b"setup.py" | b"__init__.py")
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
}

/// Resolves the changed files `sources` (path, digest), all of them resolvable,
/// in the view `batch` holds, reading through `parents` (the task's worktree).
pub fn resolve(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    sources: &[(Vec<u8>, String)],
) -> Result<Resolved> {
    let mut resolved = Resolved::default();
    let (sources, rest) = sources.split_at(sources.len().min(MAX_SOURCES));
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

    if sources.iter().any(|(p, _)| crate::js_index::supported(p)) {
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
            }
            Err(_) => resolved.notes.push(extract::panic_note(Language::Web)),
        }
    }
    if sources
        .iter()
        .any(|(p, _)| crate::python_index::supported(p))
    {
        let step = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            extract::test_panic(Language::Python);
            one::<crate::python_index::Analyzer>(
                batch,
                parents,
                &view,
                &wanted,
                crate::python_index::supported,
                python_context,
                &files,
                &membership,
            )
        }));
        match step {
            Ok(result) => {
                let (analysis, unresolved, observed) = result?;
                collect.add_analysis(
                    &analysis,
                    &unresolved,
                    &path_of,
                    <crate::python_index::Analyzer as Resolving>::counts,
                );
                resolved.notes.extend(extract::budget_notes(&analysis));
                analyzed.extend(observed);
            }
            Err(_) => resolved.notes.push(extract::panic_note(Language::Python)),
        }
    }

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

/// The web analysis of the changed files `wanted` and the configuration their
/// resolution reads; the changed files it observed.
fn web(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    view: &[StoredFile],
    wanted: &HashSet<&[u8]>,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
) -> Result<Analyzed> {
    let key = Language::Web.key();
    let mut analyzer =
        crate::js_index::Analyzer::for_architecture(Instant::now() + DEADLINE, FILE_TIME);
    let mut observed = Vec::new();
    for row in view.iter().filter(|row| crate::js_index::supported(&row.0)) {
        let (path, status, digest, _) = row;
        let source = wanted.contains(path.as_slice());
        if !source && !web_context(path) {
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
        // A base file's parse from the cache; a changed one's from its bytes.
        let retained = if source {
            None
        } else {
            batch
                .cached_parse(path, &key, digest)?
                .and_then(|data| serde_json::from_slice::<crate::js_index::Parsed>(&data).ok())
                .map(Arc::new)
        };
        match retained {
            Some(retained) => {
                let length = Some(row.3 as usize);
                let _ = analyzer.observe_cached(
                    path,
                    kind,
                    digest.as_bytes(),
                    None,
                    Some(retained),
                    length,
                );
            }
            None => {
                let content = extract::read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let _ = analyzer.observe_cached(
                    path,
                    kind,
                    digest.as_bytes(),
                    content.as_deref(),
                    None,
                    length,
                );
            }
        }
    }
    let (analysis, unresolved) = analyzer.finish_collecting(PROJECT, files, membership);
    Ok((analysis, unresolved, observed))
}

/// The analysis by `A` (Python's, and LM5c's) of the changed files `wanted`
/// and the files `context` names; the changed files it observed.
#[allow(clippy::too_many_arguments)]
fn one<A: Resolving>(
    batch: &OverlayBatch<'_>,
    parents: &mut Parents<'_>,
    view: &[StoredFile],
    wanted: &HashSet<&[u8]>,
    supported: impl Fn(&[u8]) -> bool,
    context: impl Fn(&[u8]) -> bool,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
) -> Result<Analyzed> {
    let key = A::LANGUAGE.key();
    let mut analyzer = A::start(Instant::now() + DEADLINE);
    let mut observed = Vec::new();
    for row in view.iter().filter(|row| supported(&row.0)) {
        let (path, status, digest, _) = row;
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
        let retained = if source {
            None
        } else {
            batch
                .cached_parse(path, &key, digest)?
                .and_then(|data| serde_json::from_slice::<A::Parsed>(&data).ok())
        };
        match retained {
            Some(retained) => {
                let length = Some(row.3 as usize);
                let _ = analyzer.observe(path, kind, None, Some(retained), length);
            }
            None => {
                let content = extract::read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let _ = analyzer.observe(path, kind, content.as_deref(), None, length);
            }
        }
    }
    let (analysis, unresolved) = analyzer.resolve(files, membership);
    Ok((analysis, unresolved, observed))
}
