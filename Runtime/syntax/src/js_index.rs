//! Bounded syntax observations only. Never execute or load repository code.
use crate::common::{hash_field, identity, Diagnostic};
#[cfg(test)]
use crate::paths as code_map;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    ops::ControlFlow,
    sync::{Arc, Mutex, OnceLock},
    time::{Duration, Instant},
};
use tree_sitter::{ParseOptions, Parser};

pub const SOURCE_FILE_BYTES: usize = 1024 * 1024;
const SOURCE_SCAN_BYTES: usize = 32 * 1024 * 1024;
const RECORDS: usize = 50_000;
const EVIDENCE_BYTES: usize = 32 * 1024 * 1024;
const CACHE_BYTES: usize = 16 * 1024 * 1024;
const CACHE_ENTRIES: usize = 256;
pub const SETTINGS: &str = "web-v4/commonjs-format-in-resolver-v2/typescript-0.23.2/html-0.23.2/css-0.25.0/tree-sitter-0.26.3/javascript-0.25.0/relative-exact-v2/top-level-es/JS-line-terminators/1MiB-32MiB-50000/evidence-32MiB/parse-3s-100ms/nodes-200000/spec-4096/cache-v2";
pub const PREVIOUS_COMMONJS_SETTINGS: &str = "web-v3/commonjs-top-level-exact-input-v1/typescript-0.23.2/html-0.23.2/css-0.25.0/tree-sitter-0.26.3/javascript-0.25.0/relative-exact-v2/top-level-es/JS-line-terminators/1MiB-32MiB-50000/evidence-32MiB/parse-3s-100ms/nodes-200000/spec-4096/cache-v2";
pub const PREVIOUS_SETTINGS: &str = "web-v2/typescript-0.23.2/html-0.23.2/css-0.25.0/tree-sitter-0.26.3/javascript-0.25.0/relative-exact-v2/top-level-es/JS-line-terminators/1MiB-32MiB-50000/evidence-32MiB/parse-3s-100ms/nodes-200000/spec-4096/cache-v2";
pub const SCOPE: &str = "Web syntax: JS/JSX/TS/TSX top-level literal ES imports/re-exports and explicit type imports; direct top-level literal require file inputs in .cjs/non-module .js with conservative file-wide loader-binding exclusions, exact inventoried file lookup and observed package-type proof; HTML script/styles/resources; CSS imports/URLs. Inventory-local exact files, TypeScript source substitution and explicit supported tsconfig/jsconfig paths/base URLs, local declared workspace package literal exports. Configuration provenance and resource suffixes are retained. Relative module query/fragment URLs and ?raw/?url asset imports are literal file inputs, not verified server/plugin output. JSON/JSONC inheritance, workspace and compiler options are bounded static subsets; unsupported/dynamic/conditional/external resolution remains explicit. No package managers, configuration code, manifests, scripts or builds run. Symlinks/gitlinks/ignored files are not followed. Source parsing is bounded to 1 MiB/file, 32 MiB/scan, 50,000 references, 3 seconds/adapter, 100 ms/file; observations are sequential, not atomic or compiler verification.";

#[derive(Clone, Serialize, Deserialize)]
pub struct Location {
    pub line: usize,
    pub column: usize,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Evidence {
    pub id: String,
    pub source_file_id: String,
    pub source_location: Location,
    pub import_specifier: String,
    pub target_file_id: String,
    pub resolver_kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_location: Option<Location>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub module_evidence_file_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_module: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub symbol_usr: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub configuration_file_ids: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub specifier_suffix: Option<String>,
    /// MS1: `likely` when the code graph's permissive mode matched it by name
    /// or module rather than proving it; absent (exact) otherwise, and always
    /// in the map's and the legacy graph's modes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub confidence: Option<String>,
}
#[derive(Serialize)]
pub struct Edge {
    pub id: String,
    pub source_area_id: String,
    pub target_area_id: String,
    pub kind: &'static str,
    pub evidence_count: usize,
    pub evidence_sample: Vec<Evidence>,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Import {
    pub specifier: String,
    pub location: Location,
    pub offset: usize,
    pub kind: String,
}
#[derive(Default, Clone, Serialize, Deserialize)]
pub struct Parsed {
    pub imports: Vec<Import>,
    pub diagnostics: BTreeMap<String, usize>,
    pub cacheable: bool,
    pub config: Option<serde_json::Value>,
}
impl Parsed {
    pub fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.to_owned()).or_default() += 1;
    }
}
#[derive(Default)]
struct Cache {
    entries: HashMap<[u8; 32], (Arc<Parsed>, usize)>,
    order: VecDeque<[u8; 32]>,
    bytes: usize,
}
impl Cache {
    fn insert(&mut self, key: [u8; 32], parsed: Arc<Parsed>, weight: usize) -> Arc<Parsed> {
        if let Some((existing, _)) = self.entries.get(&key) {
            return existing.clone();
        }
        if weight > CACHE_BYTES {
            return parsed;
        }
        while self.bytes + weight > CACHE_BYTES || self.entries.len() >= CACHE_ENTRIES {
            if let Some(old) = self.order.pop_front() {
                if let Some((_, size)) = self.entries.remove(&old) {
                    self.bytes -= size;
                }
            } else {
                break;
            }
        }
        self.bytes += weight;
        self.order.push_back(key);
        self.entries.insert(key, (parsed.clone(), weight));
        parsed
    }
}
fn cache() -> &'static Mutex<Cache> {
    static CACHE: OnceLock<Mutex<Cache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(Cache::default()))
}
fn parse_key(fingerprint: &[u8]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash_field(&mut hash, SETTINGS.as_bytes());
    hash_field(&mut hash, fingerprint);
    hash.finalize().into()
}
pub fn supported(raw: &[u8]) -> bool {
    [
        b".js".as_slice(),
        b".mjs",
        b".cjs",
        b".jsx",
        b".ts",
        b".tsx",
        b".mts",
        b".cts",
        b".html",
        b".htm",
        b".css",
        b".json",
        b".jsonc",
    ]
    .iter()
    .any(|ext| raw.ends_with(ext))
}

pub struct Analyzer {
    deadline: Instant,
    /// Time for one file's parse (100 ms by default).
    file_time: Duration,
    /// Resolution accepts solution-style configurations (architecture only).
    project_references: bool,
    /// `import("./literal.js")` is an import (architecture only, SM24).
    literal_dynamic_imports: bool,
    /// MS4: the code graph's mode (`for_codegraph`).
    permissive: bool,
    remaining: usize,
    candidates: usize,
    records_remaining: usize,
    parsed: BTreeMap<Vec<u8>, Arc<Parsed>>,
    diagnostics: BTreeMap<String, usize>,
    observations: crate::common::Observations,
}
pub struct Analysis {
    pub observations: crate::common::Observations,
    pub coverage: &'static str,
    pub diagnostics: Vec<Diagnostic>,
    pub edges: Vec<Edge>,
    pub evidence: BTreeMap<String, Vec<Evidence>>,
}
impl Analyzer {
    pub fn new(scan_deadline: Instant) -> Self {
        Self {
            deadline: scan_deadline.min(Instant::now() + Duration::from_secs(3)),
            file_time: Duration::from_millis(100),
            project_references: false,
            literal_dynamic_imports: false,
            permissive: false,
            remaining: SOURCE_SCAN_BYTES,
            candidates: 0,
            records_remaining: RECORDS,
            parsed: BTreeMap::new(),
            diagnostics: BTreeMap::new(),
            observations: Default::default(),
        }
    }
    /// The architecture map's analyzer (SM14.4). Its results depend on its input
    /// only: `deadline` and `file_time` are safety limits the caller sets far
    /// above normal use, not the 3-second scan and 100 ms file budgets; the byte,
    /// record, node and resolution-work budgets are unchanged. Resolution accepts
    /// solution-style configurations (`Resolver::with_project_references`).
    pub fn for_architecture(deadline: Instant, file_time: Duration) -> Self {
        Self {
            deadline,
            file_time,
            project_references: true,
            literal_dynamic_imports: true,
            ..Self::new(deadline)
        }
    }
    /// MS4: the code graph's mode: the architecture rules (their edges stay
    /// exact), plus workspace packages found by name (`likely`).
    pub fn for_codegraph(deadline: Instant, file_time: Duration) -> Self {
        Self {
            permissive: true,
            ..Self::for_architecture(deadline, file_time)
        }
    }
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.to_owned()).or_default() += 1;
    }
    fn diagnostic_at(&mut self, raw: &[u8], code: &str) {
        self.diagnostic(code);
        self.observations.record(raw, code, 1);
    }

    #[cfg(test)]
    pub fn observe(
        &mut self,
        raw: &[u8],
        kind: &str,
        fingerprint: &[u8],
        source: Option<&[u8]>,
    ) -> Result<()> {
        self.observe_cached(
            raw,
            kind,
            fingerprint,
            source,
            None,
            source.map(|s| s.len()),
        )
        .map(|_| ())
    }
    /// A supported source its caller did not read: outside the caller's analysis
    /// budget, not over the file budget.
    pub fn observe_unread(&mut self, raw: &[u8]) {
        if supported(raw) {
            self.candidates += usize::from(!crate::web_resolve::metadata(raw));
            self.diagnostic_at(raw, "javascript_analysis_budget");
        }
    }
    pub fn observe_cached(
        &mut self,
        raw: &[u8],
        kind: &str,
        fingerprint: &[u8],
        source: Option<&[u8]>,
        retained: Option<Arc<Parsed>>,
        source_length: Option<usize>,
    ) -> Result<Option<Arc<Parsed>>> {
        if !supported(raw) {
            if [b".java".as_slice(), b".rb", b".vue", b".svelte"]
                .iter()
                .any(|ext| raw.ends_with(ext))
            {
                self.diagnostic_at(raw, "unsupported_language_files");
            }
            return Ok(None);
        }
        self.candidates += usize::from(!crate::web_resolve::metadata(raw));
        if kind != "regular" {
            self.diagnostic_at(raw, "javascript_nonregular_files");
            return Ok(None);
        }
        let Some(length) = source_length else {
            self.diagnostic_at(raw, "javascript_file_budget");
            return Ok(None);
        };
        if length > self.remaining {
            self.diagnostic_at(raw, "javascript_scan_budget");
            return Ok(None);
        }
        self.remaining -= length; // Cache hits consume the same deterministic scan budget.
        if Instant::now() >= self.deadline {
            self.diagnostic_at(raw, "javascript_time_budget");
            return Ok(None);
        }
        let mode = dialect(raw);
        // The map's mode parses literal dynamic imports too: its own entries.
        let map = if self.literal_dynamic_imports {
            "map:".as_bytes()
        } else {
            b""
        };
        let key = if mode == "js" && map.is_empty() {
            parse_key(fingerprint)
        } else {
            parse_key(&[map, mode.as_bytes(), fingerprint].concat())
        };
        let cached = retained.or_else(|| {
            cache()
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .entries
                .get(&key)
                .map(|(p, _)| p.clone())
        });
        let parsed = if let Some(parsed) = cached {
            parsed
        } else {
            let Some(source) = source else {
                self.diagnostic_at(raw, "javascript_time_budget");
                return Ok(None);
            };
            let parsed = Arc::new(parse_language(
                raw,
                source,
                self.deadline,
                self.file_time,
                self.literal_dynamic_imports,
            )?);
            if parsed.cacheable {
                let weight = source.len()
                    + parsed
                        .imports
                        .iter()
                        .map(|i| i.specifier.len() + 128)
                        .sum::<usize>()
                    + parsed
                        .config
                        .as_ref()
                        .map(|v| serde_json::to_vec(v).unwrap().len())
                        .unwrap_or(0)
                    + 512;
                cache()
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .insert(key, parsed, weight)
            } else {
                parsed
            }
        };
        for (code, count) in &parsed.diagnostics {
            self.observations.record(raw, code, *count);
            *self.diagnostics.entry(code.to_owned()).or_default() += count;
        }
        let durable = parsed.cacheable.then(|| parsed.clone());
        let allowed = parsed.imports.len().min(self.records_remaining);
        self.records_remaining -= allowed;
        let parsed = if allowed < parsed.imports.len() {
            *self
                .diagnostics
                .entry("dependency_record_budget".into())
                .or_default() += parsed.imports.len() - allowed;
            self.observations.record(
                raw,
                "dependency_record_budget",
                parsed.imports.len() - allowed,
            );
            Arc::new(Parsed {
                imports: parsed.imports[..allowed].to_vec(),
                ..Parsed::default()
            })
        } else {
            parsed
        };
        self.parsed.insert(raw.to_vec(), parsed);
        Ok(durable)
    }
    #[cfg(test)]
    pub fn finish(self, project: &str, files: &BTreeMap<Vec<u8>, &'static str>) -> Analysis {
        let membership = files
            .keys()
            .map(|path| {
                (
                    path.clone(),
                    identity("dir", project, &code_map::area_key(path)),
                )
            })
            .collect();
        self.finish_membership(project, files, &membership)
    }
    pub fn finish_membership(
        self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> Analysis {
        self.finish_collecting(project, files, membership).0
    }

    /// `finish_membership`, with the imports that didn't resolve (LM3b: the
    /// code graph keeps them; everything else is unchanged).
    pub fn finish_collecting(
        mut self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (Analysis, Vec<Unresolved>) {
        let mut unresolved = Vec::new();
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        let mut count = 0;
        let mut evidence_bytes = 0;
        let parsed_files = std::mem::take(&mut self.parsed);
        let mut resolver = crate::web_resolve::Resolver::new(files, &parsed_files, self.deadline);
        if self.project_references {
            resolver = resolver.with_project_references();
        }
        // MS4 (as MS3's review): the strict rules first, with their own budget
        // and time, so an exact edge never waits on permissive work; then, in
        // the code graph's mode, a permissive resolver (its own work budget)
        // for what failed. What it proves by the strict rules alone stays
        // exact; a workspace fallback is likely.
        if self.permissive {
            resolver = resolver.remembering_workspaces();
        }
        let mut attempts = Vec::new();
        for (source, parsed) in &parsed_files {
            for import in &parsed.imports {
                if count >= RECORDS {
                    self.diagnostic_at(source, "dependency_record_budget");
                    continue;
                }
                count += 1; // Bound attempted references, including unresolved ones.
                let result = resolver.resolve(source, &import.specifier, &import.kind);
                attempts.push((source, import, result));
            }
        }
        if self.permissive {
            let mut loose = crate::web_resolve::Resolver::new(files, &parsed_files, self.deadline)
                .permissive()
                .remembering_workspaces();
            if self.project_references {
                loose = loose.with_project_references();
            }
            for (source, import, result) in attempts.iter_mut() {
                if result.is_err() {
                    match loose.resolve(source, &import.specifier, &import.kind) {
                        // N6: retain the final cause, not the strict pass's
                        // refusal to read a workspace config that we did read.
                        Err("web_resolution_budget") => {}
                        final_result => *result = final_result,
                    }
                }
            }
        }
        for (source, import, result) in attempts {
            {
                let resolved = match result {
                    Ok(target) => target,
                    Err(code) => {
                        self.diagnostic_at(source, code);
                        unresolved.push(Unresolved {
                            source: source.clone(),
                            line: import.location.line,
                            specifier: import.specifier.clone(),
                            kind: edge_kind(&import.kind).to_owned(),
                            code,
                        });
                        continue;
                    }
                };
                if resolved.resource || resolved.module_url {
                    self.diagnostic_at(source, "web_query_input_unverified");
                }
                let target = resolved.target;
                let kind = if resolved.module_url {
                    "module_url_reference"
                } else if resolved.resource {
                    "resource_input"
                } else {
                    edge_kind(&import.kind)
                };
                let source_area = membership[source].clone();
                let target_area = membership[&target].clone();
                let mut hash = Sha256::new();
                for field in [
                    b"import-v1".as_slice(),
                    kind.as_bytes(),
                    source_area.as_bytes(),
                    target_area.as_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let edge_id = format!("edge:{project}:{:x}", hash.finalize());
                let mut hash = Sha256::new();
                for field in [
                    b"evidence-v1".as_slice(),
                    project.as_bytes(),
                    source,
                    &target,
                    import.specifier.as_bytes(),
                    &(import.offset as u64).to_be_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let item = Evidence {
                    id: format!("evidence:{project}:{:x}", hash.finalize()),
                    source_file_id: identity("file", project, source),
                    source_location: import.location.clone(),
                    import_specifier: import.specifier.clone(),
                    target_file_id: identity("file", project, &target),
                    resolver_kind: resolved.resolver.into(),
                    target_location: None,
                    module_evidence_file_id: None,
                    target_module: None,
                    symbol_usr: None,
                    configuration_file_ids: (!resolved.proof.is_empty()).then(|| {
                        resolved
                            .proof
                            .iter()
                            .map(|raw| identity("file", project, raw))
                            .collect()
                    }),
                    specifier_suffix: resolved.suffix,
                    confidence: resolved
                        .resolver
                        .ends_with("_likely")
                        .then(|| "likely".to_owned()),
                };
                let size = serde_json::to_vec(&item)
                    .expect("Evidence serialization is infallible")
                    .len();
                if evidence_bytes + size > EVIDENCE_BYTES {
                    self.diagnostic_at(source, "dependency_evidence_budget");
                    continue;
                }
                evidence_bytes += size;
                evidence.entry(edge_id.clone()).or_default().push(item);
                endpoints.insert(edge_id, (source_area, target_area, kind));
            }
        }
        if self.candidates == 0 {
            self.diagnostic("dependency_analysis_unavailable");
        }
        let coverage = if self.candidates == 0 {
            "inventory_only"
        } else if self.diagnostics.is_empty() {
            "complete_for_supported_scope"
        } else {
            "partial"
        };
        let edges = evidence
            .iter()
            .map(|(id, items)| {
                let (source, target, kind) = &endpoints[id];
                Edge {
                    id: id.clone(),
                    source_area_id: source.clone(),
                    target_area_id: target.clone(),
                    kind,
                    evidence_count: items.len(),
                    evidence_sample: items.iter().take(3).cloned().collect(),
                }
            })
            .collect();
        let analysis = Analysis {
            observations: self.observations,
            coverage,
            diagnostics: self
                .diagnostics
                .into_iter()
                .map(|(code, count)| diagnostic(&code, count))
                .collect(),
            edges,
            evidence,
        };
        (analysis, unresolved)
    }
}

/// LM3b: an import that didn't resolve: its file, line, specifier, edge kind
/// (as `Edge.kind`) and the resolver's reason.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Unresolved {
    pub source: Vec<u8>,
    pub line: usize,
    pub specifier: String,
    pub kind: String,
    pub code: &'static str,
}

pub fn diagnostic(code: &str, count: usize) -> Diagnostic {
    let message = match code {
        "dependency_analysis_unavailable" => "No supported web source files; directory inventory remains available.",
        "unsupported_language_files" => "Files in unsupported languages are retained as inventory without dependency analysis.",
        "javascript_nonregular_files" => "Web source/configuration symlinks/gitlinks are retained but never parsed.",
        "javascript_file_budget" => "Web source exceeds the 1 MiB parsing budget; inventory fingerprint limits still apply.",
        "javascript_analysis_budget" => "Web source is outside the repository's analysis budget, so it is not read.",
        "javascript_scan_budget" => "Web parsing exceeds 32 MiB per scan; remaining files are inventory only.",
        "javascript_time_budget" => "Web parsing exhausted its 3-second scan or 100-ms file budget.",
        "javascript_node_budget" => "Web syntax traversal exceeds 200,000 nodes per file.",
        "dependency_record_budget" => "Dependency analysis exceeds 50,000 attempted records; additional references are omitted.",
        "dependency_evidence_budget" => "Dependency evidence exceeds 32 MiB per scan; additional references are omitted.",
        "dependency_overview_budget" => "Dependency edges exceed the overview byte budget; omitted edges require a narrower project.",
        "javascript_parse_errors" => "Invalid or unsupported web syntax; the entire affected file contributes no dependencies.",
        "javascript_invalid_utf8" => "Web source is not UTF-8; the affected file contributes no dependencies.",
        "dynamic_imports_unsupported" => "Dynamic imports, including literal targets, are unsupported.",
        "commonjs_unsupported" => "CommonJS forms outside direct top-level literal local require file inputs (including exports, nested/computed/optional and import assignments) are unsupported.",
        "commonjs_binding_unsupported" => "CommonJS inputs are withheld for this file because loader references/bindings, escaped identifiers, wrapper arguments, eval/with or module/await syntax make require ownership uncertain.",
        "commonjs_format_unsupported" => "CommonJS inputs require .cjs or a .js source whose nearest observed package type permits CommonJS; other source/module formats are withheld.",
        "commonjs_package_unsupported" => "CommonJS bare, private and package loading is outside the local file-input subset.",
        "commonjs_file_search_unsupported" => "A require target is absent from eligible inventory; Node extension searches and ignored candidates are not proven, so no alternative file is guessed.",
        "commonjs_directory_unsupported" => "CommonJS directory/package-main/index loading is outside the file-input subset.",
        "web_resolution_budget" => "Web resolution exceeded its shared time or two-million-operation budget; additional references are omitted.",
        "web_configuration_unavailable" => "A required configuration is absent, nonregular, malformed or exceeds its 64 KiB/depth/list limits. Configuration-dependent resolution is withheld.",
        "web_configuration_ambiguous" => "Multiple default web configurations apply at the same folder; no configuration is selected.",
        "web_configuration_unsupported" => "Configuration inheritance, project references, compiler options or scope patterns exceed the supported static subset. Configuration-dependent resolution is withheld.",
        "web_alias_ambiguous" => "Equally specific alias patterns conflict; no target is guessed.",
        "web_alias_unresolved" => "The selected alias has no supported target in the regular-file inventory.",
        "web_workspace_unsupported" => "Workspace membership exceeds the supported literal/glob subset or package budget.",
        "web_workspace_ambiguous" => "Multiple workspace packages declare the requested name; no package is selected.",
        "web_workspace_dependency_unsupported" => "Local workspace resolution needs an explicit workspace/file dependency or an exact matching package version; other dependency ranges remain unresolved.",
        "web_package_exports_unsupported" => "Package exports/imports are absent, blocked, conditional, patterned or otherwise outside the literal local subset; no entry point is guessed.",
        "web_directory_package_unsupported" => "Directory package entry-point resolution is unsupported; its index file is not guessed.",
        "web_query_input_unverified" => "Suffix imports identify literal local module/resource inputs; server responses and plugin output are not verified.",
        "web_external_resources" => "External/root-relative resources and fragment-only URLs are not mapped to repository files.",
        "web_literal_unsupported" => "A web reference is empty, oversized, templated or uses unsupported literal encoding.",
        "css_url_context_unsupported" => "CSS URLs outside supported imports or declarations are syntax observations without a resource dependency.",
        "html_base_unsupported" => "An HTML base element changes document URL resolution; this file's resource references are withheld.",
        "html_duplicate_attributes" => "An HTML element has duplicate attributes; its references are withheld.",
        "html_script_type_unsupported" => "An HTML script has an unsupported data/type declaration; no script dependency is inferred.",
        "html_inline_unsupported" => "Inline HTML script/style contents are not analyzed; external literal resources remain supported.",
        "html_srcset_unsupported" => "HTML srcset selection is unsupported and remains unresolved.",
        "css_import_unsupported" => "CSS import placement or target syntax is unsupported; no stylesheet target is inferred.",
        "css_computed_url_unsupported" => "A CSS URL is computed or unsupported; no literal resource target is inferred.",
        "import_attributes_unsupported" => "Import attributes are unsupported; the declaration contributes no dependency.",
        "import_string_unsupported" => "Import specifier is oversized or uses unsupported string escapes.",
        "unresolved_bare_imports" => "Bare/absolute package imports are unresolved; no cross-project relation is inferred.",
        "url_imports_unsupported" => "Unsupported URL suffix, percent/backslash decoding, control characters or trailing spaces prevent local resolution.",
        "relative_import_outside_root" => "Relative import leaves the registered project; no dependency is inferred.",
        "nonregular_import_targets" => "Import target is a symlink/gitlink; target contents are not followed.",
        "unresolved_relative_imports" => "No supported local import target exists in the tracked/nonignored inventory.",
        _ => "Unsupported dependency syntax or resolution.",
    };
    Diagnostic {
        code: code.into(),
        count,
        message: message.into(),
    }
}

#[cfg(test)]
fn parse(source: &[u8], deadline: Instant) -> Result<Parsed> {
    parse_language(
        b"file.js",
        source,
        deadline,
        Duration::from_millis(100),
        false,
    )
}
fn dialect(raw: &[u8]) -> &'static str {
    if raw.rsplit(|b| *b == b'/').next() == Some(b"package.json") {
        "package"
    } else if crate::web_resolve::metadata(raw) {
        "config"
    } else if raw.ends_with(b".tsx") {
        "tsx"
    } else if crate::web_resolve::typescript(raw) {
        "ts"
    } else if raw.ends_with(b".html") || raw.ends_with(b".htm") {
        "html"
    } else if raw.ends_with(b".css") {
        "css"
    } else {
        "js"
    }
}
fn type_only(node: tree_sitter::Node<'_>) -> bool {
    let mut c = node.walk();
    if node.children(&mut c).any(|n| n.kind() == "type") {
        return true;
    }
    let mut stack = vec![node];
    let mut bindings = 0;
    let mut typed = 0;
    while let Some(n) = stack.pop() {
        if matches!(n.kind(), "import_specifier" | "export_specifier") {
            bindings += 1;
            let mut c = n.walk();
            typed += usize::from(n.children(&mut c).any(|n| n.kind() == "type"));
        } else if matches!(
            n.kind(),
            "identifier" | "namespace_import" | "namespace_export"
        ) {
            return false;
        } else if n.kind() != "string" {
            let mut c = n.walk();
            stack.extend(n.named_children(&mut c));
        }
    }
    bindings > 0 && typed == bindings
}

fn edge_kind(kind: &str) -> &'static str {
    match kind {
        "commonjs_require" => "commonjs_require",
        "type_import" => "type_import",
        "dynamic_import" => "dynamic_import",
        "html_script" => "html_script",
        "html_stylesheet" => "html_stylesheet",
        "html_asset" => "html_asset",
        "css_import" => "css_import",
        "css_asset" => "css_asset",
        _ => "import",
    }
}
fn parse_language(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
    literal_dynamic_imports: bool,
) -> Result<Parsed> {
    let mut result = Parsed {
        cacheable: true,
        ..Parsed::default()
    };
    if std::str::from_utf8(source).is_err() {
        result.diagnostic("javascript_invalid_utf8");
        return Ok(result);
    }
    let mode = dialect(raw);
    if matches!(mode, "package" | "config") {
        result.config = crate::web_syntax::config(source, mode == "config");
        return Ok(result);
    }
    let mut parser = Parser::new();
    let language = match mode {
        "ts" => tree_sitter_typescript::LANGUAGE_TYPESCRIPT,
        "tsx" => tree_sitter_typescript::LANGUAGE_TSX,
        "html" => tree_sitter_html::LANGUAGE,
        "css" => tree_sitter_css::LANGUAGE,
        _ => tree_sitter_javascript::LANGUAGE,
    };
    parser.set_language(&language.into())?;
    let deadline = deadline.min(Instant::now() + file_time);
    let mut progress = |_: &tree_sitter::ParseState| {
        if Instant::now() >= deadline {
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let css_input = (mode == "css").then(|| crate::web_syntax::css_parser_source(source));
    let parser_source = css_input.as_deref().unwrap_or(source);
    let mut input = |offset: usize, _: tree_sitter::Point| &parser_source[offset..];
    let Some(tree) = parser.parse_with_options(
        &mut input,
        None,
        Some(ParseOptions::new().progress_callback(&mut progress)),
    ) else {
        result.cacheable = false;
        result.diagnostic("javascript_time_budget");
        return Ok(result);
    };
    if tree.root_node().has_error() {
        result.diagnostic("javascript_parse_errors");
        return Ok(result);
    }
    if mode == "html" {
        crate::web_syntax::html(tree.root_node(), source, &mut result, deadline);
        return Ok(result);
    }
    if mode == "css" {
        crate::web_syntax::css(tree.root_node(), source, &mut result, deadline);
        return Ok(result);
    }
    let lines = line_starts(source);
    let mut cursor = tree.walk();
    let mut nodes = 0;
    let mut commonjs = vec![];
    let mut uncertain_loader = false;
    loop {
        nodes += 1;
        if nodes > 200_000 {
            result.imports.clear();
            result.diagnostic("javascript_node_budget");
            return Ok(result);
        }
        if nodes % 256 == 0 && Instant::now() >= deadline {
            result.imports.clear();
            result.cacheable = false;
            result.diagnostic("javascript_time_budget");
            return Ok(result);
        }
        let node = cursor.node();
        // Deliberately conservative file-wide binding exclusion. A nested
        // binding may omit an unrelated call, but never turns that binding into
        // evidence for Node's loader. Strings/comments are separate AST nodes.
        if matches!(
            node.kind(),
            "with_statement" | "await_expression" | "meta_property"
        ) || (matches!(
            node.kind(),
            "identifier"
                | "property_identifier"
                | "shorthand_property_identifier"
                | "shorthand_property_identifier_pattern"
        ) && node.utf8_text(source).unwrap_or("").contains('\\'))
            || (matches!(
                node.kind(),
                "identifier"
                    | "shorthand_property_identifier"
                    | "shorthand_property_identifier_pattern"
            ) && matches!(node.utf8_text(source).ok(), Some("eval" | "arguments")))
        {
            uncertain_loader = true;
        }
        if matches!(
            node.kind(),
            "identifier"
                | "property_identifier"
                | "shorthand_property_identifier"
                | "shorthand_property_identifier_pattern"
        ) && node.utf8_text(source).ok() == Some("require")
            && !node.parent().is_some_and(|p| {
                p.kind() == "call_expression"
                    && p.child_by_field_name("function")
                        .is_some_and(|f| f.id() == node.id())
            })
        {
            uncertain_loader = true;
        }
        match node.kind() {
            "import_statement" | "export_statement" => {
                uncertain_loader = true;
                let mut direct = node.walk();
                if node.children(&mut direct).any(|n| n.kind() == "=") {
                    result.diagnostic("commonjs_unsupported");
                }
                // The grammar accepts these inside statement blocks; modules do not.
                if node
                    .parent()
                    .is_none_or(|parent| parent.kind() != "program")
                {
                    result.imports.clear();
                    result.diagnostic("javascript_parse_errors");
                    return Ok(result);
                }
                if let Some(specifier) = node.child_by_field_name("source") {
                    let mut children = node.walk();
                    if node
                        .named_children(&mut children)
                        .any(|n| n.kind() == "import_attribute")
                    {
                        result.diagnostic("import_attributes_unsupported");
                    } else if result.imports.len() >= RECORDS {
                        result.diagnostic("dependency_record_budget");
                    } else if let Some(text) =
                        decode_string(specifier.utf8_text(source).unwrap_or(""))
                    {
                        let offset = specifier.start_byte();
                        let line = lines.partition_point(|start| *start <= offset);
                        result.imports.push(Import {
                            specifier: text,
                            kind: if type_only(node) {
                                "type_import"
                            } else {
                                "import"
                            }
                            .into(),
                            offset,
                            location: Location {
                                line,
                                column: offset - lines[line - 1] + 1,
                            },
                        });
                    } else {
                        result.diagnostic("import_string_unsupported");
                    }
                }
            }
            "call_expression" => {
                if let Some(function) = node.child_by_field_name("function") {
                    if function.kind() == "import" {
                        // SM24: one literal specifier (a string, or a template
                        // with no substitution) is an import for the map; any
                        // other form stays unsupported.
                        let literal = literal_dynamic_imports
                            .then(|| node.child_by_field_name("arguments"))
                            .flatten()
                            .and_then(|arguments| {
                                let mut c = arguments.walk();
                                // Comments (`/* webpackChunkName: … */`, `/* @vite-ignore */`)
                                // aren't arguments.
                                let list: Vec<_> = arguments
                                    .named_children(&mut c)
                                    .filter(|n| n.kind() != "comment")
                                    .collect();
                                let only = (list.len() == 1).then(|| list[0])?;
                                let mut c = only.walk();
                                let plain = only.kind() == "string"
                                    || (only.kind() == "template_string"
                                        && !only
                                            .named_children(&mut c)
                                            .any(|n| n.kind() == "template_substitution"));
                                let text = only.utf8_text(source).ok()?;
                                plain
                                    .then(|| {
                                        if only.kind() == "template_string" {
                                            text.strip_prefix('`')
                                                .and_then(|t| t.strip_suffix('`'))
                                                .filter(|t| !t.contains('\\'))
                                                .map(str::to_owned)
                                        } else {
                                            decode_string(text)
                                        }
                                    })
                                    .flatten()
                                    .map(|value| (value, only.start_byte()))
                            });
                        match literal {
                            Some((specifier, offset)) if result.imports.len() < RECORDS => {
                                let line = lines.partition_point(|start| *start <= offset);
                                result.imports.push(Import {
                                    specifier,
                                    kind: "dynamic_import".into(),
                                    offset,
                                    location: Location {
                                        line,
                                        column: offset - lines[line - 1] + 1,
                                    },
                                });
                            }
                            Some(_) => result.diagnostic("dependency_record_budget"),
                            None => result.diagnostic("dynamic_imports_unsupported"),
                        }
                    }
                    if function.kind() == "identifier"
                        && function.utf8_text(source).ok() == Some("require")
                    {
                        if let Some(import) = commonjs_call(node, source, &lines) {
                            if commonjs.len() < RECORDS {
                                commonjs.push(import);
                            } else {
                                result.diagnostic("dependency_record_budget");
                            }
                        } else {
                            result.diagnostic("commonjs_unsupported");
                        }
                    }
                }
            }
            "member_expression" | "subscript_expression" => {
                if let Some(object) = node.child_by_field_name("object") {
                    if object.kind() == "identifier"
                        && matches!(
                            object.utf8_text(source).ok(),
                            Some("module" | "exports" | "require")
                        )
                    {
                        result.diagnostic("commonjs_unsupported");
                    }
                }
            }
            "import_require_clause" => result.diagnostic("commonjs_unsupported"),
            _ => {}
        }
        if cursor.goto_first_child() {
            continue;
        }
        loop {
            if cursor.goto_next_sibling() {
                break;
            }
            if !cursor.goto_parent() {
                if !commonjs.is_empty() {
                    let code = if uncertain_loader {
                        Some("commonjs_binding_unsupported")
                    } else {
                        None
                    };
                    if let Some(code) = code {
                        *result.diagnostics.entry(code.into()).or_default() += commonjs.len();
                    } else {
                        // Parse-cache identity is content plus grammar, so all
                        // JavaScript extensions must retain the same syntax.
                        // Source-format eligibility belongs to the resolver.
                        let allowed = commonjs.len().min(RECORDS - result.imports.len());
                        if allowed < commonjs.len() {
                            result.diagnostic("dependency_record_budget");
                        }
                        result.imports.extend(commonjs.into_iter().take(allowed));
                        result.imports.sort_by_key(|i| i.offset);
                    }
                }
                return Ok(result);
            }
        }
    }
}

fn commonjs_call(node: tree_sitter::Node<'_>, source: &[u8], lines: &[usize]) -> Option<Import> {
    let mut c = node.walk();
    if node
        .children(&mut c)
        .any(|n| matches!(n.kind(), "optional_chain" | "type_arguments"))
    {
        return None;
    }
    let parent = node.parent()?;
    let statement = match parent.kind() {
        "expression_statement" => parent,
        "variable_declarator" if parent.child_by_field_name("value")?.id() == node.id() => {
            let declaration = parent.parent()?;
            if !matches!(
                declaration.kind(),
                "lexical_declaration" | "variable_declaration"
            ) {
                return None;
            }
            declaration
        }
        _ => return None,
    };
    if statement.parent()?.kind() != "program" {
        return None;
    }
    let args = node.child_by_field_name("arguments")?;
    let mut c = args.walk();
    let mut args = args
        .named_children(&mut c)
        .filter(|n| n.kind() != "comment");
    let string = args.next()?;
    if string.kind() != "string" || args.next().is_some() {
        return None;
    }
    let specifier = decode_string(string.utf8_text(source).ok()?)?;
    if specifier.is_empty() || specifier.len() > 4096 {
        return None;
    }
    let offset = string.start_byte();
    let line = lines.partition_point(|s| *s <= offset);
    Some(Import {
        specifier,
        kind: "commonjs_require".into(),
        offset,
        location: Location {
            line,
            column: offset - lines[line - 1] + 1,
        },
    })
}

pub fn line_starts(source: &[u8]) -> Vec<usize> {
    let mut starts = vec![0];
    let mut offset = 0;
    while offset < source.len() {
        let width = match source[offset] {
            b'\r' if source.get(offset + 1) == Some(&b'\n') => 2,
            b'\r' | b'\n' => 1,
            0xe2 if source.get(offset + 1) == Some(&0x80)
                && matches!(source.get(offset + 2), Some(0xa8 | 0xa9)) =>
            {
                3
            }
            _ => {
                offset += 1;
                continue;
            }
        };
        offset += width;
        starts.push(offset);
    }
    starts
}

#[cfg(test)]
fn resolve(source: &[u8], specifier: &str) -> std::result::Result<Vec<u8>, &'static str> {
    if !(specifier.starts_with("./") || specifier.starts_with("../")) {
        return Err("unresolved_bare_imports");
    }
    if specifier.ends_with('/') || matches!(specifier.rsplit('/').next(), Some("." | "..")) {
        return Err("unresolved_relative_imports");
    }
    if specifier.contains(['?', '#', '%', '\\'])
        || specifier.ends_with(' ')
        || specifier.bytes().any(|b| b <= 0x1f || b == 0x7f)
    {
        return Err("url_imports_unsupported");
    }
    let mut parts: Vec<&[u8]> = source.split(|b| *b == b'/').collect();
    parts.pop();
    for part in specifier.as_bytes().split(|b| *b == b'/') {
        match part {
            b"" | b"." => {}
            b".." => {
                if parts.pop().is_none() {
                    return Err("relative_import_outside_root");
                }
            }
            _ => {
                if part.contains(&0) {
                    return Err("import_string_unsupported");
                }
                parts.push(part);
            }
        }
    }
    Ok(parts.join(&b'/'))
}

/// Decode a validated JS string token, never evaluate it. Lone UTF-16 surrogates
/// and legacy octal escapes remain explicitly unsupported.
fn decode_string(token: &str) -> Option<String> {
    if token.len() < 2 || token.len() > 4096 {
        return None;
    }
    let quote = token.as_bytes()[0];
    if !matches!(quote, b'\'' | b'"') || token.as_bytes().last() != Some(&quote) {
        return None;
    }
    let mut chars = token[1..token.len() - 1].chars().peekable();
    let mut value = String::new();
    while let Some(c) = chars.next() {
        if c != '\\' {
            value.push(c);
            continue;
        }
        match chars.next()? {
            'n' => value.push('\n'),
            'r' => value.push('\r'),
            't' => value.push('\t'),
            'b' => value.push('\u{8}'),
            'f' => value.push('\u{c}'),
            'v' => value.push('\u{b}'),
            '\n' | '\u{2028}' | '\u{2029}' => {}
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next();
                }
            }
            '0' if !chars.peek().is_some_and(char::is_ascii_digit) => value.push('\0'),
            '0'..='9' => return None,
            escape @ ('x' | 'u') => {
                let mut code = 0u32;
                let braced = escape == 'u' && chars.peek() == Some(&'{');
                if braced {
                    chars.next();
                    let mut digits = 0;
                    loop {
                        let c = chars.next()?;
                        if c == '}' {
                            if digits == 0 {
                                return None;
                            }
                            break;
                        }
                        digits += 1;
                        if digits > 6 {
                            return None;
                        }
                        code = code * 16 + c.to_digit(16)?;
                    }
                } else {
                    for _ in 0..if escape == 'x' { 2 } else { 4 } {
                        code = code * 16 + chars.next()?.to_digit(16)?;
                    }
                }
                if (0xd800..=0xdbff).contains(&code) && escape == 'u' && !braced {
                    if chars.next()? != '\\' || chars.next()? != 'u' {
                        return None;
                    }
                    let mut low = 0;
                    for _ in 0..4 {
                        low = low * 16 + chars.next()?.to_digit(16)?;
                    }
                    if !(0xdc00..=0xdfff).contains(&low) {
                        return None;
                    }
                    code = 0x10000 + ((code - 0xd800) << 10) + low - 0xdc00;
                }
                value.push(char::from_u32(code)?);
            }
            c => value.push(c),
        }
    }
    Some(value)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    /// MS4: `(source, target, confidence)` of every resolved import.
    fn workspace_edges(
        permissive: bool,
        sources: &[(&str, &str)],
    ) -> BTreeSet<(String, String, String)> {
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
                    // The fingerprint keys a parse cache every test shares: the content.
                    &[path.as_bytes(), b"\0", text.as_bytes()].concat(),
                    Some(text.as_bytes()),
                )
                .unwrap();
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let analysis = analyzer.finish("p", &files);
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
                workspace_edges(false, sources),
                "exact edges are the architecture rules'"
            );
        }
        found
    }

    #[test]
    fn inferred_module_resolution_recovers_paths_base_url_and_dotted_imports_as_likely() {
        for config_name in ["tsconfig.json", "jsconfig.json"] {
            let sources = [
                (
                    config_name,
                    r#"{"compilerOptions":{"module":"commonjs","baseUrl":".","paths":{"@/*":["src/*"]}}}"#,
                ),
                ("a.ts", "import '@/service.worker';"),
                ("b.ts", "import 'src/service.worker';"),
                ("c.ts", "import './src/service.worker';"),
                ("src/service.worker.ts", "export const x = 1;"),
            ];
            let found = workspace_edges(true, &sources);
            assert_eq!(
                found,
                ["a.ts", "b.ts", "c.ts"]
                    .into_iter()
                    .map(|p| (p.into(), "src/service.worker.ts".into(), "likely".into()))
                    .collect()
            );
            assert!(workspace_edges(false, &sources).is_empty());
        }
    }

    #[test]
    fn excluded_importer_uses_nearest_config_only_as_likely() {
        let sources = [
            (
                "tsconfig.json",
                r#"{"compilerOptions":{"moduleResolution":"bundler","paths":{"@/*":["src/*"]}},"include":["src"],"exclude":["tests"]}"#,
            ),
            ("tests/a.ts", "import '@/b';"),
            ("src/b.ts", "export const b = 1;"),
        ];
        assert_eq!(
            workspace_edges(true, &sources),
            BTreeSet::from([("tests/a.ts".into(), "src/b.ts".into(), "likely".into())])
        );
        assert!(workspace_edges(false, &sources).is_empty());
    }

    #[test]
    fn inferred_configuration_does_not_choose_ambiguous_aliases_or_missing_files() {
        let sources = [
            (
                "tsconfig.json",
                r#"{"compilerOptions":{"paths":{"@/*y":["src/a"],"@/*xy":["src/b"]}}}"#,
            ),
            ("a.ts", "import '@/xy'; import '@/missing'; import 'react';"),
            ("src/a.ts", "export const a = 1;"),
            ("src/b.ts", "export const b = 1;"),
        ];
        // Both patterns have the same prefix length: no arbitrary winner.
        assert!(workspace_edges(true, &sources).is_empty());
    }

    #[test]
    fn failed_workspace_fallback_reports_its_actual_cause() {
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut analyzer = Analyzer::for_codegraph(deadline, Duration::from_secs(2));
        let sources = [
            ("packages/config/package.json", r#"{"name":"@acme/config"}"#),
            (
                "packages/config/base.json",
                r#"{"compilerOptions":{"moduleResolution":"bundler"}}"#,
            ),
            (
                "app/tsconfig.json",
                r#"{"extends":"@acme/config/base.json"}"#,
            ),
            ("app/a.ts", "import 'react'; import './missing';"),
        ];
        let mut files = BTreeMap::new();
        for (path, text) in sources {
            analyzer
                .observe(
                    path.as_bytes(),
                    "regular",
                    text.as_bytes(),
                    Some(text.as_bytes()),
                )
                .unwrap();
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let (_, unresolved) = analyzer.finish_collecting("p", &files, &BTreeMap::new());
        let reasons: BTreeSet<_> = unresolved
            .iter()
            .map(|u| (u.specifier.as_str(), u.code))
            .collect();
        assert_eq!(
            reasons,
            BTreeSet::from([
                ("react", "unresolved_bare_imports"),
                ("./missing", "unresolved_relative_imports")
            ])
        );
    }

    #[test]
    fn workspace_packages_resolve_by_name_as_likely() {
        let sources = [
            ("package.json", r#"{"private": true, "workspaces": ["apps/*", "packages/*"]}"#),
            ("apps/web/package.json", r#"{"name": "web", "dependencies": {"@acme/lib": "*", "@acme/ui": "*"}}"#),
            ("apps/web/tsconfig.json", r#"{"compilerOptions": {"moduleResolution": "bundler"}}"#),
            ("apps/web/a.ts", "import { x } from '@acme/lib/util';\nimport y from '@acme/lib';\nimport { b } from '@acme/ui';\nimport r from 'react';\n"),
            ("packages/lib/package.json", r#"{"name": "@acme/lib"}"#),
            ("packages/lib/util.ts", "export const x = 1;\n"),
            ("packages/lib/index.ts", "export default 1;\n"),
            ("packages/ui/package.json", r#"{"name": "@acme/ui", "exports": {".": {"types": "./src/index.ts", "default": "./dist/index.js"}}}"#),
            ("packages/ui/src/index.ts", "export const b = 1;\n"),
        ];
        let found = workspace_edges(true, &sources);
        for target in [
            "packages/lib/util.ts",
            "packages/lib/index.ts",
            "packages/ui/src/index.ts",
        ] {
            assert!(
                found.contains(&("apps/web/a.ts".into(), target.into(), "likely".into())),
                "{target}: {found:?}"
            );
        }
        assert_eq!(found.len(), 3, "react is no workspace member: {found:?}");
    }

    #[test]
    fn a_loose_configuration_that_doesn_t_apply_still_makes_edges_likely() {
        // MS4 review: its inherited `include` decides; the strict rules
        // refuse the file.
        let sources = [
            (
                "package.json",
                r#"{"workspaces": ["apps/*", "packages/*"]}"#,
            ),
            (
                "packages/tsconfig/package.json",
                r#"{"name": "@acme/tsconfig"}"#,
            ),
            (
                "packages/tsconfig/base.json",
                r#"{"compilerOptions": {"moduleResolution": "bundler"}, "include": ["src"]}"#,
            ),
            ("apps/web/package.json", r#"{"name": "web"}"#),
            (
                "apps/web/tsconfig.json",
                r#"{"extends": "@acme/tsconfig/base.json"}"#,
            ),
            ("apps/web/a.ts", "import './b.ts';\n"),
            ("apps/web/b.ts", "export const b = 1;\n"),
        ];
        let found = workspace_edges(true, &sources);
        assert!(found.iter().all(|e| e.2 == "likely"), "{found:?}");
    }

    #[test]
    fn two_members_with_one_name_are_never_chosen() {
        let sources = [
            ("package.json", r#"{"workspaces": ["packages/*"]}"#),
            ("packages/a/package.json", r#"{"name": "dup"}"#),
            ("packages/a/index.ts", "export const a = 1;\n"),
            ("packages/b/package.json", r#"{"name": "dup"}"#),
            ("packages/b/index.ts", "export const b = 1;\n"),
            ("packages/c/package.json", r#"{"name": "c"}"#),
            ("packages/c/use.ts", "import { a } from 'dup';\n"),
        ];
        assert!(workspace_edges(true, &sources).is_empty());
    }
    fn parsed(source: &str) -> Parsed {
        parse(source.as_bytes(), Instant::now() + Duration::from_secs(1)).unwrap()
    }

    #[test]
    fn syntax_extracts_static_sources_and_ignores_comments_strings_regex_and_templates() {
        let source = r#"// import './fake.js';
const s = "import './string.js'";
const t = `export * from './template.js'`;
const r = /import '.\/regex.js'/;
import './side.js';
import {x} from '../lib/x.mjs';
export * from '../lib/x.mjs';
export {x as y} from '../lib/x.mjs';"#;
        let result = parsed(source);
        assert!(result.diagnostics.is_empty());
        assert_eq!(result.imports.len(), 4);
        assert_eq!(result.imports[0].location.line, 5);
        assert_eq!(result.imports[1].specifier, "../lib/x.mjs");
    }
    #[test]
    fn invalid_syntax_is_withheld_and_jsx_keeps_literal_imports() {
        let invalid = parsed("import './real.js'; const = ;");
        assert!(invalid.imports.is_empty());
        assert_eq!(invalid.diagnostics["javascript_parse_errors"], 1);
        let jsx = parsed("import './real.js'; const x = <View/>;");
        assert_eq!(jsx.imports.len(), 1);
        assert!(jsx.diagnostics.is_empty());
    }
    #[test]
    fn resolver_is_exact_root_relative_and_never_guesses_or_decodes_urls() {
        assert_eq!(
            resolve(b"src/client/app.js", "../lib/./x.js").unwrap(),
            b"src/lib/x.js"
        );
        assert_eq!(
            resolve(b"src/app.js", "./without-extension").unwrap(),
            b"src/without-extension"
        );
        assert_eq!(
            resolve(b"app.js", "../outside.js"),
            Err("relative_import_outside_root")
        );
        assert_eq!(
            resolve(b"app.js", "package"),
            Err("unresolved_bare_imports")
        );
        for url in ["./x.js?raw", "./x.js#anchor", "./x%20y.js", "./x\\y.js"] {
            assert_eq!(resolve(b"app.js", url), Err("url_imports_unsupported"));
        }
        assert_eq!(decode_string(r#"'./\x78\u002e\u{6a}s'"#).unwrap(), "./x.js");
        assert!(decode_string(r#"'./\uD800.js'"#).is_none());
        assert!(decode_string(r#"'./\1.js'"#).is_none());
        assert_eq!(decode_string(r#"'./\uD83D\uDE00.js'"#).unwrap(), "./😀.js");
        assert_eq!(decode_string("'./x\\\u{2028}.js'").unwrap(), "./x.js");
    }
    #[test]
    fn cache_is_content_and_settings_keyed_bounded_and_reused_without_resolution() {
        let source = b"import './target.js';";
        let fingerprint = Sha256::digest(source);
        let mut first = Analyzer::new(Instant::now() + Duration::from_secs(1));
        first
            .observe(b"app.js", "regular", &fingerprint, Some(source))
            .unwrap();
        let observed = first.parsed[b"app.js".as_slice()].clone();
        let mut second = Analyzer::new(Instant::now() + Duration::from_secs(1));
        second
            .observe(b"app.js", "regular", &fingerprint, Some(source))
            .unwrap();
        assert!(Arc::ptr_eq(&observed, &second.parsed[b"app.js".as_slice()]));
        let files = BTreeMap::from([
            (b"app.js".to_vec(), "regular"),
            (b"target.js".to_vec(), "regular"),
        ]);
        assert_eq!(first.finish("p", &files).edges.len(), 1);
        assert!(second.finish("p", &BTreeMap::new()).edges.is_empty());
        assert_ne!(parse_key(&fingerprint), parse_key(b"new content"));
        let mut cache = Cache::default();
        for n in 0..(CACHE_ENTRIES + 2) {
            let key = parse_key(&n.to_be_bytes());
            cache.insert(key, observed.clone(), CACHE_BYTES / 2);
        }
        assert_eq!(cache.entries.len(), 2);
        assert!(cache.bytes <= CACHE_BYTES);
    }
    #[test]
    fn source_record_and_deadline_budgets_return_partial_coverage() {
        let source = b"import './target.js';";
        let fingerprint = Sha256::digest(source);
        let files = BTreeMap::from([(b"target.js".to_vec(), "regular")]);
        let mut analyzer = Analyzer::new(Instant::now() + Duration::from_secs(1));
        analyzer.remaining = 0;
        analyzer
            .observe(b"app.js", "regular", &fingerprint, Some(source))
            .unwrap();
        assert_eq!(analyzer.finish("p", &files).coverage, "partial");
        let mut analyzer = Analyzer::new(Instant::now() + Duration::from_secs(1));
        analyzer.records_remaining = 0;
        analyzer
            .observe(b"app.js", "regular", &fingerprint, Some(source))
            .unwrap();
        let result = analyzer.finish("p", &files);
        assert!(result.edges.is_empty());
        assert!(result
            .diagnostics
            .iter()
            .any(|d| d.code == "dependency_record_budget"));
        let mut analyzer = Analyzer::new(Instant::now());
        analyzer
            .observe(b"app.js", "regular", &fingerprint, Some(source))
            .unwrap();
        assert!(analyzer
            .finish("p", &files)
            .diagnostics
            .iter()
            .any(|d| d.code == "javascript_time_budget"));
    }

    #[test]
    fn concurrent_cache_insertions_share_the_canonical_result() {
        let cache = Arc::new(Mutex::new(Cache::default()));
        let barrier = Arc::new(std::sync::Barrier::new(2));
        let workers: Vec<_> = (0..2)
            .map(|_| {
                let cache = cache.clone();
                let barrier = barrier.clone();
                std::thread::spawn(move || {
                    let parsed = Arc::new(Parsed::default());
                    barrier.wait();
                    cache.lock().unwrap().insert([0; 32], parsed, 512)
                })
            })
            .collect();
        let results: Vec<_> = workers
            .into_iter()
            .map(|worker| worker.join().unwrap())
            .collect();
        assert!(Arc::ptr_eq(&results[0], &results[1]));
        assert_eq!(cache.lock().unwrap().entries.len(), 1);
    }
}

#[cfg(test)]
mod literal_dynamic_tests {
    use super::*;

    #[test]
    fn the_map_follows_literal_dynamic_imports_and_the_legacy_graph_does_not() {
        let source = b"const a = await import(\"./a.js?v=3\");\nconst b = await import(`./b.js`);\nconst c = await import(`./${name}.js`);\nconst d = await import(path);\nconst e = await import('./e.js', { with: { type: 'json' } });\n";
        let deadline = Instant::now() + Duration::from_secs(5);
        let map =
            parse_language(b"menu.js", source, deadline, Duration::from_secs(1), true).unwrap();
        let found: Vec<(&str, &str, usize)> = map
            .imports
            .iter()
            .map(|i| (i.specifier.as_str(), i.kind.as_str(), i.location.line))
            .collect();
        assert_eq!(
            found,
            [
                ("./a.js?v=3", "dynamic_import", 1),
                ("./b.js", "dynamic_import", 2)
            ]
        );
        // A substitution, a variable or options aren't literal imports.
        assert_eq!(map.diagnostics.get("dynamic_imports_unsupported"), Some(&3));
        let legacy =
            parse_language(b"menu.js", source, deadline, Duration::from_secs(1), false).unwrap();
        assert!(legacy.imports.is_empty());
        assert_eq!(
            legacy.diagnostics.get("dynamic_imports_unsupported"),
            Some(&5)
        );
    }

    #[test]
    fn comments_in_a_dynamic_import_are_not_arguments() {
        let source = b"const a = import(/* webpackChunkName: \"a\" */ './a.js');\nconst b = import('./b.js' /* c */);\nconst c = import(/* @vite-ignore */ `./c.js`);\n";
        let deadline = Instant::now() + Duration::from_secs(5);
        let map = parse_language(b"m.js", source, deadline, Duration::from_secs(1), true).unwrap();
        let found: Vec<&str> = map.imports.iter().map(|i| i.specifier.as_str()).collect();
        assert_eq!(found, ["./a.js", "./b.js", "./c.js"]);
        assert_eq!(map.diagnostics.get("dynamic_imports_unsupported"), None);
    }
}
