//! Versioned, byte-safe inventory graph with bounded syntax-backed dependencies.
use crate::{code_map, go_index, js_index, protocol, python_index, rust_index, swift_index};

pub(crate) fn analysis_settings() -> String {
    format!(
        "{};{};{};{};{}",
        js_index::SETTINGS,
        swift_index::SETTINGS,
        python_index::SETTINGS,
        go_index::SETTINGS,
        rust_index::SETTINGS
    )
}
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    ffi::CString,
    fs::{File, OpenOptions},
    io::Read,
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawFd, FromRawFd},
    },
    path::Path,
    time::Instant,
};

pub(crate) const OVERVIEW_BYTES: usize = 1024 * 1024;
const PAGE_BYTES: usize = 256 * 1024;
const MAX_AREAS: usize = 4_000;
const FILE_BYTES: usize = 16 * 1024 * 1024;
const SCAN_BYTES: usize = 64 * 1024 * 1024;
const CURSOR_BYTES: usize = 16 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OverviewRequest {
    id: String,
    schema_version: Option<u32>,
    coverage_version: Option<u32>,
    #[serde(default)]
    refresh: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FilesRequest {
    id: String,
    revision: String,
    area_id: String,
    cursor: Option<String>,
    limit: Option<usize>,
    schema_version: Option<u32>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EvidenceRequest {
    id: String,
    revision: String,
    edge_id: String,
    cursor: Option<String>,
    limit: Option<usize>,
    schema_version: Option<u32>,
}
pub enum Request {
    Overview(OverviewRequest),
    Files(FilesRequest),
    Evidence(EvidenceRequest),
}
impl Request {
    pub fn parse(method: &str, params: Value) -> Result<Self> {
        Ok(match method {
            "project.graph" => Self::Overview(serde_json::from_value(params)?),
            "project.graph.files" => Self::Files(serde_json::from_value(params)?),
            "project.graph.evidence" => Self::Evidence(serde_json::from_value(params)?),
            _ => bail!("Unknown graph method"),
        })
    }
    pub fn schema_version(&self) -> Result<u32> {
        let version = match self {
            Self::Overview(p) => p.schema_version,
            Self::Files(p) => p.schema_version,
            Self::Evidence(p) => p.schema_version,
        }
        .unwrap_or(1);
        if !matches!(version, 1 | 2) {
            bail!("Unsupported graph schema version {version}");
        }
        Ok(version)
    }
    pub fn refresh(&self) -> bool {
        matches!(self, Self::Overview(p) if p.refresh)
    }
    pub fn coverage_version(&self) -> Option<u32> {
        match self {
            Self::Overview(p) => p.coverage_version,
            _ => None,
        }
    }
    pub fn revision(&self) -> Option<&str> {
        match self {
            Self::Overview(_) => None,
            Self::Files(p) => Some(&p.revision),
            Self::Evidence(p) => Some(&p.revision),
        }
    }
    pub fn validate(&self) -> Result<()> {
        self.schema_version()?;
        if let Some(version) = self.coverage_version() {
            if version != crate::graph_coverage::VERSION || self.schema_version()? != 2 {
                bail!("Unsupported graph coverage version/schema combination");
            }
        }
        match self {
            Self::Files(p) => {
                page_limit(p.limit)?;
                validate_cursor_size(p.cursor.as_deref())?;
            }
            Self::Evidence(p) => {
                page_limit(p.limit)?;
                validate_cursor_size(p.cursor.as_deref())?;
            }
            Self::Overview(_) => {}
        }
        Ok(())
    }
    pub fn project_id(&self) -> &str {
        match self {
            Self::Overview(p) => &p.id,
            Self::Files(p) => &p.id,
            Self::Evidence(p) => &p.id,
        }
    }
}

#[derive(Serialize)]
struct Area {
    id: String,
    name: String,
    kind: &'static str,
    file_count: usize,
    parent_path: Option<String>,
    origin: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    declared_role: Option<crate::graph_config::RoleDeclaration>,
}
#[derive(Serialize, Deserialize, Clone)]
struct GraphFile {
    id: String,
    path: String,
    kind: String,
}
#[derive(Serialize)]
pub(crate) struct Diagnostic {
    pub code: String,
    pub count: usize,
    pub message: String,
}
#[derive(Serialize, Deserialize)]
pub(crate) struct Inventory {
    pub overview: Value,
    pub revision: String,
    files: BTreeMap<String, Vec<GraphFile>>,
    evidence: BTreeMap<String, Vec<js_index::Evidence>>,
}

pub(crate) fn identity(kind: &str, project: &str, raw: &[u8]) -> String {
    format!("{kind}:{project}:{}", URL_SAFE_NO_PAD.encode(raw))
}
pub(crate) fn hash_field(hash: &mut Sha256, bytes: &[u8]) {
    hash.update((bytes.len() as u64).to_be_bytes());
    hash.update(bytes);
}
pub(crate) fn check_deadline(deadline: Instant) -> Result<()> {
    if Instant::now() >= deadline {
        bail!("Graph scan timed out; refresh to try again");
    }
    Ok(())
}
fn limit_error(message: &str) -> anyhow::Error {
    anyhow::anyhow!("Graph limit reached: {message}")
}
pub(crate) fn bounded(value: Value, limit: usize) -> Result<Value> {
    if serde_json::to_vec(&value)?.len() > limit {
        return Err(limit_error(
            "response byte budget exceeded; no graph content was dropped",
        ));
    }
    Ok(value)
}

pub(crate) fn page(request: Request, inventory: &Inventory) -> Result<Value> {
    request.validate()?;
    let version = request.schema_version()?;
    match request {
        Request::Overview(p) => {
            let mut value = inventory.overview.clone();
            if p.coverage_version.is_none() {
                if let Some(object) = value.as_object_mut() {
                    object.remove("scope_coverage");
                }
            }
            Ok(value)
        }
        Request::Files(p) => {
            require_revision(&p.revision, &inventory.revision)?;
            let files = inventory
                .files
                .get(&p.area_id)
                .context("Unknown graph area; refresh the graph")?;
            let start = offset(
                p.cursor.as_deref(),
                &p.id,
                &p.revision,
                "files",
                &p.area_id,
                files.len(),
            )?;
            let limit = page_limit(p.limit)?;
            let make_page = |end: usize| -> Result<Value> {
                Ok(
                    json!({"schema_version":version,"project_id":p.id,"revision":p.revision,"area_id":p.area_id,
                    "files":&files[start..end],"total_count":files.len(),
                    "next_cursor":next_cursor(&p.id,&p.revision,"files",&p.area_id,end,files.len())?}),
                )
            };
            let mut end = start;
            while end < files.len() && end - start < limit {
                let candidate = make_page(end + 1)?;
                if serde_json::to_vec(&candidate)?.len() > PAGE_BYTES {
                    if end == start {
                        return Err(limit_error("one file exceeds the page byte budget"));
                    }
                    break;
                }
                end += 1;
            }
            bounded(make_page(end)?, PAGE_BYTES)
        }
        Request::Evidence(p) => {
            require_revision(&p.revision, &inventory.revision)?;
            let items = inventory.evidence.get(&p.edge_id).context(
                "Unknown graph edge; dependency evidence is unavailable for this selection",
            )?;
            let start = offset(
                p.cursor.as_deref(),
                &p.id,
                &p.revision,
                "evidence",
                &p.edge_id,
                items.len(),
            )?;
            let limit = page_limit(p.limit)?;
            let make_page = |end: usize| -> Result<Value> {
                Ok(
                    json!({"schema_version":version,"project_id":p.id,"revision":p.revision,"edge_id":p.edge_id,
                    "evidence":&items[start..end],"total_count":items.len(),
                    "next_cursor":next_cursor(&p.id,&p.revision,"evidence",&p.edge_id,end,items.len())?}),
                )
            };
            let mut end = start;
            while end < items.len() && end - start < limit {
                if serde_json::to_vec(&make_page(end + 1)?)?.len() > PAGE_BYTES {
                    if end == start {
                        return Err(limit_error(
                            "one evidence item exceeds the page byte budget",
                        ));
                    }
                    break;
                }
                end += 1;
            }
            bounded(make_page(end)?, PAGE_BYTES)
        }
    }
}

#[cfg(test)]
fn scan_observation(
    project: &str,
    root: &Path,
    common: &Path,
    before_publish: impl FnOnce(),
) -> Result<Inventory> {
    scan_incremental(
        project,
        root,
        common,
        &BTreeMap::new(),
        ScanOptions {
            force: true,
            dirty: &Default::default(),
            deadline: Instant::now() + std::time::Duration::from_secs(15),
        },
        before_publish,
    )
    .map(|s| s.inventory)
}

pub(crate) struct ScanOptions<'a> {
    pub force: bool,
    pub dirty: &'a std::collections::BTreeSet<Vec<u8>>,
    pub deadline: Instant,
}
#[cfg(test)]
pub(crate) fn scan_incremental(
    project: &str,
    root: &Path,
    common: &Path,
    previous: &BTreeMap<String, CachedFile>,
    options: ScanOptions,
    before_publish: impl FnOnce(),
) -> Result<Scan> {
    scan_configured(
        project,
        root,
        common,
        previous,
        options,
        &crate::graph_config::Configuration::empty(),
        before_publish,
    )
}

pub(crate) fn scan_configured(
    project: &str,
    root: &Path,
    common: &Path,
    previous: &BTreeMap<String, CachedFile>,
    options: ScanOptions,
    configuration: &crate::graph_config::Configuration,
    before_publish: impl FnOnce(),
) -> Result<Scan> {
    let ScanOptions {
        force,
        dirty,
        deadline,
    } = options;
    check_deadline(deadline)?;
    let (git, paths) = code_map::inventory_until(root, common, deadline)?;
    let head = git.text(&["rev-parse", "HEAD"])?;
    let index = git.bytes(&["ls-files", "--stage", "-z"])?;
    let root_fd = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(&git.root)?;
    let mut cache = BTreeMap::new();
    let mut stats = ScanStats::default();
    let (definitions, membership) =
        crate::graph_config::discover(project, &paths, configuration, deadline)?;
    let mut groups = BTreeMap::<String, Vec<&[u8]>>::new();
    for id in definitions.keys() {
        groups.insert(id.clone(), vec![]);
    }
    for path in &paths {
        groups
            .entry(membership[path].clone())
            .or_default()
            .push(path);
    }
    if groups.len() > MAX_AREAS {
        return Err(limit_error("more than 4,000 areas"));
    }
    let mut hash = Sha256::new();
    hash_field(&mut hash, crate::graph_config::SETTINGS.as_bytes());
    hash_field(&mut hash, analysis_settings().as_bytes());
    hash_field(&mut hash, project.as_bytes());
    hash_field(&mut hash, &serde_json::to_vec(configuration)?);
    hash_field(&mut hash, head.as_bytes());
    hash_field(&mut hash, &index);
    let mut remaining = SCAN_BYTES;
    let mut files = BTreeMap::new();
    let mut areas = Vec::new();
    let mut analyzer = js_index::Analyzer::new(deadline);
    let mut swift_analyzer = swift_index::Analyzer::new(deadline);
    let mut python_analyzer = python_index::Analyzer::new(deadline);
    let mut go_analyzer = go_index::Analyzer::new(deadline);
    let mut rust_analyzer = rust_index::Analyzer::new(deadline);
    let mut file_kinds = BTreeMap::new();
    let mut content_fingerprints = BTreeMap::new();
    let (mut symlinks, mut submodules, mut lossy_names) = (0, 0, 0);
    for (area_id, members) in groups {
        let definition = &definitions[&area_id];
        let mut area_files = Vec::new();
        hash_field(&mut hash, area_id.as_bytes());
        for raw in members {
            check_deadline(deadline)?;
            let stamp = stamp(&root_fd, raw)?;
            let key = URL_SAFE_NO_PAD.encode(raw);
            let old = previous.get(&key).filter(|old| {
                !force
                    && old.stamp == stamp
                    && (!js_index::supported(raw)
                        || old.source_length.is_none()
                        || old.parsed.is_some())
                    && (!swift_index::supported(raw)
                        || old.source_length.is_none()
                        || old.swift_parsed.is_some())
                    && (!python_index::supported(raw)
                        || old.source_length.is_none()
                        || old.python_parsed.is_some())
                    && (!go_index::supported(raw)
                        || old.kind != "regular"
                        || old.stamp.size > js_index::SOURCE_FILE_BYTES as u64
                        || old.go_parsed.is_some())
                    && (!rust_index::supported(raw)
                        || old.kind != "regular"
                        || old.stamp.size > js_index::SOURCE_FILE_BYTES as u64
                        || old.rust_parsed.is_some())
                    && !dirty.contains(raw)
                    && !raw
                        .iter()
                        .enumerate()
                        .filter(|(_, byte)| **byte == b'/')
                        .any(|(offset, _)| dirty.contains(&raw[..offset]))
            });
            let (
                kind,
                digest,
                source,
                retained,
                retained_swift,
                retained_python,
                retained_go,
                retained_rust,
                source_length,
            ) = if let Some(old) = old {
                stats.reused_files += 1;
                (
                    old.kind.as_str(),
                    old.digest.clone(),
                    None,
                    old.parsed.clone().map(std::sync::Arc::new),
                    old.swift_parsed.clone(),
                    old.python_parsed.clone(),
                    old.go_parsed.clone(),
                    old.rust_parsed.clone(),
                    old.source_length,
                )
            } else {
                let observed =
                    fingerprint(&root_fd, raw, &mut remaining, deadline).with_context(|| {
                        format!(
                            "Graph file changed or is unavailable: {}",
                            String::from_utf8_lossy(raw)
                        )
                    })?;
                if stamp != self::stamp(&root_fd, raw)? {
                    bail!("File changed while fingerprinting; refresh to try again");
                }
                stats.read_files += 1;
                let length = observed.source.as_ref().map(Vec::len);
                (
                    observed.kind,
                    observed.digest,
                    observed.source,
                    None,
                    None,
                    None,
                    None,
                    None,
                    length,
                )
            };
            // Full-inventory byte budgets apply even when source bytes are reused.
            stats.fingerprint_bytes = stats
                .fingerprint_bytes
                .checked_add(stamp.size)
                .context("Graph byte count overflow")?;
            if stats.fingerprint_bytes > SCAN_BYTES as u64 {
                return Err(limit_error("scan fingerprints exceed 64 MiB"));
            }
            let parsed = analyzer.observe_cached(
                raw,
                kind,
                &digest,
                source.as_deref(),
                retained,
                source_length,
            )?;
            let swift_parsed = swift_analyzer.observe(
                raw,
                kind,
                source.as_deref(),
                retained_swift,
                source_length,
            )?;
            let python_parsed = python_analyzer.observe(
                raw,
                kind,
                source.as_deref(),
                retained_python,
                source_length,
            )?;
            let go_parsed =
                go_analyzer.observe(raw, kind, source.as_deref(), retained_go, source_length)?;
            let rust_parsed = rust_analyzer.observe(
                raw,
                kind,
                source.as_deref(),
                retained_rust,
                source_length,
            )?;
            cache.insert(
                key,
                CachedFile {
                    stamp,
                    kind: kind.into(),
                    digest: digest.clone(),
                    parsed: parsed.map(|p| (*p).clone()),
                    swift_parsed,
                    python_parsed,
                    go_parsed,
                    rust_parsed,
                    source_length,
                },
            );
            symlinks += usize::from(kind == "symlink");
            submodules += usize::from(kind == "submodule");
            lossy_names += usize::from(std::str::from_utf8(raw).is_err());
            hash_field(&mut hash, raw);
            hash_field(&mut hash, kind.as_bytes());
            hash_field(&mut hash, &digest);
            content_fingerprints.insert(raw.to_vec(), (kind.to_string(), digest.clone()));
            file_kinds.insert(
                raw.to_vec(),
                match kind {
                    "regular" => "regular",
                    "symlink" => "symlink",
                    _ => "submodule",
                },
            );
            area_files.push(GraphFile {
                id: identity("file", project, raw),
                path: String::from_utf8_lossy(raw).into_owned(),
                kind: kind.into(),
            });
        }
        areas.push(Area {
            id: area_id.clone(),
            name: definition.name.clone(),
            kind: definition.kind,
            parent_path: definition.parent_path.clone(),
            origin: definition.origin.into(),
            declared_role: configuration.roles.get(&area_id).map(|role| {
                crate::graph_config::RoleDeclaration {
                    role: *role,
                    provenance: "user",
                }
            }),
            file_count: area_files.len(),
        });
        files.insert(area_id, area_files);
    }
    check_deadline(deadline)?;
    let mut analysis = analyzer.finish_membership(project, &file_kinds, &membership);
    let swift = swift_analyzer.finish(project, &file_kinds, &membership);
    let python = python_analyzer.finish(project, &file_kinds, &membership);
    let go = go_analyzer.finish(project, &file_kinds, &membership);
    let rust = rust_analyzer.finish(project, &file_kinds, &membership);
    if swift.coverage != "inventory_only"
        || python.coverage != "inventory_only"
        || go.coverage != "inventory_only"
        || rust.coverage != "inventory_only"
    {
        analysis
            .diagnostics
            .retain(|d| d.code != "dependency_analysis_unavailable");
        analysis.coverage = "partial";
    }
    let mut content_hash = Sha256::new();
    for (raw, (kind, digest)) in &content_fingerprints {
        hash_field(&mut content_hash, raw);
        hash_field(&mut content_hash, kind.as_bytes());
        hash_field(&mut content_hash, digest);
    }
    let semantic = crate::swift_semantic::finish(
        configuration.swift_semantic.as_ref(),
        project,
        &git.root,
        &head,
        &format!("{:x}", content_hash.finalize()),
        &file_kinds,
        &membership,
    );
    let mut swift = swift;
    if configuration.swift_semantic.is_some() {
        swift
            .diagnostics
            .retain(|d| d.code != "swift_semantic_unavailable");
    }
    if !semantic.diagnostics.is_empty() {
        analysis.coverage = "partial";
    }
    analysis.diagnostics.extend(semantic.diagnostics);
    analysis.edges.extend(semantic.edges);
    analysis.evidence.extend(semantic.evidence);
    analysis.diagnostics.extend(swift.diagnostics);
    analysis.edges.extend(swift.edges);
    analysis.edges.sort_by(|a, b| a.id.cmp(&b.id));
    analysis.evidence.extend(swift.evidence);
    analysis.diagnostics.extend(python.diagnostics);
    analysis.edges.extend(python.edges);
    analysis.evidence.extend(python.evidence);
    analysis.diagnostics.extend(go.diagnostics);
    analysis.edges.extend(go.edges);
    analysis.evidence.extend(go.evidence);
    analysis.diagnostics.extend(rust.diagnostics);
    analysis.edges.extend(rust.edges);
    analysis.evidence.extend(rust.evidence);
    analysis.edges.sort_by(|a, b| a.id.cmp(&b.id));
    let mut diagnostics = std::mem::take(&mut analysis.diagnostics);
    let mut scope_coverage = crate::graph_coverage::build(
        project,
        &file_kinds,
        &[
            &analysis.observations,
            &swift.observations,
            &python.observations,
            &go.observations,
            &rust.observations,
        ],
        &analysis.evidence,
        deadline,
    )?;
    let present: std::collections::BTreeSet<_> = paths
        .iter()
        .map(|raw| identity("file", project, raw))
        .collect();
    let unresolved = configuration
        .memberships
        .keys()
        .filter(|id| !present.contains(*id))
        .count();
    if unresolved > 0 {
        diagnostics.push(Diagnostic { code: "unresolved_memberships".into(), count: unresolved, message: "Logical assignments for absent paths are retained. Open the area editor to repair or clear them.".into() });
    }

    if symlinks > 0 {
        diagnostics.push(Diagnostic {
            code: "symlinks_not_followed".into(),
            count: symlinks,
            message: "Symlink target bytes are fingerprinted; target contents are not read.".into(),
        });
    }
    if submodules > 0 {
        diagnostics.push(Diagnostic {
            code: "submodule_contents_unavailable".into(),
            count: submodules,
            message: "Gitlink entries are retained; submodule contents are not scanned.".into(),
        });
    }
    if lossy_names > 0 {
        diagnostics.push(Diagnostic {
            code: "non_utf8_display".into(),
            count: lossy_names,
            message: "Display paths are lossy; opaque IDs retain the original path bytes.".into(),
        });
    }
    // Reserve room for the explicit partial-coverage diagnostic before publication.
    let base = json!({"schema_version":1,"project_id":project,"revision":format!("sha256:{}", "0".repeat(64)),
        "configuration_revision":configuration.revision,"grouping_settings":crate::graph_config::SETTINGS,"analysis_settings":analysis_settings(),"observed_at":protocol::now(),"head_commit":head,"coverage":analysis.coverage,
        "supported_scope":format!("{} {} {} {} {}", js_index::SCOPE, swift_index::SCOPE, python_index::SCOPE, go_index::SCOPE, rust_index::SCOPE),"diagnostics":diagnostics,"scope_coverage":scope_coverage,"file_count":paths.len(),"areas":areas,"edges":[]});
    let base_size = serde_json::to_vec(&base)?.len();
    if base_size > OVERVIEW_BYTES {
        return Err(limit_error(
            "response byte budget exceeded; no inventory content was dropped",
        ));
    }
    let mut available = OVERVIEW_BYTES.saturating_sub(base_size + 512);
    let mut kept = 0;
    for edge in &analysis.edges {
        let size = serde_json::to_vec(edge)?.len() + 1;
        if size > available {
            break;
        }
        available -= size;
        kept += 1;
    }
    let omitted = analysis.edges.len() - kept;
    if omitted > 0 {
        for edge in analysis.edges.drain(kept..) {
            analysis.evidence.remove(&edge.id);
        }
        analysis.coverage = "partial";
        diagnostics.push(js_index::diagnostic("dependency_overview_budget", omitted));
        scope_coverage.recount(project, &file_kinds, &analysis.evidence, deadline)?;
    }
    check_deadline(deadline)?;
    hash_field(&mut hash, analysis.coverage.as_bytes());
    hash_field(&mut hash, &serde_json::to_vec(&diagnostics)?);
    hash_field(&mut hash, &serde_json::to_vec(&analysis.edges)?);
    hash_field(&mut hash, &serde_json::to_vec(&analysis.evidence)?);
    hash_field(&mut hash, &serde_json::to_vec(&scope_coverage)?);
    let revision = format!("sha256:{:x}", hash.finalize());
    scope_coverage.revision = revision.clone();
    let overview = bounded(
        json!({"schema_version":1,"project_id":project,"revision":revision,
        "configuration_revision":configuration.revision,"grouping_settings":crate::graph_config::SETTINGS,"analysis_settings":analysis_settings(),"observed_at":protocol::now(),"head_commit":head,"coverage":analysis.coverage,
        "supported_scope":format!("{} {} {} {} {}", js_index::SCOPE, swift_index::SCOPE, python_index::SCOPE, go_index::SCOPE, rust_index::SCOPE),"diagnostics":diagnostics,"scope_coverage":scope_coverage,"file_count":paths.len(),"areas":areas,"edges":analysis.edges}),
        OVERVIEW_BYTES,
    )?;
    check_deadline(deadline)?;
    before_publish();
    // Detect common mutations; this remains a bounded sequential observation, not an atomic snapshot.
    let root_metadata = root_fd.metadata()?;
    let current_root = std::fs::metadata(&git.root)?;
    if root_metadata.dev() != current_root.dev()
        || root_metadata.ino() != current_root.ino()
        || head != git.text(&["rev-parse", "HEAD"])?
        || index != git.bytes(&["ls-files", "--stage", "-z"])?
        || paths != code_map::paths(&git)?
    {
        bail!("Graph inventory changed while scanning; refresh to try again");
    }
    check_deadline(deadline)?;
    // Also reject in-place edits to earlier files during a later fingerprint/parse.
    for raw in &paths {
        check_deadline(deadline)?;
        if cache[&URL_SAFE_NO_PAD.encode(raw)].stamp != stamp(&root_fd, raw)? {
            bail!("Graph inventory changed while scanning; refresh to try again");
        }
    }
    Ok(Scan {
        inventory: Inventory {
            overview,
            revision,
            files,
            evidence: analysis.evidence,
        },
        cache,
        stats,
        head,
        index,
    })
}

#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
pub(crate) struct Stamp {
    dev: u64,
    ino: u64,
    mode: u32,
    size: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}
#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct CachedFile {
    pub stamp: Stamp,
    kind: String,
    digest: Vec<u8>,
    parsed: Option<js_index::Parsed>,
    #[serde(default)]
    swift_parsed: Option<swift_index::Parsed>,
    #[serde(default)]
    python_parsed: Option<python_index::Parsed>,
    #[serde(default)]
    go_parsed: Option<go_index::Parsed>,
    #[serde(default)]
    rust_parsed: Option<rust_index::Parsed>,
    source_length: Option<usize>,
}
impl CachedFile {
    pub(crate) fn upgrade_rust_extraction(&mut self) {
        self.rust_parsed = None;
    }
    pub(crate) fn upgrade_go_extraction(&mut self) {
        self.go_parsed = None;
    }
    pub(crate) fn upgrade_commonjs_extraction(&mut self) {
        // Upgrade both the pre-D1 parser and the initial D1 parser, whose
        // extension-dependent results could contaminate shared content caches.
        // Unaffected ES/configuration/Python/Swift observations remain reusable.
        if self.parsed.as_ref().is_some_and(|p| {
            p.diagnostics
                .keys()
                .any(|code| code.starts_with("commonjs_"))
                || p.imports.iter().any(|i| i.kind == "commonjs_require")
        }) {
            self.parsed = None;
        }
    }
}
#[derive(Clone, Default, Serialize)]
pub(crate) struct ScanStats {
    pub read_files: usize,
    pub reused_files: usize,
    pub fingerprint_bytes: u64,
}
pub(crate) struct Scan {
    pub inventory: Inventory,
    pub cache: BTreeMap<String, CachedFile>,
    pub stats: ScanStats,
    pub head: String,
    pub index: Vec<u8>,
}

pub(crate) fn stamps(
    root: &Path,
    paths: &[Vec<u8>],
    deadline: Instant,
) -> Result<BTreeMap<String, Stamp>> {
    let root = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(root)?;
    let mut result = BTreeMap::new();
    for raw in paths {
        check_deadline(deadline)?;
        result.insert(URL_SAFE_NO_PAD.encode(raw), stamp(&root, raw)?);
    }
    Ok(result)
}
fn stamp(root: &File, raw: &[u8]) -> Result<Stamp> {
    let parts: Vec<_> = raw.split(|b| *b == b'/').collect();
    if parts
        .iter()
        .any(|p| p.is_empty() || *p == b"." || *p == b".." || p.contains(&0))
    {
        bail!("Invalid repository-relative path");
    }
    let mut parent = root.try_clone()?;
    for part in &parts[..parts.len() - 1] {
        parent = open_at(&parent, part, libc::O_DIRECTORY)?;
    }
    let name = CString::new(*parts.last().unwrap())?;
    let mut value = std::mem::MaybeUninit::<libc::stat>::uninit();
    if unsafe {
        libc::fstatat(
            parent.as_raw_fd(),
            name.as_ptr(),
            value.as_mut_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    let v = unsafe { value.assume_init() };
    // Portable nanoseconds are read from an already-open descriptor for regular files;
    // symlink timestamps are obtained with no-follow metadata on macOS/Linux.
    #[cfg(target_os = "macos")]
    let (modified, changed) = ((v.st_mtime, v.st_mtime_nsec), (v.st_ctime, v.st_ctime_nsec));
    #[cfg(not(target_os = "macos"))]
    let (modified, changed) = ((v.st_mtime, v.st_mtime_nsec), (v.st_ctime, v.st_ctime_nsec));
    let directory = v.st_mode & libc::S_IFMT == libc::S_IFDIR;
    Ok(Stamp {
        dev: v.st_dev as u64,
        ino: v.st_ino,
        mode: v.st_mode as u32,
        size: if directory { 0 } else { v.st_size as u64 },
        modified: if directory { (0, 0) } else { modified },
        changed: if directory { (0, 0) } else { changed },
    })
}

/// Every directory is opened relative to an already-open parent, without following symlinks.
struct Fingerprint {
    kind: &'static str,
    digest: Vec<u8>,
    source: Option<Vec<u8>>,
}
fn fingerprint(
    root: &File,
    raw: &[u8],
    remaining: &mut usize,
    deadline: Instant,
) -> Result<Fingerprint> {
    let parts: Vec<_> = raw.split(|b| *b == b'/').collect();
    if parts
        .iter()
        .any(|p| p.is_empty() || *p == b"." || *p == b".." || p.contains(&0))
    {
        bail!("Invalid repository-relative path");
    }
    let mut parent = root.try_clone()?;
    for part in &parts[..parts.len() - 1] {
        check_deadline(deadline)?;
        parent = open_at(&parent, part, libc::O_DIRECTORY)?;
    }
    let name = CString::new(*parts.last().unwrap())?;
    let mut metadata = std::mem::MaybeUninit::<libc::stat>::uninit();
    if unsafe {
        libc::fstatat(
            parent.as_raw_fd(),
            name.as_ptr(),
            metadata.as_mut_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    let metadata = unsafe { metadata.assume_init() };
    match metadata.st_mode & libc::S_IFMT {
        libc::S_IFLNK => {
            let mut target = vec![0; 16 * 1024];
            let length = unsafe {
                libc::readlinkat(
                    parent.as_raw_fd(),
                    name.as_ptr(),
                    target.as_mut_ptr().cast(),
                    target.len(),
                )
            };
            if length < 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            if length as usize == target.len() {
                return Err(limit_error("symlink target exceeds 16 KiB"));
            }
            target.truncate(length as usize);
            if target.len() > *remaining {
                return Err(limit_error("scan fingerprints exceed 64 MiB"));
            }
            *remaining -= target.len();
            Ok(Fingerprint {
                kind: "symlink",
                digest: Sha256::digest(&target).to_vec(),
                source: None,
            })
        }
        libc::S_IFDIR => Ok(Fingerprint {
            kind: "submodule",
            digest: vec![],
            source: None,
        }),
        libc::S_IFREG => {
            let mut file = open_at(&parent, parts.last().unwrap(), 0)?;
            let before = file.metadata()?;
            if !before.is_file() {
                bail!("File type changed while scanning");
            }
            if before.len() > FILE_BYTES as u64 {
                return Err(limit_error("file fingerprint exceeds 16 MiB"));
            }
            let mut hash = Sha256::new();
            let mut source = if (js_index::supported(raw)
                || swift_index::supported(raw)
                || python_index::supported(raw)
                || go_index::supported(raw)
                || rust_index::supported(raw))
                && before.len() <= js_index::SOURCE_FILE_BYTES as u64
            {
                Some(Vec::new())
            } else {
                None
            };
            hash.update((before.mode() & 0o111).to_be_bytes());
            let mut buffer = [0; 16 * 1024];
            let mut size = 0;
            loop {
                check_deadline(deadline)?;
                let count = file.read(&mut buffer)?;
                if count == 0 {
                    break;
                }
                size += count;
                if size > FILE_BYTES || count > *remaining {
                    return Err(limit_error(
                        "file exceeds 16 MiB or scan fingerprints exceed 64 MiB",
                    ));
                }
                *remaining -= count;
                hash.update(&buffer[..count]);
                if let Some(bytes) = &mut source {
                    if size <= js_index::SOURCE_FILE_BYTES {
                        bytes.extend_from_slice(&buffer[..count]);
                    } else {
                        source = None;
                    }
                }
            }
            let after = file.metadata()?;
            if before.len() != after.len()
                || before.mtime() != after.mtime()
                || before.mtime_nsec() != after.mtime_nsec()
                || before.ctime() != after.ctime()
                || before.ctime_nsec() != after.ctime_nsec()
            {
                bail!("File changed while fingerprinting; refresh to try again");
            }
            Ok(Fingerprint {
                kind: "regular",
                digest: hash.finalize().to_vec(),
                source,
            })
        }
        _ => bail!("Graph inventory supports regular files, symlinks, and gitlinks only"),
    }
}
fn open_at(parent: &File, name: &[u8], flags: i32) -> Result<File> {
    let name = CString::new(name)?;
    let fd = unsafe {
        libc::openat(
            parent.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC | flags,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(unsafe { File::from_raw_fd(fd) })
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cursor {
    schema_version: u32,
    project_id: String,
    revision: String,
    kind: String,
    owner_id: String,
    offset: usize,
}
fn validate_cursor_size(cursor: Option<&str>) -> Result<()> {
    if cursor.is_some_and(|value| value.len() > CURSOR_BYTES) {
        bail!("Graph cursor exceeds 16 KiB");
    }
    Ok(())
}
fn page_limit(limit: Option<usize>) -> Result<usize> {
    let limit = limit.unwrap_or(200);
    if !(1..=200).contains(&limit) {
        bail!("Graph page limit must be between 1 and 200");
    }
    Ok(limit)
}
fn require_revision(requested: &str, actual: &str) -> Result<()> {
    if requested != actual {
        bail!("Stale graph revision; refresh the overview before paging");
    }
    Ok(())
}
fn offset(
    cursor: Option<&str>,
    project: &str,
    revision: &str,
    kind: &str,
    owner: &str,
    count: usize,
) -> Result<usize> {
    let Some(cursor) = cursor else {
        return Ok(0);
    };
    validate_cursor_size(Some(cursor))?;
    let cursor: Cursor = serde_json::from_slice(
        &URL_SAFE_NO_PAD
            .decode(cursor)
            .context("Invalid graph cursor")?,
    )
    .context("Invalid graph cursor")?;
    if cursor.schema_version != 1
        || cursor.project_id != project
        || cursor.revision != revision
        || cursor.kind != kind
        || cursor.owner_id != owner
        || cursor.offset > count
    {
        bail!("Graph cursor belongs to a different revision, project, endpoint, or selection");
    }
    Ok(cursor.offset)
}
fn next_cursor(
    project: &str,
    revision: &str,
    kind: &str,
    owner: &str,
    offset: usize,
    count: usize,
) -> Result<Option<String>> {
    if offset >= count {
        return Ok(None);
    }
    let value = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&Cursor {
        schema_version: 1,
        project_id: project.into(),
        revision: revision.into(),
        kind: kind.into(),
        owner_id: owner.into(),
        offset,
    })?);
    validate_cursor_size(Some(&value))?;
    Ok(Some(value))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn source_deletions_and_moves_during_a_generation_are_rejected_before_publication() {
        for mutation in [0, 1, 2] {
            let root = tempfile::tempdir().unwrap();
            let git = |args: &[&str]| {
                let output = std::process::Command::new("/usr/bin/git")
                    .arg("-C")
                    .arg(root.path())
                    .args(args)
                    .output()
                    .unwrap();
                assert!(
                    output.status.success(),
                    "{}",
                    String::from_utf8_lossy(&output.stderr)
                );
            };
            git(&["init", "-q", "-b", "main"]);
            git(&["config", "user.email", "graph@example.invalid"]);
            git(&["config", "user.name", "Graph fixture"]);
            std::fs::write(root.path().join("README"), b"fixture").unwrap();
            git(&["add", "README"]);
            git(&["commit", "-qm", "fixture"]);
            let source = root.path().join("app.js");
            std::fs::write(&source, b"import './target.js';").unwrap();
            std::fs::write(root.path().join("target.js"), b"export const x = 1;").unwrap();
            let result =
                scan_observation("fixture", root.path(), &root.path().join(".git"), || {
                    if mutation == 1 {
                        std::fs::rename(&source, root.path().join("moved.js")).unwrap();
                    } else if mutation == 2 {
                        std::fs::write(&source, b"import './missing.js';").unwrap();
                    } else {
                        std::fs::remove_file(&source).unwrap();
                    }
                });
            assert!(result
                .err()
                .unwrap()
                .to_string()
                .contains("changed while scanning"));
        }
    }

    #[test]
    fn identities_preserve_colliding_display_bytes_and_project_namespaces() {
        let a = b"src/bad-\xff/app.js";
        let b = b"src/bad-\xfe/app.js";
        assert_eq!(String::from_utf8_lossy(a), String::from_utf8_lossy(b));
        let first = identity("file", "project-a", a);
        assert_ne!(first, identity("file", "project-a", b));
        assert_ne!(first, identity("file", "project-b", a));
        assert_eq!(
            URL_SAFE_NO_PAD
                .decode(first.split(':').nth(2).unwrap())
                .unwrap(),
            a
        );
        assert_ne!(
            identity("dir", "p", &code_map::area_key(a)),
            identity("dir", "p", &code_map::area_key(b))
        );
    }

    #[test]
    fn cursor_rejects_cross_revision_project_owner_endpoint_and_out_of_range_offset() {
        let cursor = next_cursor("p", "r", "files", "a", 2, 4).unwrap().unwrap();
        assert_eq!(offset(Some(&cursor), "p", "r", "files", "a", 4).unwrap(), 2);
        for (p, r, kind, owner, count) in [
            ("other", "r", "files", "a", 4),
            ("p", "new", "files", "a", 4),
            ("p", "r", "evidence", "a", 4),
            ("p", "r", "files", "other", 4),
            ("p", "r", "files", "a", 1),
        ] {
            assert!(offset(Some(&cursor), p, r, kind, owner, count).is_err());
        }
        assert!(offset(Some("malformed"), "p", "r", "files", "a", 4).is_err());
        assert!(validate_cursor_size(Some(&"x".repeat(CURSOR_BYTES + 1))).is_err());
        assert!(page_limit(Some(0)).is_err());
        assert!(page_limit(Some(201)).is_err());
    }

    #[test]
    fn descriptor_reader_refuses_symlink_parents_traversal_and_fifos() {
        let root = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::write(outside.path().join("secret"), b"outside contents").unwrap();
        symlink(outside.path(), root.path().join("escape")).unwrap();
        let fd = File::open(root.path()).unwrap();
        let mut budget = SCAN_BYTES;
        let deadline = Instant::now() + std::time::Duration::from_secs(1);
        assert!(fingerprint(&fd, b"escape/secret", &mut budget, deadline).is_err());
        assert!(fingerprint(&fd, b"../secret", &mut budget, deadline).is_err());
        let fifo = CString::new(root.path().join("fifo").to_str().unwrap()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        assert!(fingerprint(&fd, b"fifo", &mut budget, deadline).is_err());
    }
}
