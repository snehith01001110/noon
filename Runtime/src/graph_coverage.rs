//! Generation-bound coverage of observed files, never inferred architecture.
use crate::{graph, js_index};
use anyhow::Result;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::Serialize;
use std::{
    collections::{BTreeMap, BTreeSet},
    time::Instant,
};

pub const VERSION: u32 = 1;
pub const SETTINGS: &str = "observed-scope-v5/rust-local-inputs-and-omissions";
const REPORT_BYTES: usize = 64 * 1024;
const SCOPES: usize = 256;
const ISSUES: usize = 32;

pub fn compatible(report: &serde_json::Value) -> bool {
    report["version"].as_u64() == Some(u64::from(VERSION))
        && report["settings"].as_str() == Some(SETTINGS)
}

/// Sidecar attribution never changes adapter decisions or aggregate diagnostics.
#[derive(Default)]
pub struct Observations {
    pub paths: BTreeMap<Vec<u8>, BTreeMap<String, usize>>,
    pub incomplete: bool,
    bytes: usize,
}
impl Observations {
    pub fn record(&mut self, raw: &[u8], code: &str, count: usize) {
        if !self.paths.contains_key(raw) {
            if self.paths.len() >= 4096 || self.bytes + raw.len() + 128 > 1024 * 1024 {
                self.incomplete = true;
                return;
            }
            self.bytes += raw.len() + 128;
        }
        let codes = self.paths.entry(raw.to_vec()).or_default();
        if !codes.contains_key(code) {
            if codes.len() >= ISSUES || self.bytes + code.len() + 32 > 1024 * 1024 {
                self.incomplete = true;
                return;
            }
            self.bytes += code.len() + 32;
        }
        let value = codes.entry(code.into()).or_default();
        *value = value.saturating_add(count);
    }
}

#[derive(Serialize)]
pub struct Report {
    pub version: u32,
    pub settings: &'static str,
    pub revision: String,
    pub file_count: usize,
    pub omitted_file_count: usize,
    pub truncated: bool,
    pub diagnostic_attribution_incomplete: bool,
    pub scopes: Vec<Scope>,
}
#[derive(Serialize)]
pub struct Scope {
    pub id: String,
    pub path: String,
    pub configuration_file_ids: Vec<String>,
    pub configuration_samples_truncated: bool,
    pub languages: Vec<Language>,
}
#[derive(Serialize)]
pub struct Language {
    pub id: &'static str,
    pub name: &'static str,
    pub status: &'static str,
    pub supported_scope: &'static str,
    pub file_count: usize,
    pub nonregular_count: usize,
    pub verified_reference_count: usize,
    pub diagnostics: Vec<Issue>,
    #[serde(skip)]
    syntax_supported: bool,
}
impl Language {
    fn add_reference(&mut self) {
        self.verified_reference_count += 1;
        // Explicitly attached compiler evidence can include configuration source.
        self.status = "partial";
    }
}
#[derive(Serialize)]
pub struct Issue {
    pub code: String,
    pub count: usize,
    pub category: &'static str,
    pub message: String,
}

fn parent(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map(|i| &raw[..i])
        .unwrap_or(b"")
}
fn basename(raw: &[u8]) -> &[u8] {
    raw.rsplit(|b| *b == b'/').next().unwrap_or(raw)
}
// Attribution uses the retained inventory's identities, without imposing the
// shorter path limit used by configuration edits.
fn source_path(
    project: &str,
    id: &str,
    files: &BTreeMap<Vec<u8>, &'static str>,
) -> Option<Vec<u8>> {
    let raw = URL_SAFE_NO_PAD
        .decode(id.strip_prefix(&format!("file:{project}:"))?)
        .ok()?;
    files.contains_key(&raw).then_some(raw)
}
pub fn configuration(raw: &[u8]) -> bool {
    crate::swift_index::manifest(raw)
        || matches!(
            basename(raw),
            b"package.json"
                | b"pyproject.toml"
                | b"setup.py"
                | b"setup.cfg"
                | b"Cargo.toml"
                | b"go.mod"
                | b"go.work"
                | b"project.pbxproj"
                | b"pom.xml"
                | b"build.gradle"
                | b"build.gradle.kts"
                | b"settings.gradle"
                | b"settings.gradle.kts"
                | b"tsconfig.json"
                | b"jsconfig.json"
        )
        || raw.ends_with(b".csproj")
        || raw.ends_with(b".fsproj")
        || raw.ends_with(b".sln")
}
fn root_for<'a>(raw: &[u8], roots: &'a BTreeSet<Vec<u8>>) -> &'a [u8] {
    let mut directory = parent(raw);
    loop {
        if let Some(root) = roots.get(directory) {
            return root;
        }
        if directory.is_empty() {
            return b"";
        }
        directory = parent(directory);
    }
}

fn language(raw: &[u8]) -> (&'static str, &'static str, bool, &'static str) {
    // setup.py is both an observed configuration boundary and analyzed Python.
    if configuration(raw) && basename(raw) != b"setup.py" {
        return ("configuration", "Project configuration", false, "Observed configuration files describe structure; they do not establish built targets or runtime dependencies.");
    }
    let mut parts = basename(raw).rsplitn(2, |b| *b == b'.');
    let suffix = parts.next().unwrap_or_default();
    let ext = if parts.next().is_some() { suffix } else { b"" };
    match ext {
        b"js" | b"jsx" | b"mjs" | b"cjs" => ("javascript", "JavaScript", true, "Literal top-level ES imports/re-exports and direct top-level CommonJS inputs to exact local files in .cjs or observed non-module .js. Other CommonJS forms, dynamic loading and unsupported configuration remain omissions."),
        b"ts" | b"tsx" | b"mts" | b"cts" => ("typescript", "TypeScript", true, "Literal ES/type imports with supported static aliases and local workspace exports. Framework conventions, dynamic/conditional resolution and other configuration are incomplete."),
        b"html" | b"htm" => ("html", "HTML", true, "Literal external scripts, stylesheets and resource URLs. Inline code, base changes and computed resource selection are incomplete."),
        b"css" => ("css", "CSS", true, "Literal stylesheet imports and resource URLs; computed URLs remain unsupported."),
        b"py" => ("python", "Python", true, "Unconditional module-level imports to exact local regular packages/modules under supported configuration. Namespace/dynamic/conditional imports and symbol bindings are incomplete."),
        b"swift" => ("swift", "Swift", true, "Selected explicit nominal type references with observed target membership. Member/inferred/macro resolution remains incomplete; existing compiler evidence is opt-in."),
        b"go" => ("go", "Go", true, crate::go_index::SCOPE),
        b"rs" => ("rust", "Rust", true, crate::rust_index::SCOPE),
        b"java" => ("java", "Java", false, "Java source and build-system relationships are not analyzed."),
        b"kt" | b"kts" => ("kotlin", "Kotlin", false, "Kotlin source and Gradle relationships are not analyzed."),
        b"cs" => ("csharp", "C#", false, "C# source/project relationships are not analyzed."),
        b"fs" | b"fsx" => ("fsharp", "F# files", false, "Files identified by extension; F# source/project relationships are not analyzed."),
        b"c" | b"cc" | b"cpp" | b"cxx" | b"h" | b"hpp" | b"hxx" => ("c_cpp", "C/C++", false, "Includes, macros and build/compile-command resolution are not analyzed."),
        b"m" | b"mm" => ("objective_c", "Objective-C files", false, "Files identified by extension; Objective-C relationships are not analyzed."),
        b"rb" => ("ruby", "Ruby", false, "Ruby loading relationships are not analyzed."),
        b"php" => ("php", "PHP", false, "PHP imports and autoload relationships are not analyzed."),
        b"sql" => ("sql", "SQL", false, "SQL object, query and migration relationships are not analyzed."),
        b"ipynb" => ("notebook", "Notebooks", false, "Notebook cells and execution order are not analyzed."),
        b"tf" | b"tfvars" | b"yaml" | b"yml" => ("infrastructure", "Infrastructure/configuration files", false, "Files identified by extension; configured service, deployment and infrastructure relationships are not analyzed."),
        b"vue" | b"svelte" => ("components", "Vue/Svelte files", false, "Component files are retained without framework dependency analysis."),
        b"pyi" => ("python_stubs", "Python stubs", false, "Stub relationships are not analyzed."),
        b"md" | b"rst" | b"adoc" => ("documentation", "Documentation", false, "Document links and relationships are not analyzed."),
        b"sh" | b"bash" | b"zsh" => ("shell", "Shell files", false, "Shell execution and sourced-file relationships are not analyzed."),
        _ => ("other", "Other files", false, "Unknown, extensionless, resource and data files remain visible as inventory; no semantic relationships are assumed."),
    }
}
fn issue(code: &str, count: usize) -> Issue {
    let category = if code.contains("budget") {
        "limit"
    } else if code.contains("parse")
        || code.contains("utf8")
        || code.contains("unavailable")
        || code.contains("encoding")
    {
        "unavailable"
    } else if code.contains("unresolved") || code.contains("ambiguous") {
        "unresolved"
    } else {
        "unsupported"
    };
    let message = if code.starts_with("rust_") {
        crate::rust_index::diagnostic_message(code).into()
    } else if code.starts_with("go_") {
        crate::go_index::diagnostic_message(code).into()
    } else if code.starts_with("python_") {
        crate::python_index::diagnostic_message(code).into()
    } else if code.starts_with("swift_") {
        crate::swift_index::diagnostic(code, count).message
    } else {
        js_index::diagnostic(code, count).message
    };
    Issue {
        code: code.into(),
        count,
        category,
        message,
    }
}

fn observed_roots(files: &BTreeMap<Vec<u8>, &'static str>) -> BTreeSet<Vec<u8>> {
    files
        .keys()
        .filter(|raw| configuration(raw))
        .map(|raw| {
            if basename(raw) == b"project.pbxproj" {
                parent(parent(raw)).to_vec()
            } else {
                parent(raw).to_vec()
            }
        })
        .chain(std::iter::once(vec![]))
        .collect()
}
impl Report {
    /// Reconcile counts after edge truncation without growing scope metadata.
    pub fn recount(
        &mut self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        evidence: &BTreeMap<String, Vec<js_index::Evidence>>,
        deadline: Instant,
    ) -> Result<()> {
        let roots = observed_roots(files);
        let indices: BTreeMap<_, _> = self
            .scopes
            .iter()
            .enumerate()
            .map(|(i, s)| (s.id.clone(), i))
            .collect();
        for scope in &mut self.scopes {
            for language in &mut scope.languages {
                language.verified_reference_count = 0;
                language.status = if language.syntax_supported {
                    "partial"
                } else {
                    "inventory_only"
                };
            }
        }
        for items in evidence.values() {
            for item in items {
                graph::check_deadline(deadline)?;
                if let Some(raw) = source_path(project, &item.source_file_id, files) {
                    let root = root_for(&raw, &roots);
                    let id = graph::identity(
                        "coverage-scope",
                        project,
                        if root.is_empty() { b"." } else { root },
                    );
                    if let Some(index) = indices.get(&id) {
                        if let Some(lang) = self.scopes[*index]
                            .languages
                            .iter_mut()
                            .find(|l| l.id == language(&raw).0)
                        {
                            lang.add_reference();
                        }
                    }
                }
            }
        }
        Ok(())
    }
}
pub fn build(
    project: &str,
    files: &BTreeMap<Vec<u8>, &'static str>,
    observations: &[&Observations],
    evidence: &BTreeMap<String, Vec<js_index::Evidence>>,
    deadline: Instant,
) -> Result<Report> {
    let roots = observed_roots(files);
    let mut report = Report {
        version: VERSION,
        settings: SETTINGS,
        revision: "sha256:".into(),
        file_count: files.len(),
        omitted_file_count: 0,
        truncated: false,
        diagnostic_attribution_incomplete: observations.iter().any(|o| o.incomplete),
        scopes: vec![],
    };
    let mut grouped = BTreeMap::<Vec<u8>, BTreeMap<&'static str, Language>>::new();
    let mut configurations = BTreeMap::<Vec<u8>, Vec<String>>::new();
    let mut issue_maps = BTreeMap::<(Vec<u8>, &'static str), BTreeMap<String, usize>>::new();
    for (raw, kind) in files {
        graph::check_deadline(deadline)?;
        let root = root_for(raw, &roots).to_vec();
        if !grouped.contains_key(&root) && grouped.len() >= SCOPES {
            report.omitted_file_count += 1;
            report.truncated = true;
            continue;
        }
        let (id, name, supported, scope) = language(raw);
        let language = grouped
            .entry(root.clone())
            .or_default()
            .entry(id)
            .or_insert(Language {
                id,
                name,
                status: if supported {
                    "partial"
                } else {
                    "inventory_only"
                },
                supported_scope: scope,
                file_count: 0,
                nonregular_count: 0,
                verified_reference_count: 0,
                diagnostics: vec![],
                syntax_supported: supported,
            });
        language.file_count += 1;
        language.nonregular_count += usize::from(*kind != "regular");
        if configuration(raw) {
            let configs = configurations.entry(root.clone()).or_default();
            if configs.len() < 33 {
                configs.push(graph::identity("file", project, raw));
            }
        }
        let codes = issue_maps.entry((root, id)).or_default();
        for observation in observations {
            if let Some(issues) = observation.paths.get(raw) {
                for (code, count) in issues {
                    if !codes.contains_key(code) && codes.len() >= ISSUES {
                        report.diagnostic_attribution_incomplete = true;
                        continue;
                    }
                    *codes.entry(code.clone()).or_default() += count;
                }
            }
        }
    }
    for items in evidence.values() {
        for item in items {
            graph::check_deadline(deadline)?;
            if let Some(raw) = source_path(project, &item.source_file_id, files) {
                let root = root_for(&raw, &roots);
                if let Some(lang) = grouped
                    .get_mut(root)
                    .and_then(|langs| langs.get_mut(language(&raw).0))
                {
                    lang.add_reference();
                }
            }
        }
    }
    let mut bytes = 1024; // Header, revision and punctuation allowance.
    for (root, languages) in grouped {
        graph::check_deadline(deadline)?;
        let languages: Vec<_> = languages
            .into_iter()
            .map(|(id, mut lang)| {
                lang.diagnostics = issue_maps
                    .remove(&(root.clone(), id))
                    .unwrap_or_default()
                    .into_iter()
                    .map(|(code, count)| issue(&code, count))
                    .collect();
                lang
            })
            .collect();
        let mut configs = configurations.remove(&root).unwrap_or_default();
        let truncated = configs.len() > 32;
        configs.truncate(32);
        let scope = Scope {
            id: graph::identity(
                "coverage-scope",
                project,
                if root.is_empty() { b"." } else { &root },
            ),
            path: if root.is_empty() {
                ".".into()
            } else {
                String::from_utf8_lossy(&root).into_owned()
            },
            configuration_file_ids: configs,
            configuration_samples_truncated: truncated,
            languages,
        };
        let size = serde_json::to_vec(&scope)?.len() + 1;
        if bytes + size > REPORT_BYTES {
            report.omitted_file_count +=
                scope.languages.iter().map(|l| l.file_count).sum::<usize>();
            report.truncated = true;
        } else {
            bytes += size;
            report.scopes.push(scope);
        }
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn attached_configuration_evidence_and_pruning_have_consistent_status() {
        let files = BTreeMap::from([(b"Package.swift".to_vec(), "regular")]);
        let proof: js_index::Evidence = serde_json::from_value(serde_json::json!({
            "id":"proof", "source_file_id":graph::identity("file", "p", b"Package.swift"),
            "target_file_id":graph::identity("file", "p", b"Package.swift"),
            "source_location":{"line":1,"column":1}, "import_specifier":"Config",
            "resolver_kind":"swift_indexstoredb_imported"
        }))
        .unwrap();
        let deadline = Instant::now() + std::time::Duration::from_secs(2);
        let mut report = build(
            "p",
            &files,
            &[],
            &BTreeMap::from([("edge".into(), vec![proof])]),
            deadline,
        )
        .unwrap();
        assert_eq!(report.scopes[0].languages[0].status, "partial");
        assert_eq!(report.scopes[0].languages[0].verified_reference_count, 1);
        report
            .recount("p", &files, &BTreeMap::new(), deadline)
            .unwrap();
        assert_eq!(report.scopes[0].languages[0].status, "inventory_only");
        assert_eq!(report.scopes[0].languages[0].verified_reference_count, 0);
    }
    #[test]
    fn attribution_and_scope_payload_are_bounded() {
        let mut observations = Observations::default();
        for n in 0..5000 {
            observations.record(
                format!("file{n}.py").as_bytes(),
                "python_unresolved_imports",
                1,
            );
        }
        assert_eq!(observations.paths.len(), 4096);
        assert!(observations.incomplete);
        let mut files = BTreeMap::new();
        for n in 0..400 {
            files.insert(format!("app{n}/package.json").into_bytes(), "regular");
            files.insert(format!("app{n}/main.go").into_bytes(), "regular");
        }
        let report = build(
            "test",
            &files,
            &[&observations],
            &BTreeMap::new(),
            Instant::now() + std::time::Duration::from_secs(2),
        )
        .unwrap();
        assert!(report.scopes.len() <= SCOPES);
        assert!(serde_json::to_vec(&report).unwrap().len() < REPORT_BYTES);
        assert!(report.truncated);
        assert_eq!(
            report.omitted_file_count
                + report
                    .scopes
                    .iter()
                    .flat_map(|s| &s.languages)
                    .map(|l| l.file_count)
                    .sum::<usize>(),
            files.len()
        );
    }
}
