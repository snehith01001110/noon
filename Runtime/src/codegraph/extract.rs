//! LM3b: import edges of JavaScript/TypeScript and Python files, from the
//! analyzers the map's import adapters use (`js_index`, `python_index`),
//! resolved to repository files. An import that doesn't resolve is kept with
//! its specifier and the resolver's reason. Only code imports count (the map's
//! `webimports::CODE` kinds); stylesheets and assets don't.
//!
//! Each file's parse result is cached by digest (the store's `parsed` table),
//! so a build parses only the files that changed, and every import is resolved
//! again against the current files: an unchanged file whose target appeared or
//! went is right too. The analyzers' deterministic budgets apply (32 MiB of web
//! source and 50,000 records per build, 1 MiB per file); reaching one makes the
//! base partial, said in its notes.

use super::store::{Confidence, Edge, EdgeKind, FileStatus, Note, Store, Target};
use crate::architecture::inventory::Parents;
use crate::architecture::webimports::CODE;
use anyhow::Result;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::io::Read;
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Parse cache keys: a new value re-parses every file once.
const JS: &str = "js.v1";
const PYTHON: &str = "python.v1";
/// The analyzers' per-file parsing limit.
const MAX_SOURCE: i64 = 1024 * 1024;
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
    /// New parse results to cache: (path, analyzer, digest, data).
    pub parsed: Vec<(Vec<u8>, &'static str, String, Vec<u8>)>,
    /// The analyzers' budget limits reached, if any.
    pub notes: Vec<Note>,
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

/// Extracts the import edges of the stored files (`rows`: path, status,
/// digest, size, in path order), reading through `parents`.
pub fn extract(
    store: &Store,
    parents: &mut Parents<'_>,
    rows: &[super::store::StoredFile],
) -> Result<Extraction> {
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
    let mut parsed = Vec::new();
    let mut analyzed: Vec<Vec<u8>> = Vec::new();

    // JavaScript and TypeScript (with their JSON configurations).
    let cache = store.parsed(JS)?;
    let mut js = crate::js_index::Analyzer::for_architecture(deadline, FILE_TIME);
    for (path, _, digest, size) in rows.iter().filter(|r| crate::js_index::supported(&r.0)) {
        analyzed.push(path.clone());
        let kind = files[path];
        if kind != "regular" || *size > MAX_SOURCE {
            let _ = js.observe_cached(path, kind, digest.as_bytes(), None, None, None);
            continue;
        }
        let retained = cache
            .get(path)
            .filter(|(cached, _)| cached == digest)
            .and_then(|(_, data)| serde_json::from_slice::<crate::js_index::Parsed>(data).ok())
            .map(Arc::new);
        if retained.is_some() {
            let _ = js.observe_cached(
                path,
                kind,
                digest.as_bytes(),
                None,
                retained,
                Some(*size as usize),
            );
            continue;
        }
        let Some(content) = read(parents, path, MAX_SOURCE) else {
            continue;
        };
        let read_digest = digest_of(&content);
        if let Ok(Some(durable)) = js.observe_cached(
            path,
            kind,
            read_digest.as_bytes(),
            Some(&content),
            None,
            Some(content.len()),
        ) {
            // Cached only under the digest of the bytes parsed.
            if read_digest == *digest {
                parsed.push((
                    path.clone(),
                    JS,
                    digest.clone(),
                    serde_json::to_vec(&*durable)?,
                ));
            }
        }
    }
    let (analysis, unresolved) = js.finish_collecting(PROJECT, &files, &membership);
    let mut collect = Collect::default();
    collect.add_analysis(&analysis, &unresolved, &by_id, |kind| CODE.contains(&kind));
    let mut notes = budget_notes(&analysis);

    // Python (with pyproject.toml for package roots).
    let cache = store.parsed(PYTHON)?;
    let mut python = crate::python_index::Analyzer::for_architecture(deadline, FILE_TIME);
    for (path, _, digest, size) in rows.iter().filter(|r| crate::python_index::supported(&r.0)) {
        analyzed.push(path.clone());
        let kind = files[path];
        if kind != "regular" || *size > MAX_SOURCE {
            continue;
        }
        let retained = cache
            .get(path)
            .filter(|(cached, _)| cached == digest)
            .and_then(|(_, data)| serde_json::from_slice::<crate::python_index::Parsed>(data).ok());
        if retained.is_some() {
            let _ = python.observe(path, kind, None, retained, Some(*size as usize));
            continue;
        }
        let Some(content) = read(parents, path, MAX_SOURCE) else {
            continue;
        };
        if let Ok(Some(durable)) =
            python.observe(path, kind, Some(&content), None, Some(content.len()))
        {
            if digest_of(&content) == *digest {
                parsed.push((
                    path.clone(),
                    PYTHON,
                    digest.clone(),
                    serde_json::to_vec(&durable)?,
                ));
            }
        }
    }
    let (analysis, unresolved) = python.finish_collecting(PROJECT, &files, &membership);
    collect.add_analysis(&analysis, &unresolved, &by_id, |kind| kind == "import");
    notes.extend(budget_notes(&analysis));

    let mut edges: BTreeMap<Vec<u8>, Vec<Edge>> =
        analyzed.into_iter().map(|p| (p, Vec::new())).collect();
    for (source, targets) in collect.by_source {
        let mut list: Vec<Edge> = targets.into_values().collect();
        sort(&mut list);
        edges.insert(source, list);
    }
    notes.sort_by(|a, b| (&a.code, &a.message).cmp(&(&b.code, &b.message)));
    notes.dedup();
    Ok(Extraction {
        edges,
        parsed,
        notes,
    })
}

/// An analyzer's budget limits reached, as notes (`analysis_budget`).
fn budget_notes(analysis: &crate::js_index::Analysis) -> Vec<Note> {
    analysis
        .diagnostics
        .iter()
        .filter(|d| d.code.ends_with("_budget"))
        .map(|d| Note {
            code: "analysis_budget".into(),
            message: format!("{} ({} files): {}", d.code, d.count, d.message),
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
        let extraction = extract(&store, &mut parents, &rows).unwrap();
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
}
