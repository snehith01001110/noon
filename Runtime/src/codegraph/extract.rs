//! LM3b: import edges of JavaScript/TypeScript and Python files, from the
//! analyzers the map's import adapters use (`js_index`, `python_index`),
//! resolved to repository files. An import that doesn't resolve is kept with
//! its specifier and the resolver's reason (a Python file in a `setup.py` or
//! `setup.cfg` scope keeps every import so). Only code imports count (the
//! map's `webimports::CODE` kinds); stylesheets and assets don't.
//!
//! LM3c: Go, Rust and Swift too, from the project graph's analyzers
//! (`go_index`, `rust_index`, `swift_index`).
//! - Go: a literal import of a local package is an edge to each of that
//!   package's source files.
//! - Rust: a file module, and a `crate`/`self`/`super` use of a module.
//! - Swift: an explicit type reference resolved to the one file declaring it.
//!   Swift has no file imports, so these are what makes one Swift file use
//!   another; they are stored as `imports`, with resolver
//!   `swift_unique_explicit_type`.
//!
//! These three report no unresolved imports yet (only their counts, on the
//! analyzers' observations).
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
pub(super) const MAX_SOURCE: i64 = 1024 * 1024;
/// A parse batch: this many files or bytes, whichever comes first.
const PARSE_BATCH: usize = 256;
const PARSE_BYTES: usize = 16 * 1024 * 1024;
/// Generous: the analyzers' time budgets only matter under extreme load.
pub(super) const DEADLINE: Duration = Duration::from_secs(120);
pub(super) const FILE_TIME: Duration = Duration::from_secs(5);
/// The identity namespace of the analyzers' file ids.
pub(super) const PROJECT: &str = "codegraph";

/// One build's extraction.
pub struct Extraction {
    /// Every analyzed file's outgoing edges (empty when it has none), in the
    /// store's order.
    pub edges: BTreeMap<Vec<u8>, Vec<Edge>>,
    /// The analyzers' budget limits reached on the project's code, if any.
    pub notes: Vec<Note>,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Debug)]
pub(super) enum Language {
    Web,
    Python,
    Go,
    Rust,
    Swift,
}

const LANGUAGES: [Language; 5] = [
    Language::Web,
    Language::Python,
    Language::Go,
    Language::Rust,
    Language::Swift,
];

impl Language {
    fn supported(self, path: &[u8]) -> bool {
        match self {
            Language::Web => crate::js_index::supported(path),
            Language::Python => crate::python_index::supported(path),
            Language::Go => crate::go_index::supported(path),
            Language::Rust => crate::rust_index::supported(path),
            Language::Swift => crate::swift_index::supported(path),
        }
    }

    /// The parse cache key of this build of the runtime.
    pub(super) fn key(self) -> String {
        let name = match self {
            Language::Web => "js",
            Language::Python => "python",
            Language::Go => "go",
            Language::Rust => "rust",
            Language::Swift => "swift",
        };
        format!("{name}.v1:{}", crate::architecture::worker::build_id())
    }
}

/// The cache keys this runtime uses; the rest are pruned.
pub fn cache_keys() -> Vec<String> {
    LANGUAGES.iter().map(|l| l.key()).collect()
}

/// LM3c: the analyzers that take one file at a time and resolve at the end, as
/// the code graph drives them (all but the web one, which keeps its own path).
pub(super) trait Resolving: Sized {
    const LANGUAGE: Language;
    type Parsed: serde::Serialize + serde::de::DeserializeOwned;
    fn start(deadline: Instant) -> Self;
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>>;
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>);
    /// The edge kinds that are a file using another.
    fn counts(kind: &str) -> bool;
    /// LM5c: a parse as another file's resolution reads it, without what would
    /// make edges of its own (the parse itself for Python, whose context files
    /// are few).
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed
    }
    /// LM5c review: a file's parse in its context form, cacheable or not (the
    /// analyzer's own `observe` keeps only cacheable ones).
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        Self::start(Instant::now() + DEADLINE)
            .observe(path, "regular", Some(content), None, Some(content.len()))
            .ok()
            .flatten()
            .map(Self::context)
    }
}

impl Resolving for crate::python_index::Analyzer {
    const LANGUAGE: Language = Language::Python;
    type Parsed = crate::python_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS3: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::python_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        self.finish_collecting(PROJECT, files, membership)
    }
    fn counts(kind: &str) -> bool {
        kind == "import"
    }
}

impl Resolving for crate::go_index::Analyzer {
    const LANGUAGE: Language = Language::Go;
    type Parsed = crate::go_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS5: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::go_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "go_import"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        crate::go_index::parse_any(path, content, Instant::now() + DEADLINE, FILE_TIME)
            .map(Self::context)
    }
}

impl Resolving for crate::rust_loose::Analyzer {
    const LANGUAGE: Language = Language::Rust;
    type Parsed = crate::rust_loose::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS2: the strict analyzer (exact) and the loose one (likely).
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::rust_loose::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "rust_module" || kind == "rust_use"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        crate::rust_loose::parse_both(path, content, Instant::now() + DEADLINE, FILE_TIME)
            .map(Self::context)
    }
}

impl Resolving for crate::swift_index::Analyzer {
    const LANGUAGE: Language = Language::Swift;
    type Parsed = crate::swift_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS1: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::swift_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "swift_type_reference"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
}

#[cfg(test)]
thread_local! {
    /// A test makes this language's analyzer panic.
    pub(super) static PANICKING: std::cell::Cell<Option<Language>> = const { std::cell::Cell::new(None) };
}

/// A test's panic for `language`, where an analyzer would panic.
pub(super) fn test_panic(language: Language) {
    #[cfg(test)]
    if PANICKING.with(|p| p.get()) == Some(language) {
        panic!("a test's panic in {language:?}");
    }
    let _ = language;
}

/// LM3c review: a panic in one language's analyzer costs only its edges.
pub(super) fn panic_note(language: Language) -> Note {
    Note {
        code: "analysis_panicked".into(),
        message: format!("The {language:?} analysis stopped unexpectedly; its edges are missing."),
    }
}

/// Parses `path` with a fresh analyzer of `A`: its result, serialized.
fn parse_with<A: Resolving>(path: &[u8], content: &[u8]) -> Result<Option<Vec<u8>>> {
    let mut analyzer = A::start(Instant::now() + DEADLINE);
    analyzer
        .observe(path, "regular", Some(content), None, Some(content.len()))?
        .map(|p| serde_json::to_vec(&p))
        .transpose()
        .map_err(Into::into)
}

type ParseCache = HashMap<Vec<u8>, (String, Vec<u8>)>;

/// Phase 2 for one analyzer of `A`: every supported row observed from the
/// cache, or read again when its result wasn't cacheable, then resolved.
#[allow(clippy::too_many_arguments)]
fn resolve_with<A: Resolving>(
    rows: &[super::store::StoredFile],
    parents: &mut Parents<'_>,
    cache: &ParseCache,
    supported: impl Fn(&[u8]) -> bool,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
    by_id: &HashMap<String, Vec<u8>>,
    analyzed: &mut Vec<Vec<u8>>,
    collect: &mut Collect,
    notes: &mut Vec<Note>,
) {
    let deadline = Instant::now() + DEADLINE;
    let mut analyzer = A::start(deadline);
    test_panic(A::LANGUAGE);
    for (path, status, digest, size) in rows.iter().filter(|r| supported(&r.0)) {
        analyzed.push(path.clone());
        let kind = kind(*status, digest);
        let retained = cache
            .get(path)
            .filter(|(cached, _)| cached == digest)
            .and_then(|(_, data)| serde_json::from_slice::<A::Parsed>(data).ok());
        let length = (kind == "regular" && *size <= MAX_SOURCE).then_some(*size as usize);
        match (retained, length) {
            (Some(retained), Some(length)) => {
                let _ = analyzer.observe(path, kind, None, Some(retained), Some(length));
            }
            (None, Some(_)) => {
                let content = read(parents, path, MAX_SOURCE);
                let length = content.as_ref().map(Vec::len);
                let _ = analyzer.observe(path, kind, content.as_deref(), None, length);
            }
            (_, None) => {
                let _ = analyzer.observe(path, kind, None, None, None);
            }
        }
    }
    let (analysis, unresolved) = analyzer.resolve(files, membership);
    collect.add_analysis(
        &analysis,
        &unresolved,
        &|id| by_id.get(id).cloned(),
        A::counts,
    );
    notes.extend(budget_notes(&analysis));
}

/// A listed regular file's bytes, read without following links, up to `limit`.
pub(super) fn read(parents: &mut Parents<'_>, path: &[u8], limit: i64) -> Option<Vec<u8>> {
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

pub(super) fn digest_of(bytes: &[u8]) -> String {
    format!("sha256:{:x}", Sha256::digest(bytes))
}

/// The analyzers' kind of a stored file.
pub(super) fn kind(status: FileStatus, digest: &str) -> &'static str {
    match (status, digest) {
        (FileStatus::Skipped, "link") => "symlink",
        (FileStatus::Skipped, _) => "other",
        _ => "regular",
    }
}

/// The store's order of a file's edges (kind, target with unresolved first,
/// specifier), so extracted and stored edges compare equal.
pub(super) fn sort(edges: &mut [Edge]) {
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
pub(super) struct Collect {
    pub(super) by_source: BTreeMap<Vec<u8>, BTreeMap<Target, Edge>>,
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
        self.add_with(source, target, resolver, reason, line, false);
    }

    /// MS1: a `likely` site; a file pair is `exact` once any of its sites is.
    fn add_with(
        &mut self,
        source: &[u8],
        target: Target,
        resolver: &str,
        reason: Option<&str>,
        line: usize,
        likely: bool,
    ) {
        let line = u32::try_from(line).ok();
        let confidence = if likely {
            Confidence::Likely
        } else {
            Confidence::Exact
        };
        let edges = self.by_source.entry(source.to_vec()).or_default();
        match edges.get_mut(&target) {
            Some(edge) => {
                edge.count = edge.count.saturating_add(1);
                // The earliest site of the pair's own confidence (MS1 review).
                if edge.confidence == confidence {
                    edge.line = edge.line.min(line).or(line);
                }
                if !likely && edge.confidence == Confidence::Likely {
                    // The exact site names the pair (MS1 review).
                    edge.confidence = Confidence::Exact;
                    edge.resolver = resolver.to_owned();
                    edge.reason = reason.map(str::to_owned);
                    edge.line = line;
                }
            }
            None => {
                edges.insert(
                    target.clone(),
                    Edge {
                        target,
                        kind: EdgeKind::Imports,
                        count: 1,
                        confidence,
                        resolver: resolver.to_owned(),
                        reason: reason.map(str::to_owned),
                        line,
                    },
                );
            }
        }
    }

    /// Adds an analysis's edges: `path_of` finds a file id's path (None for a
    /// file to leave out), `code` the edge kinds that count.
    pub(super) fn add_analysis(
        &mut self,
        analysis: &crate::js_index::Analysis,
        unresolved: &[crate::js_index::Unresolved],
        path_of: &dyn Fn(&str) -> Option<Vec<u8>>,
        code: impl Fn(&str) -> bool,
    ) {
        for edge in analysis.edges.iter().filter(|e| code(e.kind)) {
            for item in analysis.evidence.get(&edge.id).into_iter().flatten() {
                let (Some(source), Some(target)) =
                    (path_of(&item.source_file_id), path_of(&item.target_file_id))
                else {
                    continue;
                };
                self.add_with(
                    &source,
                    Target::Path(target),
                    &item.resolver_kind,
                    None,
                    item.source_location.line,
                    item.confidence.as_deref() == Some("likely"),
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
    atlas_syntax::filetypes::FileType::of(path).is_some_and(|t| t.indexed())
        && !inventory::is_bundled(path)
}

/// Parses `path` with a fresh analyzer of `language`: the result to cache, if
/// it is cacheable and the bytes are those the base hashed.
fn parse(language: Language, path: &[u8], content: &[u8], digest: &str) -> Result<Option<Vec<u8>>> {
    test_panic(language);
    let read_digest = digest_of(content);
    let deadline = Instant::now() + DEADLINE;
    let durable = match language {
        Language::Web => crate::js_index::Analyzer::for_codegraph(deadline, FILE_TIME)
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
        Language::Python => parse_with::<crate::python_index::Analyzer>(path, content)?,
        Language::Go => parse_with::<crate::go_index::Analyzer>(path, content)?,
        Language::Rust => parse_with::<crate::rust_loose::Analyzer>(path, content)?,
        Language::Swift => parse_with::<crate::swift_index::Analyzer>(path, content)?,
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
    between: &mut dyn FnMut(&mut Store) -> Step,
) -> Result<Option<Extraction>> {
    let keys: HashMap<Language, String> = LANGUAGES.iter().map(|l| (*l, l.key())).collect();
    let mut caches: HashMap<Language, ParseCache> = HashMap::new();
    for language in LANGUAGES {
        caches.insert(language, store.parsed(&keys[&language])?);
    }
    let readable = |status: FileStatus, digest: &str, size: i64| {
        kind(status, digest) == "regular" && size <= MAX_SOURCE
    };

    // Languages whose analyzer panicked: their edges are missing (said in a note).
    let mut panicked: std::collections::BTreeSet<Language> = Default::default();

    // 1. Parse what isn't cached, in committed batches.
    let mut todo: Vec<(&[u8], Language, &str)> = Vec::new();
    for (path, status, digest, size) in rows {
        if !readable(*status, digest, *size) {
            continue;
        }
        for language in LANGUAGES {
            if language.supported(path)
                && caches[&language]
                    .get(path.as_slice())
                    .is_none_or(|(cached, _)| cached != digest)
            {
                todo.push((path, language, digest));
            }
        }
    }
    let mut next = 0;
    while next < todo.len() {
        if let Step::Stop = between(store) {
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
            let attempt = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                parse(language, path, &content, digest)
            }));
            match attempt {
                Ok(result) => {
                    if let Some(data) = result? {
                        parsed.push((path, language, digest, data));
                    }
                }
                Err(_) => {
                    panicked.insert(language);
                }
            }
        }
        let mut batch = store.base_batch()?;
        for (path, language, digest, data) in &parsed {
            batch.put_parsed(path, &keys[language], digest, data)?;
        }
        batch.commit()?;
        for (path, language, digest, data) in parsed {
            if let Some(cache) = caches.get_mut(&language) {
                cache.insert(path.to_vec(), (digest.to_owned(), data));
            }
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

    let mut notes = Vec::new();
    let web_step = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        test_panic(Language::Web);
        let mut web = crate::js_index::Analyzer::for_codegraph(deadline, FILE_TIME);
        let context = super::live::web_configuration_context(rows, |row| {
            let (path, status, digest, size) = row;
            if !readable(*status, digest, *size) {
                return Ok(None);
            }
            let retained = caches[&Language::Web]
                .get(path)
                .filter(|(cached, _)| cached == digest)
                .and_then(|(_, data)| serde_json::from_slice::<crate::js_index::Parsed>(data).ok());
            if let Some(parsed) = retained {
                return Ok(parsed.config);
            }
            let content = read(parents, path, MAX_SOURCE);
            let mut analyzer = crate::js_index::Analyzer::for_codegraph(deadline, FILE_TIME);
            Ok(content
                .as_ref()
                .and_then(|content| {
                    analyzer
                        .observe_cached(
                            path,
                            kind(*status, digest),
                            digest.as_bytes(),
                            Some(content),
                            None,
                            Some(content.len()),
                        )
                        .ok()
                        .flatten()
                })
                .and_then(|p| p.config.clone()))
        })
        .expect("base configuration reads return no errors");
        for (path, status, digest, size) in super::live::web_scan_order(rows, &context) {
            analyzed.push(path.clone());
            let kind = kind(*status, digest);
            let retained = caches[&Language::Web]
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
        web.finish_collecting(PROJECT, &files, &membership)
    }));
    match web_step {
        Ok((analysis, unresolved)) => {
            collect.add_analysis(
                &analysis,
                &unresolved,
                &|id| by_id.get(id).cloned(),
                |kind| CODE.contains(&kind),
            );
            notes.extend(budget_notes(&analysis));
        }
        Err(_) => {
            panicked.insert(Language::Web);
        }
    }

    if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        resolve_with::<crate::python_index::Analyzer>(
            rows,
            parents,
            &caches[&Language::Python],
            crate::python_index::supported,
            &files,
            &membership,
            &by_id,
            &mut analyzed,
            &mut collect,
            &mut notes,
        )
    }))
    .is_err()
    {
        panicked.insert(Language::Python);
    }
    // LM3c: Go, Rust and Swift.
    if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        resolve_with::<crate::go_index::Analyzer>(
            rows,
            parents,
            &caches[&Language::Go],
            crate::go_index::supported,
            &files,
            &membership,
            &by_id,
            &mut analyzed,
            &mut collect,
            &mut notes,
        )
    }))
    .is_err()
    {
        panicked.insert(Language::Go);
    }
    if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        resolve_with::<crate::rust_loose::Analyzer>(
            rows,
            parents,
            &caches[&Language::Rust],
            crate::rust_index::supported,
            &files,
            &membership,
            &by_id,
            &mut analyzed,
            &mut collect,
            &mut notes,
        )
    }))
    .is_err()
    {
        panicked.insert(Language::Rust);
    }
    if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        resolve_with::<crate::swift_index::Analyzer>(
            rows,
            parents,
            &caches[&Language::Swift],
            crate::swift_index::supported,
            &files,
            &membership,
            &by_id,
            &mut analyzed,
            &mut collect,
            &mut notes,
        )
    }))
    .is_err()
    {
        panicked.insert(Language::Swift);
    }

    let mut edges: BTreeMap<Vec<u8>, Vec<Edge>> = analyzed
        .into_iter()
        .map(|path| (path, Vec::new()))
        .collect();
    for (source, targets) in collect.by_source {
        let mut list: Vec<Edge> = targets.into_values().collect();
        sort(&mut list);
        edges.insert(source, list);
    }
    notes.extend(panicked.into_iter().map(panic_note));
    notes.sort_by(|a, b| (&a.code, &a.message).cmp(&(&b.code, &b.message)));
    notes.dedup();
    Ok(Some(Extraction { edges, notes }))
}

/// The analyzer's budget limits reached on the project's own code, as notes
/// (`analysis_budget`). A limit reached without a file (more than 512 Python
/// configuration folders, say: its total exceeds what files record) counts
/// too, as in the map's `note_import_limits`; past the analyzer's per-file
/// record (4,096 paths), its totals count, whatever the files.
pub(super) fn budget_notes(analysis: &crate::js_index::Analysis) -> Vec<Note> {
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

    /// The extraction of `files` written to a fresh repository and base.
    fn extracted(files: &[(&str, &str)]) -> Extraction {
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
        let mut sorted: Vec<_> = files.to_vec();
        sorted.sort();
        for (path, content) in sorted {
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
        extract(&mut store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
        .unwrap()
        .unwrap()
    }

    #[test]
    fn web_configuration_survives_source_scan_budget_exhaustion() {
        // The sources consume 32 MiB before tsconfig in lexical order. Cached
        // parses still consume that budget: configs must be observed first.
        let padding = format!("/*{}*/", " ".repeat(1024 * 1024 - 4));
        let mut owned = vec![
            ("a.ts".to_owned(), "import './b';".to_owned()),
            ("b.ts".to_owned(), "export const b = 1;".to_owned()),
            (
                "tsconfig.json".to_owned(),
                r#"{"extends":"./zconfig/base.json"}"#.to_owned(),
            ),
            (
                "zconfig/base.json".to_owned(),
                r#"{"compilerOptions":{"moduleResolution":"bundler"}}"#.to_owned(),
            ),
        ];
        for n in 0..32 {
            owned.push((format!("m{n:02}.ts"), padding.clone()));
        }
        let files: Vec<_> = owned
            .iter()
            .map(|(p, s)| (p.as_str(), s.as_str()))
            .collect();
        let result = extracted(&files);
        assert!(resolved(&result, "a.ts")
            .iter()
            .any(|(p, r, _)| p == "b.ts" && r == "typescript_source_resolution"));
        assert!(
            result
                .notes
                .iter()
                .any(|n| n.message.contains("javascript_scan_budget")),
            "the budget must still be enforced"
        );
    }

    #[test]
    fn data_json_cannot_crowd_web_sources_out_of_scan_budget() {
        let data = format!("{{\"padding\":\"{}\"}}", " ".repeat(1024 * 1024 - 14));
        let mut owned = vec![
            ("src/a.ts".to_owned(), "import './b';".to_owned()),
            ("src/b.ts".to_owned(), "export const b = 1;".to_owned()),
            (
                "tsconfig.json".to_owned(),
                r#"{"extends":"./shared/base.json"}"#.to_owned(),
            ),
            (
                "shared/base.json".to_owned(),
                r#"{"compilerOptions":{"moduleResolution":"bundler"}}"#.to_owned(),
            ),
        ];
        for n in 0..33 {
            owned.push((format!("000-locales/{n:02}.json"), data.clone()));
        }
        let files: Vec<_> = owned
            .iter()
            .map(|(p, s)| (p.as_str(), s.as_str()))
            .collect();
        let result = extracted(&files);
        assert!(resolved(&result, "src/a.ts")
            .iter()
            .any(|(p, r, _)| p == "src/b.ts" && r == "typescript_source_resolution"));
    }

    fn resolved(extraction: &Extraction, source: &str) -> Vec<(String, String, u32)> {
        extraction
            .edges
            .get(source.as_bytes())
            .into_iter()
            .flatten()
            .filter_map(|e| match &e.target {
                Target::Path(path) => Some((
                    String::from_utf8_lossy(path).into_owned(),
                    e.resolver.clone(),
                    e.count,
                )),
                Target::Unresolved(_) => None,
            })
            .collect()
    }

    #[test]
    fn go_rust_and_swift_files_use_each_other() {
        let files: &[(&str, &str)] = &[
            // Go: a literal import of a local package reaches each of its files.
            ("go/go.mod", "module example.com/app\n\ngo 1.22\n"),
            ("go/main.go", "package main\n\nimport \"example.com/app/util\"\n\nfunc main() { util.Do() }\n"),
            ("go/util/util.go", "package util\n\nfunc Do() {}\n"),
            ("go/util/more.go", "package util\n\nfunc More() {}\n"),
            // Rust: a file module and a use of it.
            ("rs/Cargo.toml", "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"),
            ("rs/src/main.rs", "mod util;\nuse crate::util::helper;\n\nfn main() { helper(); }\n"),
            ("rs/src/util.rs", "pub fn helper() {}\n"),
            // Swift: an explicit type annotation resolved to the file declaring it.
            ("sw/Package.swift", "// swift-tools-version:5.9\nimport PackageDescription\n\nlet package = Package(name: \"App\", targets: [.executableTarget(name: \"App\")])\n"),
            ("sw/Sources/App/Model.swift", "struct Model {}\n"),
            ("sw/Sources/App/main.swift", "let model: Model = Model()\n"),
        ];
        let extraction = extracted(files);
        let go: Vec<String> = resolved(&extraction, "go/main.go")
            .into_iter()
            .map(|e| e.0)
            .collect();
        assert_eq!(
            go,
            ["go/util/more.go", "go/util/util.go"],
            "{:?}",
            extraction.notes
        );
        assert_eq!(
            resolved(&extraction, "rs/src/main.rs")
                .into_iter()
                .map(|e| e.0)
                .collect::<Vec<_>>(),
            ["rs/src/util.rs"]
        );
        let swift = resolved(&extraction, "sw/Sources/App/main.swift");
        assert_eq!(
            swift.iter().map(|e| e.0.as_str()).collect::<Vec<_>>(),
            ["sw/Sources/App/Model.swift"]
        );
        assert_eq!(swift[0].1, "swift_unique_explicit_type");
        // Every analyzed file is listed, edges or none; the targets have none of their own.
        for quiet in [
            "go/util/util.go",
            "rs/src/util.rs",
            "sw/Sources/App/Model.swift",
        ] {
            assert_eq!(
                extraction.edges.get(quiet.as_bytes()).map(Vec::len),
                Some(0),
                "{quiet}"
            );
        }
        assert!(extraction.notes.is_empty(), "{:?}", extraction.notes);
        // Deterministic: the same files in a fresh base give the same edges.
        let again = extracted(files);
        assert_eq!(
            format!("{:?}", again.edges),
            format!("{:?}", extraction.edges)
        );
    }

    #[test]
    fn go_keeps_every_pair_of_a_dense_module() {
        // 60 packages of 10 files, each importing 8 others: 48,000 file pairs,
        // past the project graph's evidence budget (about 38,000; LM3c review).
        let mut owned: Vec<(String, String)> = vec![(
            "go.mod".into(),
            "module example.com/app\n\ngo 1.22\n".into(),
        )];
        for p in 0..60 {
            for f in 0..10 {
                let imports: String = (1..=8)
                    .map(|k| format!("\t\"example.com/app/p{:02}\"\n", (p + k) % 60))
                    .collect();
                owned.push((
                    format!("p{p:02}/f{f}.go"),
                    format!("package p{p:02}\n\nimport (\n{imports})\n"),
                ));
            }
        }
        let files: Vec<(&str, &str)> = owned
            .iter()
            .map(|(a, b)| (a.as_str(), b.as_str()))
            .collect();
        let extraction = extracted(&files);
        let pairs: usize = extraction
            .edges
            .values()
            .map(|edges| {
                edges
                    .iter()
                    .filter(|e| matches!(e.target, Target::Path(_)))
                    .count()
            })
            .sum();
        assert_eq!(pairs, 48_000);
        assert!(extraction.notes.is_empty(), "{:?}", extraction.notes);
    }

    /// LM3c review: the peak memory of an extraction at Go's pair budget, from a
    /// module of exactly `PAIR_BUDGET` pairs (`cargo test --release pair_memory
    /// -- --ignored --nocapture`).
    #[test]
    #[ignore]
    fn pair_memory() {
        let budget = crate::go_index::PAIR_BUDGET;
        // 500 packages of 20 files, each file importing the next `imports` packages.
        let imports = budget / (500 * 20 * 20);
        let mut owned: Vec<(String, String)> = vec![(
            "go.mod".into(),
            "module example.com/app\n\ngo 1.22\n".into(),
        )];
        for p in 0..500 {
            for f in 0..20 {
                let list: String = (1..=imports)
                    .map(|k| format!("\t\"example.com/app/p{:03}\"\n", (p + k) % 500))
                    .collect();
                owned.push((
                    format!("p{p:03}/f{f:02}.go"),
                    format!("package p{p:03}\n\nimport (\n{list})\n"),
                ));
            }
        }
        let files: Vec<(&str, &str)> = owned
            .iter()
            .map(|(a, b)| (a.as_str(), b.as_str()))
            .collect();
        let before = peak();
        let extraction = extracted(&files);
        let pairs: usize = extraction.edges.values().map(|edges| edges.len()).sum();
        println!(
            "pairs {pairs} peak resident {} MiB (before {} MiB)",
            peak() >> 20,
            before >> 20
        );
        assert_eq!(pairs, 500 * 20 * imports * 20);
    }

    fn peak() -> u64 {
        let mut usage = unsafe { std::mem::zeroed::<libc::rusage>() };
        unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) };
        usage.ru_maxrss as u64
    }

    #[test]
    fn a_panicking_analyzer_costs_only_its_language() {
        let files: &[(&str, &str)] = &[
            ("go/go.mod", "module example.com/app\n\ngo 1.22\n"),
            (
                "go/main.go",
                "package main\n\nimport \"example.com/app/util\"\n\nfunc main() { util.Do() }\n",
            ),
            ("go/util/util.go", "package util\n\nfunc Do() {}\n"),
            (
                "rs/Cargo.toml",
                "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n",
            ),
            ("rs/src/main.rs", "mod util;\n\nfn main() {}\n"),
            ("rs/src/util.rs", "pub fn helper() {}\n"),
        ];
        PANICKING.with(|p| p.set(Some(Language::Go)));
        let extraction = extracted(files);
        PANICKING.with(|p| p.set(None));
        assert!(
            resolved(&extraction, "go/main.go").is_empty(),
            "Go's edges are missing"
        );
        assert_eq!(
            resolved(&extraction, "rs/src/main.rs").len(),
            1,
            "Rust's are not"
        );
        assert_eq!(
            extraction
                .notes
                .iter()
                .map(|n| n.code.as_str())
                .collect::<Vec<_>>(),
            ["analysis_panicked"]
        );
        assert!(extraction.notes[0].message.contains("Go"));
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
        let extraction = extract(&mut store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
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
        let mut stop_second = |_: &mut Store| {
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
        let mut count = |_: &mut Store| {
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
        let extraction = extract(&mut store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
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
        let extraction = extract(&mut store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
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
        let extraction = extract(&mut store, &mut parents, &rows, &mut |_: &mut Store| {
            Step::Continue
        })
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
