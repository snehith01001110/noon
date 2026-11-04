//! LM3b: import edges of JavaScript/TypeScript and Python files, from the
//! analyzers the map's import adapters use (`js_index`, `python_index`),
//! resolved to repository files. An import that doesn't resolve is kept with
//! its specifier and the resolver's reason (a Python file in a `setup.py` or
//! `setup.cfg` scope keeps every import so). Only code imports count (the
//! map's `webimports::CODE` kinds); stylesheets and assets don't.
//!
//! Two phases:
//! 1. **Parse:** files whose parse result isn't cached for their digest are
//!    read (without following links) and parsed in batches of at most
//!    `PARSE_BATCH` files or `PARSE_BYTES`, each committed to the store's
//!    `parsed` table with `between` checked before it, so a newer map, a
//!    pause or a forget waits at most one batch and keeps the work done. A
//!    result is cached only under the digest of the bytes parsed, and keyed by
//!    the runtime's build (`worker::build_id`), so new code parses again.
//! 2. **Resolve:** every import is resolved against the current files from the
//!    cached results, so an unchanged importer whose target went or came back
//!    is right. It is quick (zulip: 0.2 s) and runs whole.
//!
//! The analyzers' deterministic budgets apply (web: 32 MiB of source and
//! 50,000 records per build; 1 MiB per file). One reached on the project's own
//! code (JavaScript, TypeScript or Python, not bundled or vendored) makes the
//! base partial, said in its notes; a lockfile, data or minified file past a
//! limit doesn't, as on the map (SM21).

use super::base::Step;
use super::store::{Confidence, Edge, EdgeKind, FileStatus, Note, Store, Target};
use crate::architecture::inventory::{self, Parents};
use crate::architecture::webimports::CODE;
use anyhow::Result;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::io::Read;
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The analyzers' per-file parsing limit.
const MAX_SOURCE: i64 = 1024 * 1024;
/// A parse batch: this many files or bytes, whichever comes first.
const PARSE_BATCH: usize = 256;
const PARSE_BYTES: usize = 16 * 1024 * 1024;
/// Generous: the analyzers' time budgets only matter under extreme load.
const DEADLINE: Duration = Duration::from_secs(120);
const FILE_TIME: Duration = Duration::from_secs(5);
/// The identity namespace of the analyzers' file ids.
const PROJECT: &str = "codegraph";

/// One build's extraction.
pub struct Extraction {
    /// Every analyzed file's outgoing edges (empty when it has none), in the
    /// store's order.
    pub edges: BTreeMap<Vec<u8>, Vec<Edge>>,
    /// The analyzers' budget limits reached on the project's code, if any.
    pub notes: Vec<Note>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Language {
    Web,
    Python,
}

/// The parse cache keys of this build of the runtime.
fn keys() -> (String, String) {
    let build = crate::architecture::worker::build_id();
    (format!("js.v1:{build}"), format!("python.v1:{build}"))
}

/// The cache keys this runtime uses; the rest are pruned.
pub fn cache_keys() -> [String; 2] {
    let (web, python) = keys();
    [web, python]
}

/// A listed regular file's bytes, read without following links, up to `limit`.
fn read(parents: &mut Parents<'_>, path: &[u8], limit: i64) -> Option<Vec<u8>> {
    let (dir, name) = parents.of(path).ok()?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return None;
    }
    let file = unsafe { std::fs::File::from_raw_fd(fd) };
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(limit as u64 + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as i64 <= limit).then_some(bytes)
}

fn digest_of(bytes: &[u8]) -> String {
    format!("sha256:{:x}", Sha256::digest(bytes))
}

/// The analyzers' kind of a stored file.
fn kind(status: FileStatus, digest: &str) -> &'static str {
    match (status, digest) {
        (FileStatus::Skipped, "link") => "symlink",
        (FileStatus::Skipped, _) => "other",
        _ => "regular",
    }
}

/// The store's order of a file's edges (kind, target with unresolved first,
/// specifier), so extracted and stored edges compare equal.
fn sort(edges: &mut [Edge]) {
    edges.sort_by(|a, b| {
        let key = |e: &Edge| {
            let (target, specifier) = match &e.target {
                Target::Path(path) => (Some(path.clone()), String::new()),
                Target::Unresolved(specifier) => (None, specifier.clone()),
            };
            (e.kind.as_str(), target, specifier)
        };
        key(a).cmp(&key(b))
    });
}

/// Collects edges per source: one per (target), counted, at its first line.
#[derive(Default)]
struct Collect {
    by_source: BTreeMap<Vec<u8>, BTreeMap<Target, Edge>>,
}

impl Collect {
    fn add(
        &mut self,
        source: &[u8],
        target: Target,
        resolver: &str,
        reason: Option<&str>,
        line: usize,
    ) {
        let line = u32::try_from(line).ok();
        let edges = self.by_source.entry(source.to_vec()).or_default();
        match edges.get_mut(&target) {
            Some(edge) => {
                edge.count = edge.count.saturating_add(1);
                edge.line = edge.line.min(line).or(line);
            }
            None => {
                edges.insert(
                    target.clone(),
                    Edge {
                        target,
                        kind: EdgeKind::Imports,
                        count: 1,
                        confidence: Confidence::Exact,
                        resolver: resolver.to_owned(),
                        reason: reason.map(str::to_owned),
                        line,
                    },
                );
            }
        }
    }

    fn add_analysis(
        &mut self,
        analysis: &crate::js_index::Analysis,
        unresolved: &[crate::js_index::Unresolved],
        by_id: &HashMap<String, Vec<u8>>,
        code: impl Fn(&str) -> bool,
    ) {
        for edge in analysis.edges.iter().filter(|e| code(e.kind)) {
            for item in analysis.evidence.get(&edge.id).into_iter().flatten() {
                let (Some(source), Some(target)) = (
                    by_id.get(&item.source_file_id),
                    by_id.get(&item.target_file_id),
                ) else {
                    continue;
                };
                self.add(
                    source,
                    Target::Path(target.clone()),
                    &item.resolver_kind,
                    None,
                    item.source_location.line,
                );
            }
        }
        for u in unresolved.iter().filter(|u| code(&u.kind)) {
            self.add(
                &u.source,
                Target::Unresolved(u.specifier.clone()),
                "unresolved",
                Some(u.code),
                u.line,
            );
        }
    }
}

/// The project's own code: what a budget limit on makes the base partial.
fn own_code(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    let extension = name.rsplit(|b| *b == b'.').next().unwrap_or_default();
    matches!(
        extension,
        b"js" | b"jsx" | b"mjs" | b"cjs" | b"ts" | b"tsx" | b"mts" | b"cts" | b"py"
    ) && !inventory::is_bundled(path)
}

/// Parses `path` with a fresh analyzer of `language`: the result to cache, if
/// it is cacheable and the bytes are those the base hashed.
fn parse(language: Language, path: &[u8], content: &[u8], digest: &str) -> Result<Option<Vec<u8>>> {
    let read_digest = digest_of(content);
    let deadline = Instant::now() + DEADLINE;
    let durable = match language {
        Language::Web => crate::js_index::Analyzer::for_architecture(deadline, FILE_TIME)
            .observe_cached(
                path,
                "regular",
                read_digest.as_bytes(),
                Some(content),
                None,
                Some(content.len()),
            )?
            .map(|p| serde_json::to_vec(&*p))
            .transpose()?,
        Language::Python => crate::python_index::Analyzer::for_architecture(deadline, FILE_TIME)
            .observe(path, "regular", Some(content), None, Some(content.len()))?
            .map(|p| serde_json::to_vec(&p))
            .transpose()?,
    };
    Ok(durable.filter(|_| read_digest == digest))
}

/// Extracts the import edges of the stored files (`rows`: path, status,
/// digest, size, in path order), reading through `parents` and committing
/// parse results batch by batch. None when `between` stopped it.
pub fn extract(
    store: &mut Store,
    parents: &mut Parents<'_>,
    rows: &[super::store::StoredFile],
    between: &mut dyn FnMut() -> Step,
) -> Result<Option<Extraction>> {
    let (web_key, python_key) = keys();
    let mut web_cache = store.parsed(&web_key)?;
    let mut python_cache = store.parsed(&python_key)?;
    let readable = |status: FileStatus, digest: &str, size: i64| {
        kind(status, digest) == "regular" && size <= MAX_SOURCE
    };

    // 1. Parse what isn't cached, in committed batches.
    let mut todo: Vec<(&[u8], Language, &str)> = Vec::new();
    for (path, status, digest, size) in rows {
        if !readable(*status, digest, *size) {
            continue;
        }
        if crate::js_index::supported(path)
            && web_cache
                .get(path)
                .is_none_or(|(cached, _)| cached != digest)
        {
            todo.push((path, Language::Web, digest));
        }
        if crate::python_index::supported(path)
            && python_cache
                .get(path)
                .is_none_or(|(cached, _)| cached != digest)
        {
            todo.push((path, Language::Python, digest));
        }
    }
    let mut next = 0;
    while next < todo.len() {
        if let Step::Stop = between() {
            return Ok(None);
        }
        let mut parsed: Vec<(&[u8], Language, &str, Vec<u8>)> = Vec::new();
        let (mut files, mut bytes) = (0usize, 0usize);
        while next < todo.len() && files < PARSE_BATCH && bytes < PARSE_BYTES {
            let (path, language, digest) = todo[next];
            next += 1;
            files += 1;
            let Some(content) = read(parents, path, MAX_SOURCE) else {
                continue;
            };
            bytes += content.len();
            if let Some(data) = parse(language, path, &content, digest)? {
                parsed.push((path, language, digest, data));
            }
        }
        let mut batch = store.base_batch()?;
        for (path, language, digest, data) in &parsed {
            let key = match language {
                Language::Web => &web_key,
                Language::Python => &python_key,
            };
            batch.put_parsed(path, key, digest, data)?;
        }
        batch.commit()?;
        for (path, language, digest, data) in parsed {
            let cache = match language {
                Language::Web => &mut web_cache,
                Language::Python => &mut python_cache,
            };
            cache.insert(path.to_vec(), (digest.to_owned(), data));
        }
    }

    // 2. Resolve every import against the current files.
    let files: BTreeMap<Vec<u8>, &'static str> = rows
        .iter()
        .map(|(path, status, digest, _)| (path.clone(), kind(*status, digest)))
        .collect();
    let membership: BTreeMap<Vec<u8>, String> = files
        .keys()
        .map(|path| (path.clone(), String::new()))
        .collect();
    let by_id: HashMap<String, Vec<u8>> = files
        .keys()
        .map(|path| (crate::graph::identity("file", PROJECT, path), path.clone()))
        .collect();
    let deadline = Instant::now() + DEADLINE;
    let mut analyzed: Vec<Vec<u8>> = Vec::new();
    let mut collect = Collect::default();

    let mut web = crate::js_index::Analyzer::for_architecture(deadline, FILE_TIME);
    for (path, status, digest, size) in rows.iter().filter(|r| crate::js_index::supported(&r.0)) {
        analyzed.push(path.clone());
        let kind = kind(*status, digest);
        let retained = web_cache
            .get(path)
            .filter(|(cached, _)| cached == digest)
            .and_then(|(_, data)| serde_json::from_slice::<crate::js_index::Parsed>(data).ok())
            .map(Arc::new);
        let length = readable(*status, digest, *size).then_some(*size as usize);
        match (retained, length) {
            (Some(retained), Some(length)) => {
                let _ = web.observe_cached(
                    path,
                    kind,
                    digest.as_bytes(),
                    None,
                    Some(retained),
                    Some(length),
                );
            }
            // Not cacheable, or changed since the base hashed it: parsed here.
            (None, Some(_)) => {
                let content = read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let _ = web.observe_cached(
                    path,
                    kind,
                    digest.as_bytes(),
                    content.as_deref(),
                    None,
                    length,
                );
            }
            // Over the per-file limit or not a regular file: the analyzer notes it.
            (_, None) => {
                let _ = web.observe_cached(path, kind, digest.as_bytes(), None, None, None);
            }
        }
    }
    let (analysis, unresolved) = web.finish_collecting(PROJECT, &files, &membership);
    collect.add_analysis(&analysis, &unresolved, &by_id, |kind| CODE.contains(&kind));
    let mut notes = budget_notes(&analysis);

    let mut python = crate::python_index::Analyzer::for_architecture(deadline, FILE_TIME);
    for (path, status, digest, size) in rows.iter().filter(|r| crate::python_index::supported(&r.0))
    {
        analyzed.push(path.clone());
        let kind = kind(*status, digest);
        let retained = python_cache
            .get(path)
            .filter(|(cached, _)| cached == digest)
            .and_then(|(_, data)| serde_json::from_slice::<crate::python_index::Parsed>(data).ok());
        let length = readable(*status, digest, *size).then_some(*size as usize);
        match (retained, length) {
            (Some(retained), Some(length)) => {
                let _ = python.observe(path, kind, None, Some(retained), Some(length));
            }
            (None, Some(_)) => {
                let content = read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let _ = python.observe(path, kind, content.as_deref(), None, length);
            }
            (_, None) => {
                let _ = python.observe(path, kind, None, None, None);
            }
        }
    }
    let (analysis, unresolved) = python.finish_collecting(PROJECT, &files, &membership);
    collect.add_analysis(&analysis, &unresolved, &by_id, |kind| kind == "import");
    notes.extend(budget_notes(&analysis));

    let mut edges: BTreeMap<Vec<u8>, Vec<Edge>> = analyzed
        .into_iter()
        .map(|path| (path, Vec::new()))
        .collect();
    for (source, targets) in collect.by_source {
        let mut list: Vec<Edge> = targets.into_values().collect();
        sort(&mut list);
        edges.insert(source, list);
    }
    notes.sort_by(|a, b| (&a.code, &a.message).cmp(&(&b.code, &b.message)));
    notes.dedup();
    Ok(Some(Extraction { edges, notes }))
}

/// The analyzer's budget limits reached on the project's own code, as notes
/// (`analysis_budget`). A limit reached without a file (more than 512 Python
/// configuration folders, say: its total exceeds what files record) counts
/// too, as in the map's `note_import_limits`; past the analyzer's per-file
/// record (4,096 paths), its totals count, whatever the files.
fn budget_notes(analysis: &crate::js_index::Analysis) -> Vec<Note> {
    let mut counts: BTreeMap<&str, usize> = BTreeMap::new();
    let mut on_paths: BTreeMap<&str, usize> = BTreeMap::new();
    for (path, codes) in &analysis.observations.paths {
        for (code, count) in codes.iter().filter(|(code, _)| code.ends_with("_budget")) {
            *on_paths.entry(code.as_str()).or_default() += count;
            if own_code(path) {
                *counts.entry(code.as_str()).or_default() += count;
            }
        }
    }
    for d in analysis
        .diagnostics
        .iter()
        .filter(|d| d.code.ends_with("_budget"))
    {
        let recorded = on_paths.get(d.code.as_str()).copied().unwrap_or(0);
        if d.count > recorded && !counts.contains_key(d.code.as_str()) {
            counts.insert(d.code.as_str(), d.count - recorded);
        }
    }
    if analysis.observations.incomplete {
        for d in analysis
            .diagnostics
            .iter()
            .filter(|d| d.code.ends_with("_budget"))
        {
            counts.entry(d.code.as_str()).or_insert(d.count);
        }
    }
    counts
        .into_iter()
        .map(|(code, count)| {
            let message = analysis
                .diagnostics
                .iter()
                .find(|d| d.code == code)
                .map_or("", |d| d.message.as_str());
            Note {
                code: "analysis_budget".into(),
                message: format!("{code} ({count} files): {message}"),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codegraph::store::{BaseMeta, FileRow, Status};
    use std::fs;

    fn digest(bytes: &[u8]) -> String {
        digest_of(bytes)
    }

    #[test]
    fn relative_imports_resolve_to_files_and_others_are_kept_unresolved() {
        let temp = tempfile::tempdir().unwrap();
        let repo = temp.path().join("repo");
        let files: &[(&str, &str)] = &[
            ("web/package.json", "{\"name\": \"web\"}\n"),
            (
                "web/tsconfig.json",
                "{\"compilerOptions\": {\"moduleResolution\": \"bundler\"}}\n",
            ),
            (
                "web/src/a.ts",
                "import { b } from './b';\nimport React from 'react';\n",
            ),
            ("web/src/b.ts", "export const b = 1;\n"),
            ("pkg/__init__.py", ""),
            ("pkg/mod.py", "from .other import x\nimport os\n"),
            ("pkg/other.py", "x = 1\n"),
        ];
        for (path, content) in files {
            let path = repo.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, content).unwrap();
        }
        let project = temp.path().join("project");
        fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .begin_base(
                &BaseMeta {
                    extractor: "test".into(),
                    generation: 1,
                    head: String::new(),
                    index_sha256: String::new(),
                    publication_id: "sha256:p".into(),
                },
                "sha256:listing",
            )
            .unwrap();
        let mut batch = store.base_batch().unwrap();
        for (path, content) in files {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: content.len() as i64,
                        lines: None,
                        digest: digest(content.as_bytes()),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    &[],
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        let root = fs::File::open(&repo).unwrap();
        let mut parents = Parents::new(&root);
        let rows = store.file_rows().unwrap();
        let extraction = extract(&mut store, &mut parents, &rows, &mut || Step::Continue)
            .unwrap()
            .unwrap();
        let targets = |source: &str| -> Vec<Target> {
            extraction.edges[source.as_bytes()]
                .iter()
                .map(|e| e.target.clone())
                .collect()
        };
        assert_eq!(
            targets("web/src/a.ts"),
            [
                Target::Unresolved("react".into()),
                Target::Path(b"web/src/b.ts".to_vec())
            ]
        );
        assert_eq!(
            targets("pkg/mod.py"),
            [
                Target::Unresolved("os".into()),
                Target::Path(b"pkg/other.py".to_vec())
            ]
        );
        assert!(
            extraction.notes.is_empty(),
            "{:?}",
            extraction
                .notes
                .iter()
                .map(|n| &n.message)
                .collect::<Vec<_>>()
        );
    }

    /// A repository of `files` (path, content) with its stored base.
    fn setup(files: &[(String, Vec<u8>)]) -> (tempfile::TempDir, std::path::PathBuf, Store) {
        let temp = tempfile::tempdir().unwrap();
        let repo = temp.path().join("repo");
        for (path, content) in files {
            let path = repo.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, content).unwrap();
        }
        let project = temp.path().join("project");
        fs::create_dir(&project).unwrap();
        let mut store = Store::open(&project).unwrap().store;
        store
            .begin_base(
                &BaseMeta {
                    extractor: "test".into(),
                    generation: 1,
                    head: String::new(),
                    index_sha256: String::new(),
                    publication_id: "sha256:p".into(),
                },
                "sha256:listing",
            )
            .unwrap();
        let mut batch = store.base_batch().unwrap();
        for (path, content) in files {
            batch
                .put_file(
                    &FileRow {
                        path: path.as_bytes().to_vec(),
                        owner: None,
                        language: None,
                        size: content.len() as i64,
                        lines: None,
                        digest: digest(content),
                        flags: 0,
                        status: FileStatus::Extracted,
                        stamp: None,
                    },
                    &[],
                )
                .unwrap();
        }
        batch.commit().unwrap();
        store.finish_base(Status::Complete, &[]).unwrap();
        (temp, repo, store)
    }

    fn parsed_rows(store: &Store) -> i64 {
        store
            .conn
            .query_row("SELECT count(*) FROM parsed", [], |r| r.get(0))
            .unwrap()
    }

    #[test]
    fn an_interrupted_extraction_keeps_the_batches_it_parsed() {
        // LM3b review: one uninterrupted step lost all its parsing to a newer map.
        let files: Vec<(String, Vec<u8>)> = (0..600)
            .map(|n| {
                (
                    format!("src/f{n:03}.js"),
                    format!("export const v = {n};\n").into_bytes(),
                )
            })
            .collect();
        let (_temp, repo, mut store) = setup(&files);
        let root = fs::File::open(&repo).unwrap();
        let rows = store.file_rows().unwrap();
        let mut calls = 0;
        let mut stop_second = || {
            calls += 1;
            if calls >= 2 {
                Step::Stop
            } else {
                Step::Continue
            }
        };
        let mut parents = Parents::new(&root);
        assert!(extract(&mut store, &mut parents, &rows, &mut stop_second)
            .unwrap()
            .is_none());
        assert_eq!(
            parsed_rows(&store),
            PARSE_BATCH as i64,
            "the first batch was kept"
        );
        // The next build parses only the rest.
        let mut seen = 0;
        let mut count = || {
            seen += 1;
            Step::Continue
        };
        let mut parents = Parents::new(&root);
        let extraction = extract(&mut store, &mut parents, &rows, &mut count)
            .unwrap()
            .unwrap();
        assert_eq!(seen, 2, "two more batches: 344 files");
        assert_eq!(parsed_rows(&store), 600);
        assert_eq!(extraction.edges.len(), 600);
    }

    #[test]
    fn lost_imports_and_limits_on_own_code_are_said_and_data_files_are_not() {
        let big_py = format!("import os\n{}", "x = 1\n".repeat(200_000)).into_bytes();
        let big_json = format!("{{\"data\": \"{}\"}}\n", "x".repeat(1_100_000)).into_bytes();
        let files = vec![
            // A setup.py scope: Python resolution is withheld, every import kept.
            (
                "legacy/setup.py".to_owned(),
                b"from setuptools import setup\n".to_vec(),
            ),
            ("legacy/pkg/__init__.py".to_owned(), Vec::new()),
            (
                "legacy/pkg/a.py".to_owned(),
                b"from . import b\nimport json\n".to_vec(),
            ),
            ("data/big.json".to_owned(), big_json),
        ];
        let (_temp, repo, mut store) = setup(&files);
        let root = fs::File::open(&repo).unwrap();
        let rows = store.file_rows().unwrap();
        let mut parents = Parents::new(&root);
        let extraction = extract(&mut store, &mut parents, &rows, &mut || Step::Continue)
            .unwrap()
            .unwrap();
        let a = &extraction.edges[b"legacy/pkg/a.py".as_slice()];
        assert_eq!(a.len(), 2, "{a:?}");
        assert!(a.iter().all(|e| matches!(e.target, Target::Unresolved(_))
            && e.reason.as_deref() == Some("python_configuration_unavailable")));
        assert!(
            extraction.notes.is_empty(),
            "a big data file isn't a limit: {:?}",
            extraction
                .notes
                .iter()
                .map(|n| &n.message)
                .collect::<Vec<_>>()
        );
        // A Python file over 1 MiB is: its imports are lost.
        let files = vec![("big.py".to_owned(), big_py)];
        let (_temp, repo, mut store) = setup(&files);
        let root = fs::File::open(&repo).unwrap();
        let rows = store.file_rows().unwrap();
        let mut parents = Parents::new(&root);
        let extraction = extract(&mut store, &mut parents, &rows, &mut || Step::Continue)
            .unwrap()
            .unwrap();
        assert!(
            extraction
                .notes
                .iter()
                .any(|n| n.message.starts_with("python_file_budget")),
            "{:?}",
            extraction
                .notes
                .iter()
                .map(|n| &n.message)
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn parse_results_of_another_runtime_build_are_pruned() {
        let files = vec![("a.js".to_owned(), b"export const a = 1;\n".to_vec())];
        let (_temp, _repo, mut store) = setup(&files);
        let mut batch = store.base_batch().unwrap();
        batch
            .put_parsed(b"a.js", "js.v1:uuid:older", "sha256:x", b"{}")
            .unwrap();
        batch
            .put_parsed(b"a.js", &cache_keys()[0], "sha256:x", b"{}")
            .unwrap();
        batch.prune_parsed(&cache_keys()).unwrap();
        batch.commit().unwrap();
        assert_eq!(parsed_rows(&store), 1);
        assert!(store.parsed("js.v1:uuid:older").unwrap().is_empty());
    }

    #[test]
    fn a_limit_reached_without_a_file_is_said() {
        // LM3b review: more than 512 Python configuration folders withhold
        // every Python import with one diagnostic that names no file.
        let mut files = Vec::new();
        for n in 0..520 {
            files.push((
                format!("p{n:03}/pyproject.toml"),
                b"[project]\nname = \"p\"\n".to_vec(),
            ));
            files.push((format!("p{n:03}/a.py"), b"from . import b\n".to_vec()));
        }
        let (_temp, repo, mut store) = setup(&files);
        let root = fs::File::open(&repo).unwrap();
        let rows = store.file_rows().unwrap();
        let mut parents = Parents::new(&root);
        let extraction = extract(&mut store, &mut parents, &rows, &mut || Step::Continue)
            .unwrap()
            .unwrap();
        assert!(
            extraction
                .notes
                .iter()
                .any(|n| n.message.starts_with("python_configuration_budget")),
            "{:?}",
            extraction
                .notes
                .iter()
                .map(|n| &n.message)
                .collect::<Vec<_>>()
        );
    }
}
