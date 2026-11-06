//! Static inventory resolution. Configuration values are read, never executed.
use crate::{
    js_index::Parsed,
    swift_modules::{contains, relative},
};
use serde_json::Value;
use std::{collections::BTreeMap, sync::Arc, time::Instant};
type Failure = &'static str;
/// MS4: a workspace's members: package name to its manifests.
type Members = BTreeMap<String, Vec<Vec<u8>>>;
/// MS4: the code graph's resolution work, at most (a monorepo's 25,000
/// imports cost about 2 million operations' worth of the architecture
/// map's budget before half were tried; the code graph's own deadline still
/// bounds it).
const PERMISSIVE_WORK: usize = 40_000_000;
pub fn base(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map_or(b"", |i| &raw[..i])
}
pub fn metadata(raw: &[u8]) -> bool {
    raw.ends_with(b".json") || raw.ends_with(b".jsonc")
}
pub fn typescript(raw: &[u8]) -> bool {
    [b".ts".as_slice(), b".tsx", b".mts", b".cts"]
        .iter()
        .any(|x| raw.ends_with(x))
}
#[derive(Clone, Default)]
struct Profile {
    base_url: Option<Vec<u8>>,
    paths: BTreeMap<String, Vec<String>>,
    paths_base: Vec<u8>,
    mode: String,
    output_remapping: bool,
    proof: Vec<Vec<u8>>,
    scope: Vec<(Vec<u8>, Value)>,
    /// The configuration's own project references (not inherited), when the
    /// resolver accepts them.
    references: Vec<Vec<u8>>,
    /// MS4: it (or a configuration it extends) extends a workspace package's
    /// configuration found by name; what resolves under it is likely.
    loose: bool,
}
#[derive(Clone)]
pub struct Resolved {
    pub target: Vec<u8>,
    pub resolver: &'static str,
    pub proof: Vec<Vec<u8>>,
    pub suffix: Option<String>,
    pub resource: bool,
    pub module_url: bool,
}
pub struct Resolver<'a> {
    files: &'a BTreeMap<Vec<u8>, &'static str>,
    parsed: &'a BTreeMap<Vec<u8>, Arc<Parsed>>,
    profiles: BTreeMap<Vec<u8>, Result<Profile, Failure>>,
    deadline: Instant,
    work: usize,
    resolved: BTreeMap<(Vec<u8>, String, String), Result<Resolved, Failure>>,
    resolved_bytes: usize,
    project_references: bool,
    /// MS4: the code graph's mode: a workspace package the strict rules
    /// can't prove is found by its name (`workspace_package_likely`).
    permissive: bool,
    /// MS4: workspace members by package name, read once.
    members: Option<BTreeMap<String, Vec<Vec<u8>>>>,
    /// MS4: the last resolution's configuration was loose.
    last_loose: bool,
    /// N6: configuration inferred beyond the strict subset.
    last_inferred: bool,
    /// MS4: each workspace root's members by name, found once (the code
    /// graph's resolvers only: the systems map's budget counts the search).
    workspaces: Option<BTreeMap<Vec<u8>, Result<Members, Failure>>>,
}
impl<'a> Resolver<'a> {
    pub fn new(
        files: &'a BTreeMap<Vec<u8>, &'static str>,
        parsed: &'a BTreeMap<Vec<u8>, Arc<Parsed>>,
        deadline: Instant,
    ) -> Self {
        Self {
            files,
            parsed,
            profiles: BTreeMap::new(),
            deadline,
            work: 0,
            resolved: BTreeMap::new(),
            resolved_bytes: 0,
            project_references: false,
            permissive: false,
            members: None,
            last_loose: false,
            last_inferred: false,
            workspaces: None,
        }
    }
    /// MS4: remember each workspace root's members (the code graph's mode).
    pub fn remembering_workspaces(mut self) -> Self {
        self.workspaces = Some(BTreeMap::new());
        self
    }
    /// MS4: the code graph's permissive workspace resolution.
    pub fn permissive(mut self) -> Self {
        self.permissive = true;
        self
    }
    /// Accepts solution-style configurations (architecture map, SM14.4): a
    /// file outside the nearest configuration's scope belongs to the one
    /// referenced project whose scope includes it, as TypeScript 3.9+ does for
    /// solution-style `tsconfig.json` files. Editor-only language-service
    /// `plugins` are ignored: they do not change module resolution.
    pub fn with_project_references(mut self) -> Self {
        self.project_references = true;
        self
    }
    fn tick(&mut self) -> Result<(), Failure> {
        self.work += 1;
        let limit = if self.permissive {
            PERMISSIVE_WORK
        } else {
            2_000_000
        };
        if self.work > limit || Instant::now() >= self.deadline {
            Err("web_resolution_budget")
        } else {
            Ok(())
        }
    }
    fn config(&self, path: &[u8]) -> Result<&Value, Failure> {
        if self.files.get(path) != Some(&"regular") {
            return Err("web_configuration_unavailable");
        }
        self.parsed
            .get(path)
            .and_then(|p| p.config.as_ref())
            .ok_or("web_configuration_unavailable")
    }
    fn nearest(&mut self, source: &[u8], names: &[&[u8]]) -> Result<Option<Vec<u8>>, Failure> {
        let mut dir = base(source).to_vec();
        loop {
            self.tick()?;
            let paths: Vec<_> = names
                .iter()
                .map(|n| join(&dir, n))
                .filter(|p| self.files.contains_key(p))
                .collect();
            if paths.len() > 1 {
                return Err("web_configuration_ambiguous");
            }
            if let Some(p) = paths.into_iter().next() {
                return Ok(Some(p));
            }
            if dir.is_empty() {
                return Ok(None);
            }
            dir = base(&dir).to_vec()
        }
    }
    fn profile(&mut self, path: &[u8], active: &mut Vec<Vec<u8>>) -> Result<Profile, Failure> {
        self.tick()?;
        if let Some(p) = self.profiles.get(path) {
            return p.clone();
        }
        if self.profiles.len() >= 500 || active.len() >= 16 || active.iter().any(|p| p == path) {
            return Err("web_configuration_unsupported");
        }
        active.push(path.to_vec());
        let value = self.config(path)?.clone();
        let dir = base(path);
        let mut p = Profile::default();
        if let Some(extends) = value.get("extends") {
            let s = extends.as_str().ok_or("web_configuration_unsupported")?;
            let mut loose = false;
            let mut target = if s.starts_with("./") || s.starts_with("../") {
                relative(dir, s).ok_or("relative_import_outside_root")?
            } else if self.permissive {
                // MS4: `"extends": "@acme/tsconfig/base.json"`, a workspace member.
                let (name, subpath) = package_name(s).ok_or("web_configuration_unsupported")?;
                let manifest = self.member(name).ok_or("web_configuration_unsupported")?;
                loose = true;
                let file = if subpath.is_empty() {
                    "tsconfig.json"
                } else {
                    subpath
                };
                if invalid_package_segments(file) || unsafe_path(file) {
                    return Err("web_configuration_unsupported");
                }
                join(base(&manifest), file.as_bytes())
            } else {
                return Err("web_configuration_unsupported");
            };
            if !target.ends_with(b".json") && !target.ends_with(b".jsonc") {
                target.extend_from_slice(b".json")
            }
            p = self.profile(&target, active)?;
            p.loose |= loose;
        }
        // References are a configuration's own; `extends` does not inherit them.
        p.references.clear();
        if let Some(references) = value.get("references") {
            let list = references
                .as_array()
                .ok_or("web_configuration_unsupported")?;
            if !list.is_empty() && !self.project_references || list.len() > 16 {
                return Err("web_configuration_unsupported");
            }
            for reference in list {
                let path = reference
                    .get("path")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty() && !s.starts_with('/') && !unsafe_path(s))
                    .ok_or("web_configuration_unsupported")?;
                let mut target = relative(dir, path).ok_or("relative_import_outside_root")?;
                if !target.ends_with(b".json") {
                    target = join(&target, b"tsconfig.json");
                }
                p.references.push(target);
            }
        }
        if let Some(options) = value.get("compilerOptions") {
            let options = options.as_object().ok_or("web_configuration_unsupported")?;
            let ignored = if self.project_references {
                "plugins"
            } else {
                ""
            };
            if ["rootDirs", "plugins", "customConditions"]
                .iter()
                .filter(|k| **k != ignored)
                .any(|k| {
                    options
                        .get(*k)
                        .is_some_and(|v| !v.as_array().is_some_and(|a| a.is_empty()))
                })
                || options.contains_key("moduleSuffixes")
                || options
                    .get("noResolve")
                    .is_some_and(|v| v != &Value::Bool(false))
                || ["resolvePackageJsonExports", "resolvePackageJsonImports"]
                    .iter()
                    .any(|k| options.get(*k).is_some_and(|v| v != &Value::Bool(true)))
            {
                return Err("web_configuration_unsupported");
            }
            for key in ["outDir", "declarationDir"] {
                if let Some(value) = options.get(key) {
                    if !value.is_string() {
                        return Err("web_configuration_unsupported");
                    }
                    p.output_remapping = true;
                }
            }
            if let Some(url) = options.get("baseUrl") {
                p.base_url = Some(
                    relative(dir, url.as_str().ok_or("web_configuration_unsupported")?)
                        .ok_or("relative_import_outside_root")?,
                )
            }
            if let Some(mode) = options.get("moduleResolution") {
                p.mode = mode
                    .as_str()
                    .ok_or("web_configuration_unsupported")?
                    .to_ascii_lowercase();
                if !matches!(
                    p.mode.as_str(),
                    "bundler" | "node" | "node10" | "node16" | "nodenext"
                ) {
                    return Err("web_configuration_unsupported");
                }
            }
            if let Some(paths) = options.get("paths") {
                let paths = paths.as_object().ok_or("web_configuration_unsupported")?;
                if paths.len() > 128 {
                    return Err("web_configuration_unsupported");
                }
                p.paths.clear();
                p.paths_base = p.base_url.clone().unwrap_or_else(|| dir.to_vec());
                for (pattern, targets) in paths {
                    if pattern.matches('*').count() > 1
                        || pattern.is_empty()
                        || unsafe_path(pattern)
                    {
                        return Err("web_configuration_unsupported");
                    }
                    let targets = targets.as_array().ok_or("web_configuration_unsupported")?;
                    if targets.is_empty() || targets.len() > 8 {
                        return Err("web_configuration_unsupported");
                    }
                    let mut list = vec![];
                    for t in targets {
                        let t = t.as_str().ok_or("web_configuration_unsupported")?;
                        if t.matches('*').count() > 1 || unsafe_path(t) || t.starts_with('/') {
                            return Err("web_configuration_unsupported");
                        }
                        if relative(&p.paths_base, t).is_none() {
                            return Err("relative_import_outside_root");
                        }
                        list.push(t.into());
                    }
                    p.paths.insert(pattern.clone(), list);
                }
            } else if p.base_url.is_some() && !p.paths.is_empty() {
                p.paths_base = p.base_url.clone().unwrap();
            }
        }
        for k in ["files", "include", "exclude"] {
            if let Some(v) = value.get(k) {
                let a = v.as_array().ok_or("web_configuration_unsupported")?;
                if a.len() > 128
                    || a.iter().any(|s| {
                        s.as_str().is_none_or(|s| {
                            s.contains(['!', '[', ']', '?', '\\', '$']) || s.starts_with('/')
                        })
                    })
                {
                    return Err("web_configuration_unsupported");
                }
            }
        }
        // Scope defaults are inherited field by field with their original base directories.
        for k in ["files", "include", "exclude"] {
            if let Some(v) = value.get(k) {
                p.scope.retain(|(_, v)| v.get(k).is_none());
                p.scope.push((dir.to_vec(), serde_json::json!({k:v})));
            }
        }
        // Recursive bases may have filled the cache, or a cached base may already
        // carry the full inheritance budget. Recheck on unwind as well as entry.
        if self.profiles.len() >= 500 || p.proof.len() >= 16 {
            return Err("web_configuration_unsupported");
        }
        p.proof.push(path.to_vec());
        active.pop();
        self.profiles.insert(path.to_vec(), Ok(p.clone()));
        Ok(p)
    }
    /// The one referenced project whose scope includes `source`, with the
    /// solution configuration added to its proof.
    fn referenced(
        &mut self,
        solution: &Profile,
        source: &[u8],
    ) -> Result<Option<Profile>, Failure> {
        let mut found: Option<Profile> = None;
        for path in solution.references.clone() {
            let project = self.profile(&path, &mut vec![])?;
            if self.applicable(&project, source)? {
                if found.is_some() {
                    return Err("web_configuration_ambiguous");
                }
                found = Some(project);
            }
        }
        Ok(found.map(|mut project| {
            for path in &solution.proof {
                if !project.proof.contains(path) {
                    project.proof.push(path.clone());
                }
            }
            project
        }))
    }
    fn applicable(&mut self, p: &Profile, source: &[u8]) -> Result<bool, Failure> {
        let mut files = None;
        let mut included = None;
        let mut excluded = false;
        for (dir, v) in &p.scope {
            for key in ["files", "include", "exclude"] {
                if let Some(patterns) = v.get(key).and_then(Value::as_array) {
                    let mut matched = false;
                    for pattern in patterns {
                        self.tick()?;
                        let full = relative(dir, pattern.as_str().unwrap())
                            .ok_or("relative_import_outside_root")?;
                        let full = std::str::from_utf8(&full)
                            .map_err(|_| "web_configuration_unsupported")?;
                        let source = std::str::from_utf8(source)
                            .map_err(|_| "web_configuration_unsupported")?;
                        matched |= if key == "files" {
                            full == source
                        } else {
                            glob(full, source, self.project_references)?
                        };
                    }
                    match key {
                        "files" => files = Some(matched),
                        "include" => included = Some(matched),
                        _ => excluded = matched,
                    }
                }
            }
        }
        // With neither `files` nor `include`, TypeScript includes `**/*` under the
        // configuration's own directory (the leaf of an `extends` chain). The
        // nearest configuration always contains the source; a referenced project
        // (solution-style selection) may not.
        let default_scope = files.is_none()
            && included.is_none()
            && p.proof.last().is_some_and(|leaf| {
                let dir = base(leaf);
                dir.is_empty() || (source.starts_with(dir) && source.get(dir.len()) == Some(&b'/'))
            });
        Ok(files.unwrap_or(false) || (!excluded && included.unwrap_or(default_scope)))
    }
    fn file(&self, path: Vec<u8>) -> Result<Vec<u8>, Failure> {
        match self.files.get(&path) {
            Some(&"regular") => Ok(path),
            Some(_) => Err("nonregular_import_targets"),
            None => Err("unresolved_relative_imports"),
        }
    }
    fn module(&mut self, path: Vec<u8>, ts: bool, mode: &str) -> Result<Vec<u8>, Failure> {
        self.tick()?;
        if ts {
            let variants = if path.ends_with(b".js") {
                Some((
                    &path[..path.len() - 3],
                    vec![".ts", ".tsx", ".d.ts", ".js", ".jsx"],
                ))
            } else if path.ends_with(b".jsx") {
                Some((
                    &path[..path.len() - 4],
                    vec![".tsx", ".ts", ".d.ts", ".jsx", ".js"],
                ))
            } else if path.ends_with(b".mjs") {
                Some((&path[..path.len() - 4], vec![".mts", ".d.mts", ".mjs"]))
            } else if path.ends_with(b".cjs") {
                Some((&path[..path.len() - 4], vec![".cts", ".d.cts", ".cjs"]))
            } else {
                None
            };
            if let Some((stem, extensions)) = variants {
                for ext in extensions {
                    let p = [stem, ext.as_bytes()].concat();
                    if self.files.contains_key(&p) {
                        return self.file(p);
                    }
                }
                return Err("unresolved_relative_imports");
            }
        }
        if self.files.contains_key(&path) {
            return self.file(path);
        }
        // TypeScript appends extensions to any name that is not an exact file
        // (`./tag.controller` → `tag.controller.ts`); the default subset searches
        // only names without a dot.
        if matches!(mode, "bundler" | "node" | "node10")
            && (self.project_references || !last(&path).contains(&b'.'))
        {
            for ext in [".ts", ".tsx", ".d.ts", ".js", ".jsx"] {
                let p = [path.as_slice(), ext.as_bytes()].concat();
                if self.files.contains_key(&p) {
                    return self.file(p);
                }
            }
            if self.files.contains_key(&join(&path, b"package.json")) {
                return Err("web_directory_package_unsupported");
            }
            for ext in [
                "index.ts",
                "index.tsx",
                "index.d.ts",
                "index.js",
                "index.jsx",
            ] {
                let p = join(&path, ext.as_bytes());
                if self.files.contains_key(&p) {
                    return self.file(p);
                }
            }
        }
        Err("unresolved_relative_imports")
    }
    pub fn resolve(
        &mut self,
        source: &[u8],
        specifier: &str,
        kind: &str,
    ) -> Result<Resolved, Failure> {
        self.tick()?;
        let key = (source.to_vec(), specifier.to_string(), kind.to_string());
        if let Some(result) = self.resolved.get(&key) {
            return result.clone();
        }
        self.last_loose = false;
        self.last_inferred = false;
        let mut result = self.resolve_uncached(source, specifier, kind);
        // MS4: resolved under a configuration found by name: likely.
        if let Ok(resolved) = &mut result {
            if self.last_inferred && !resolved.resolver.ends_with("_likely") {
                resolved.resolver = "typescript_configuration_likely";
            } else if self.last_loose && !resolved.resolver.ends_with("_likely") {
                resolved.resolver = "workspace_configuration_likely";
            }
        }
        let bytes = source.len()
            + specifier.len()
            + kind.len()
            + 256
            + result.as_ref().map_or(0, |r| {
                r.target.len() + r.proof.iter().map(Vec::len).sum::<usize>() + r.proof.len() * 32
            });
        if self.resolved.len() < 512 && self.resolved_bytes + bytes <= 1024 * 1024 {
            self.resolved_bytes += bytes;
            self.resolved.insert(key, result.clone());
        }
        result
    }
    fn commonjs(&mut self, source: &[u8], specifier: &str) -> Result<Resolved, Failure> {
        if !(source.ends_with(b".cjs") || source.ends_with(b".js")) {
            return Err("commonjs_format_unsupported");
        }
        if specifier.len() > 4096 || unsafe_path(specifier) || specifier.contains(':') {
            return Err("url_imports_unsupported");
        }
        if !(specifier.starts_with("./") || specifier.starts_with("../")) {
            return Err("commonjs_package_unsupported");
        }
        let mut proof = vec![];
        if !source.ends_with(b".cjs") {
            if let Some(manifest) = self.nearest(source, &[b"package.json"])? {
                let value = self.config(&manifest)?;
                if value
                    .get("type")
                    .is_some_and(|v| v.as_str() != Some("commonjs"))
                {
                    return Err("commonjs_format_unsupported");
                }
                proof.push(manifest);
            }
        }
        if specifier.ends_with('/') || matches!(specifier.rsplit('/').next(), Some("." | "..")) {
            return Err("commonjs_directory_unsupported");
        }
        let path = relative(base(source), specifier).ok_or("relative_import_outside_root")?;
        // Inventory cannot prove that an ignored higher-priority candidate is
        // absent. Withhold extension searches rather than bypassing that file.
        // Suffixes remain literal filename characters, not URL/plugin requests.
        if !self.files.contains_key(&path) {
            let prefix = join(&path, b"");
            if self
                .files
                .range(prefix.clone()..)
                .next()
                .is_some_and(|(p, _)| p.starts_with(&prefix))
            {
                return Err("commonjs_directory_unsupported");
            }
            return Err("commonjs_file_search_unsupported");
        }
        let target = self.file(path)?;
        Ok(Resolved {
            target,
            resolver: "commonjs_relative_exact",
            proof,
            suffix: None,
            resource: false,
            module_url: false,
        })
    }
    fn resolve_uncached(
        &mut self,
        source: &[u8],
        specifier: &str,
        kind: &str,
    ) -> Result<Resolved, Failure> {
        if kind == "commonjs_require" {
            return self.commonjs(source, specifier);
        }
        if specifier.len() > 4096 || unsafe_path(specifier) {
            return Err("url_imports_unsupported");
        }
        let resource = kind.starts_with("html_") || kind.starts_with("css_");
        let suffix_offset = specifier
            .char_indices()
            .find(|(i, c)| *c == '?' || (*c == '#' && *i > 0))
            .map(|(i, _)| i);
        let (request, suffix) = if let Some(i) = suffix_offset {
            (&specifier[..i], Some(specifier[i..].to_owned()))
        } else {
            (specifier, None)
        };
        if request.is_empty()
            || request.starts_with('/')
            || request.contains(':')
            || request.starts_with('#') && resource
        {
            return Err("web_external_resources");
        }
        if resource {
            // URL path empty segments/trailing slashes are not filesystem path
            // normalization. Do not collapse them onto a different local file.
            if request.contains("//")
                || request.ends_with('/')
                || matches!(request.rsplit('/').next(), Some("." | ".."))
            {
                return Err("url_imports_unsupported");
            }
            let target = relative(base(source), request).ok_or("relative_import_outside_root")?;
            let target = self.file(target)?;
            return Ok(Resolved {
                target,
                resolver: "web_resource_exact",
                proof: vec![],
                suffix,
                resource: false,
                module_url: false,
            });
        }
        if let Some(s) = &suffix {
            let relative_request = request.starts_with("./") || request.starts_with("../");
            let asset_query = matches!(s.as_str(), "?raw" | "?url");
            let module_url = !asset_query
                && [".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts"]
                    .iter()
                    .any(|ext| request.ends_with(ext));
            if !relative_request || (!asset_query && !module_url) {
                return Err("url_imports_unsupported");
            }
            let target = relative(base(source), request).ok_or("relative_import_outside_root")?;
            return Ok(Resolved {
                target: self.file(target)?,
                resolver: if module_url {
                    "literal_module_url_input"
                } else {
                    "literal_resource_input"
                },
                proof: vec![],
                suffix,
                resource: asset_query,
                module_url,
            });
        }
        if request.ends_with('/') || matches!(request.rsplit('/').next(), Some("." | "..")) {
            return Err("unresolved_relative_imports");
        }
        let config = self.nearest(source, &[b"tsconfig.json", b"jsconfig.json"])?;
        let profile = if let Some(path) = config {
            let p = self.profile(&path, &mut vec![]);
            let mut p = match p {
                Ok(p) => p,
                Err(e) => {
                    if self.profiles.len() < 500 || self.profiles.contains_key(&path) {
                        self.profiles.insert(path, Err(e));
                    }
                    // Even an exact relative spelling can be redirected by
                    // moduleSuffixes, rootDirs or an unreadable inherited config.
                    return Err(e);
                }
            };
            // Without an explicit moduleResolution the compiler infers it from
            // module (and its version). The code graph tries Node-style lookup,
            // labelled likely; strict publications keep their existing subset.
            if self.permissive && p.mode.is_empty() {
                p.mode = "node".into();
                self.last_inferred = true;
            }
            // MS4 review: a loose configuration decides even when it doesn't
            // apply (its inherited `include`), so what follows is likely.
            self.last_loose = p.loose;
            if self.applicable(&p, source)? {
                Some(p)
            } else if !p.references.is_empty() {
                let referenced = self.referenced(&p, source)?;
                self.last_loose |= referenced.as_ref().is_some_and(|r| r.loose);
                referenced
            } else if self.permissive {
                // An excluded file can still enter a TypeScript program through
                // an import. Its nearest config is a useful, unproved context.
                self.last_inferred = true;
                Some(p)
            } else {
                None
            }
        } else {
            None
        };
        self.last_loose |= profile.as_ref().is_some_and(|p| p.loose);
        let ts = typescript(source) || profile.is_some();
        let mode = profile.as_ref().map(|p| p.mode.as_str()).unwrap_or("");
        if request.starts_with("./") || request.starts_with("../") {
            let path = relative(base(source), request).ok_or("relative_import_outside_root")?;
            let target = self.module(path.clone(), ts, mode)?;
            let substituted = target != path;
            return Ok(Resolved {
                target,
                resolver: if substituted {
                    "typescript_source_resolution"
                } else {
                    "relative_explicit"
                },
                proof: if substituted {
                    profile
                        .as_ref()
                        .map(|p| p.proof.clone())
                        .unwrap_or_default()
                } else {
                    vec![]
                },
                suffix: None,
                resource: false,
                module_url: false,
            });
        }
        if let Some(p) = &profile {
            let mut patterns = vec![];
            for (pattern, targets) in &p.paths {
                self.tick()?;
                if let Some(capture) = matching(pattern, request) {
                    patterns.push((pattern, targets, capture));
                }
            }
            patterns.sort_by_key(|(pattern, _, _)| {
                std::cmp::Reverse((
                    !pattern.contains('*'),
                    pattern.find('*').unwrap_or(pattern.len()),
                ))
            });
            if let Some((pattern, targets, capture)) = patterns.first() {
                if patterns
                    .get(1)
                    .is_some_and(|(other, _, _)| other.find('*') == pattern.find('*'))
                {
                    return Err("web_alias_ambiguous");
                }
                for target in *targets {
                    self.tick()?;
                    let path = relative(&p.paths_base, &target.replace('*', capture))
                        .ok_or("relative_import_outside_root")?;
                    match self.module(path, ts, mode) {
                        Ok(target) => {
                            return Ok(Resolved {
                                target,
                                resolver: "typescript_paths",
                                proof: p.proof.clone(),
                                suffix: None,
                                resource: false,
                                module_url: false,
                            })
                        }
                        Err("unresolved_relative_imports") => {}
                        Err(e) => return Err(e),
                    }
                }
                return Err("web_alias_unresolved");
            }
            if let Some(url) = &p.base_url {
                let path = relative(url, request).ok_or("relative_import_outside_root")?;
                match self.module(path, ts, mode) {
                    Ok(target) => {
                        return Ok(Resolved {
                            target,
                            resolver: "typescript_base_url",
                            proof: p.proof.clone(),
                            suffix: None,
                            resource: false,
                            module_url: false,
                        })
                    }
                    Err("unresolved_relative_imports") => {}
                    Err(e) => return Err(e),
                }
            }
        }
        let output_remapping = profile.as_ref().is_some_and(|p| p.output_remapping);
        let mut resolved = match self.package(source, request, kind, ts, mode, output_remapping) {
            Err(code)
                if self.permissive
                    && matches!(
                        code,
                        "unresolved_bare_imports"
                            | "web_workspace_dependency_unsupported"
                            | "web_package_exports_unsupported"
                            | "web_workspace_unsupported"
                            | "web_configuration_unsupported"
                    ) =>
            {
                self.loose_package(request, ts).ok_or(code)?
            }
            other => other?,
        };
        if let Some(p) = profile {
            resolved.proof.extend(p.proof);
            resolved.proof.sort();
            resolved.proof.dedup();
        }
        Ok(resolved)
    }
    /// The workspace members of `root` named `name` (the systems map's way:
    /// every manifest under the root, each workspace pattern, each search).
    fn workspace_matches(
        &mut self,
        root: &[u8],
        list: &[Value],
        name: &str,
    ) -> Result<Vec<Vec<u8>>, Failure> {
        let manifests: Vec<_> = self
            .files
            .keys()
            .filter(|p| last(p) == b"package.json" && contains(base(root), p))
            .take(501)
            .cloned()
            .collect();
        if manifests.len() > 500 {
            return Err("web_workspace_unsupported");
        }
        let mut matches = vec![];
        for path in manifests {
            if path.as_slice() == root {
                continue;
            }
            self.tick()?;
            if self.workspace_member(root, &path, list)? {
                let v = self.config(&path)?;
                if v.get("name").and_then(Value::as_str) == Some(name) {
                    matches.push(path)
                }
            }
        }
        Ok(matches)
    }
    /// MS4: all of `root`'s members by name, in one search.
    fn workspace_members(
        &mut self,
        root: &[u8],
        list: &[Value],
    ) -> Result<BTreeMap<String, Vec<Vec<u8>>>, Failure> {
        let manifests: Vec<_> = self
            .files
            .keys()
            .filter(|p| last(p) == b"package.json" && contains(base(root), p))
            .take(501)
            .cloned()
            .collect();
        if manifests.len() > 500 {
            return Err("web_workspace_unsupported");
        }
        let mut members = BTreeMap::<String, Vec<Vec<u8>>>::new();
        for path in manifests {
            if path.as_slice() == root {
                continue;
            }
            self.tick()?;
            if self.workspace_member(root, &path, list)? {
                if let Some(name) = self.config(&path)?.get("name").and_then(Value::as_str) {
                    members.entry(name.to_owned()).or_default().push(path);
                }
            }
        }
        Ok(members)
    }
    /// Whether `path` (a `package.json` under `root`) is one of its workspace's.
    fn workspace_member(
        &mut self,
        root: &[u8],
        path: &[u8],
        list: &[Value],
    ) -> Result<bool, Failure> {
        let folder = base(path)
            .strip_prefix(base(root))
            .unwrap()
            .strip_prefix(b"/")
            .unwrap_or(base(path));
        let folder = std::str::from_utf8(folder).map_err(|_| "web_workspace_unsupported")?;
        let mut member = false;
        for pattern in list {
            self.tick()?;
            let pattern = pattern.as_str().ok_or("web_workspace_unsupported")?;
            if pattern.contains(['!', '?', '[', ']'])
                || pattern.starts_with('/')
                || pattern.split('/').any(|s| s == "..")
            {
                return Err("web_workspace_unsupported");
            }
            member |= workspace_glob(pattern, folder)?;
        }
        Ok(member)
    }
    /// MS4: the one workspace member named `name` (its `package.json`).
    fn member(&mut self, name: &str) -> Option<Vec<u8>> {
        if self.members.is_none() {
            let mut members = BTreeMap::<String, Vec<Vec<u8>>>::new();
            for (path, parsed) in self.parsed.iter() {
                if last(path) != b"package.json"
                    || path.split(|b| *b == b'/').any(|s| s == b"node_modules")
                {
                    continue;
                }
                if let Some(n) = parsed
                    .config
                    .as_ref()
                    .and_then(|c| c.get("name"))
                    .and_then(Value::as_str)
                {
                    members.entry(n.to_owned()).or_default().push(path.clone());
                }
            }
            self.members = Some(members);
        }
        match self.members.as_ref()?.get(name)?.as_slice() {
            [one] => Some(one.clone()),
            _ => None,
        }
    }

    /// MS4: a bare import of a workspace member found by its `name` (exactly
    /// one manifest has it): through `exports` (a string, the first string of
    /// its conditions, a `*` pattern), `main`/`module`/`types`, then the
    /// subpath, or `index`, under the package or its `src/`. Likely.
    fn loose_package(&mut self, request: &str, ts: bool) -> Option<Resolved> {
        let (name, subpath) = package_name(request)?;
        let manifest = self.member(name)?;
        let package = self.config(&manifest).ok()?.clone();
        let dir = base(&manifest).to_vec();
        let key = if subpath.is_empty() {
            ".".to_owned()
        } else {
            format!("./{subpath}")
        };
        let mut literals: Vec<String> = vec![];
        let pick = |v: &Value| -> Option<String> {
            match v {
                Value::String(s) => Some(s.clone()),
                Value::Object(map) => ["types", "import", "module", "default", "require", "node"]
                    .iter()
                    .find_map(|k| {
                        map.get(*k).and_then(|v| match v {
                            Value::String(s) => Some(s.clone()),
                            Value::Object(_) => None,
                            _ => None,
                        })
                    }),
                _ => None,
            }
        };
        match package.get("exports") {
            Some(Value::String(s)) if key == "." => literals.push(s.clone()),
            Some(Value::Object(map)) => {
                if let Some(literal) = map.get(&key).and_then(pick) {
                    literals.push(literal);
                } else {
                    for (pattern, value) in map {
                        if let (Some(matched), Some(target)) =
                            (matching(pattern, &key), pick(value))
                        {
                            if pattern.contains('*') {
                                literals.push(target.replacen('*', matched, 1));
                            }
                        }
                    }
                }
            }
            _ => {}
        }
        if subpath.is_empty() {
            for field in ["types", "typings", "module", "main"] {
                if let Some(s) = package.get(field).and_then(Value::as_str) {
                    literals.push(s.to_owned());
                }
            }
            literals.extend(["./index".to_owned(), "./src/index".to_owned()]);
        } else {
            literals.extend([format!("./{subpath}"), format!("./src/{subpath}")]);
        }
        for literal in literals {
            if unsafe_path(&literal)
                || literal.contains(['?', '#', ':', '*'])
                || literal.starts_with('/')
            {
                continue;
            }
            let Some(path) = relative(&dir, &literal) else {
                continue;
            };
            if !contains(&dir, &path) {
                continue;
            }
            for candidate in [path.clone(), join(&path, b"index")] {
                // Extensionless, as a monorepo's bundler resolves it.
                if let Ok(target) = self.module(candidate, ts, "bundler") {
                    return Some(Resolved {
                        target,
                        resolver: "workspace_package_likely",
                        proof: vec![manifest.clone()],
                        suffix: None,
                        resource: false,
                        module_url: false,
                    });
                }
            }
        }
        None
    }
    fn package(
        &mut self,
        source: &[u8],
        request: &str,
        kind: &str,
        ts: bool,
        mode: &str,
        output_remapping: bool,
    ) -> Result<Resolved, Failure> {
        let source_manifest = self
            .nearest(source, &[b"package.json"])?
            .ok_or("unresolved_bare_imports")?;
        let importer = self.config(&source_manifest)?.clone();
        if request.starts_with('#') {
            if output_remapping {
                return Err("web_configuration_unsupported");
            }
            if matches!(mode, "node" | "node10") {
                return Err("web_package_exports_unsupported");
            }
            if request == "#" || request.starts_with("#/") || importer.get("browser").is_some() {
                return Err("web_package_exports_unsupported");
            }
            let map = importer
                .get("imports")
                .and_then(Value::as_object)
                .ok_or("unresolved_bare_imports")?;
            let target = map
                .get(request)
                .and_then(Value::as_str)
                .ok_or("web_package_exports_unsupported")?;
            if !target.starts_with("./")
                || unsafe_path(target)
                || target.contains(['?', '#', ':', '*'])
                || invalid_package_segments(target.strip_prefix("./").unwrap_or(target))
            {
                return Err("web_package_exports_unsupported");
            }
            let path =
                relative(base(&source_manifest), target).ok_or("relative_import_outside_root")?;
            if !contains(base(&source_manifest), &path) {
                return Err("relative_import_outside_root");
            }
            return Ok(Resolved {
                target: self.module(path, ts, "")?,
                resolver: "package_imports_literal",
                proof: vec![source_manifest],
                suffix: None,
                resource: false,
                module_url: false,
            });
        }
        let (name, subpath) = package_name(request).ok_or("unresolved_bare_imports")?;
        if !subpath.is_empty() && invalid_package_segments(subpath) {
            return Err("web_package_exports_unsupported");
        }
        let self_reference = importer.get("name").and_then(Value::as_str) == Some(name);
        if self_reference && output_remapping {
            return Err("web_configuration_unsupported");
        }
        let mut proof = vec![source_manifest.clone()];
        let target_manifest = if self_reference {
            source_manifest.clone()
        } else {
            let mut dir = base(&source_manifest).to_vec();
            let mut workspace = None;
            loop {
                self.tick()?;
                let path = join(&dir, b"package.json");
                if self.files.contains_key(&path) {
                    let v = self.config(&path)?;
                    if let Some(w) = v.get("workspaces") {
                        workspace = Some((path, w.clone()));
                        break;
                    }
                }
                if dir.is_empty() {
                    break;
                }
                dir = base(&dir).to_vec()
            }
            let (root, workspaces) = workspace.ok_or("unresolved_bare_imports")?;
            let list = workspaces
                .as_array()
                .or_else(|| workspaces.get("packages").and_then(Value::as_array))
                .ok_or("web_workspace_unsupported")?;
            if list.len() > 128 {
                return Err("web_workspace_unsupported");
            }
            let remembered = self.workspaces.as_ref().and_then(|w| w.get(&root)).cloned();
            let mut matches = match remembered {
                Some(found) => found?.get(name).cloned().unwrap_or_default(),
                None if self.workspaces.is_some() => {
                    let found = self.workspace_members(&root, list);
                    if let Some(w) = self.workspaces.as_mut() {
                        w.insert(root.clone(), found.clone());
                    }
                    found?.get(name).cloned().unwrap_or_default()
                }
                None => self.workspace_matches(&root, list, name)?,
            };
            if matches.len() != 1 {
                return Err(if matches.is_empty() {
                    "unresolved_bare_imports"
                } else {
                    "web_workspace_ambiguous"
                });
            }
            let target = matches.pop().unwrap();
            let v = self.config(&target)?;
            let mut dependency = None;
            for section in [
                "dependencies",
                "devDependencies",
                "peerDependencies",
                "optionalDependencies",
            ] {
                if let Some(s) = importer.get(section).and_then(|v| v.get(name)) {
                    let s = s.as_str().ok_or("web_workspace_dependency_unsupported")?;
                    if dependency.is_some_and(|old| old != s) {
                        return Err("web_workspace_dependency_unsupported");
                    }
                    dependency = Some(s)
                }
            }
            let dep = dependency.ok_or("web_workspace_dependency_unsupported")?;
            let allowed = dep.starts_with("workspace:")
                && matches!(dep.strip_prefix("workspace:"), Some("*" | "^" | "~"))
                || v.get("version").and_then(Value::as_str) == Some(dep)
                || dep
                    .strip_prefix("file:")
                    .and_then(|s| relative(base(&source_manifest), s))
                    .is_some_and(|p| p == base(&target));
            if !allowed {
                return Err("web_workspace_dependency_unsupported");
            }
            proof.push(root);
            target
        };
        let target_package = self.config(&target_manifest)?.clone();
        if target_package.get("browser").is_some() {
            return Err("web_package_exports_unsupported");
        }
        let export_key = if subpath.is_empty() {
            ".".to_string()
        } else {
            format!("./{subpath}")
        };
        let literal = if let Some(exports) = target_package.get("exports") {
            if matches!(mode, "node" | "node10") {
                return Err("web_package_exports_unsupported");
            }
            if let Some(map) = exports.as_object() {
                if map.keys().any(|key| {
                    key != "." && (!key.starts_with("./") || invalid_package_segments(&key[2..]))
                }) {
                    return Err("web_package_exports_unsupported");
                }
            }
            if export_key == "." && exports.is_string() {
                exports.as_str()
            } else {
                exports
                    .as_object()
                    .and_then(|m| m.get(&export_key))
                    .and_then(Value::as_str)
            }
            .ok_or("web_package_exports_unsupported")?
        } else {
            if target_package.get("typesVersions").is_some() {
                return Err("web_package_exports_unsupported");
            }
            if self_reference || !subpath.is_empty() {
                return Err("web_package_exports_unsupported");
            }
            if kind == "type_import" {
                target_package
                    .get("types")
                    .or_else(|| target_package.get("typings"))
                    .and_then(Value::as_str)
                    .ok_or("web_package_exports_unsupported")?
            } else {
                if ["module", "browser", "types", "typings"]
                    .iter()
                    .any(|k| target_package.get(*k).is_some())
                {
                    return Err("web_package_exports_unsupported");
                }
                target_package
                    .get("main")
                    .and_then(Value::as_str)
                    .ok_or("web_package_exports_unsupported")?
            }
        };
        if unsafe_path(literal)
            || invalid_package_segments(literal.strip_prefix("./").unwrap_or(literal))
            || literal.contains(['?', '#', ':', '*'])
            || literal.starts_with('/')
            || (!literal.starts_with("./") && target_package.get("exports").is_some())
        {
            return Err("web_package_exports_unsupported");
        }
        let target =
            relative(base(&target_manifest), literal).ok_or("relative_import_outside_root")?;
        if !contains(base(&target_manifest), &target) {
            return Err("relative_import_outside_root");
        }
        let target = self.module(target, ts, "")?;
        proof.push(target_manifest);
        proof.sort();
        proof.dedup();
        Ok(Resolved {
            target,
            resolver: "workspace_package_literal",
            proof,
            suffix: None,
            resource: false,
            module_url: false,
        })
    }
}
fn last(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}
fn join(base: &[u8], name: &[u8]) -> Vec<u8> {
    if base.is_empty() {
        name.to_vec()
    } else {
        [base, b"/", name].concat()
    }
}
fn unsafe_path(s: &str) -> bool {
    s.contains(['%', '\\'])
        || s.starts_with(' ')
        || s.ends_with(' ')
        || s.chars().any(char::is_control)
        || s.contains(['{', '}'])
}
fn matching<'a>(pattern: &str, s: &'a str) -> Option<&'a str> {
    if let Some((a, b)) = pattern.split_once('*') {
        s.strip_prefix(a)?.strip_suffix(b)
    } else {
        (pattern == s).then_some("")
    }
}
/// Whether one path segment matches a pattern segment whose `*` each match any
/// run of characters (one `*` behaves as in `matching`).
fn wildcard(pattern: &str, s: &str) -> bool {
    let mut parts = pattern.split('*');
    let first = parts.next().unwrap_or("");
    let Some(mut rest) = s.strip_prefix(first) else {
        return false;
    };
    let parts: Vec<&str> = parts.collect();
    let Some((last, middle)) = parts.split_last() else {
        return rest.is_empty();
    };
    for part in middle {
        match rest.find(part) {
            Some(i) => rest = &rest[i + part.len()..],
            None => return false,
        }
    }
    rest.len() >= last.len() && rest.ends_with(last)
}
fn package_name(request: &str) -> Option<(&str, &str)> {
    if request.starts_with('.') || request.is_empty() {
        return None;
    }
    if request.starts_with('@') {
        let i = request.find('/')?;
        if i == 1 {
            return None;
        }
        let end = request[i + 1..]
            .find('/')
            .map(|n| i + 1 + n)
            .unwrap_or(request.len());
        Some((&request[..end], request.get(end + 1..).unwrap_or("")))
    } else {
        let end = request.find('/').unwrap_or(request.len());
        Some((&request[..end], request.get(end + 1..).unwrap_or("")))
    }
}
fn invalid_package_segments(path: &str) -> bool {
    path.split('/')
        .any(|part| matches!(part, "" | "." | ".." | "node_modules"))
}

fn workspace_glob(pattern: &str, path: &str) -> Result<bool, Failure> {
    let pattern = pattern
        .strip_prefix("./")
        .unwrap_or(pattern)
        .trim_end_matches('/');
    if pattern.is_empty()
        || unsafe_path(pattern)
        || pattern
            .split('/')
            .any(|part| matches!(part, "" | "." | ".."))
    {
        return Err("web_workspace_unsupported");
    }
    if !pattern.contains('*') {
        return Ok(pattern == path);
    }
    glob(pattern, path, false)
}

// A small documented glob subset: path segments with one *, and whole ** segments.
// With `several`, a segment may hold several *, each matching any characters but
// `/` (TypeScript `include`/`exclude` patterns such as `**/*.test.*`).
fn glob(pattern: &str, path: &str, several: bool) -> Result<bool, Failure> {
    if pattern.len() > 4096 || path.len() > 4096 {
        return Err("web_configuration_unsupported");
    }
    let p: Vec<_> = pattern.trim_start_matches("./").split('/').collect();
    let s: Vec<_> = path.split('/').collect();
    if p.len() > 64 || s.len() > 128 {
        return Err("web_configuration_unsupported");
    }
    if !several && p.iter().any(|x| *x != "**" && x.matches('*').count() > 1) {
        return Err("web_configuration_unsupported");
    }
    if !pattern.contains('*') {
        return Ok(
            path == pattern || path.starts_with(&format!("{}/", pattern.trim_end_matches('/')))
        );
    }
    let mut previous = vec![false; s.len() + 1];
    previous[0] = true;
    for segment in p {
        let mut next = vec![false; s.len() + 1];
        if segment == "**" {
            next[0] = previous[0];
            for j in 1..=s.len() {
                next[j] = previous[j] || next[j - 1]
            }
        } else {
            for j in 1..=s.len() {
                next[j] = previous[j - 1] && wildcard(segment, s[j - 1])
            }
        }
        previous = next
    }
    Ok(previous[s.len()])
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_referenced_project_without_include_covers_only_its_own_directory() {
        let configs = [
            (
                "tsconfig.json",
                serde_json::json!({"files": [], "references": [{"path": "./app"}]}),
            ),
            (
                "app/tsconfig.json",
                serde_json::json!({"compilerOptions": {
                "baseUrl": ".", "moduleResolution": "bundler", "paths": {"@/*": ["src/*"]}}}),
            ),
        ];
        let mut files = BTreeMap::new();
        let mut parsed = BTreeMap::new();
        for (path, config) in configs {
            files.insert(path.as_bytes().to_vec(), "regular");
            parsed.insert(
                path.as_bytes().to_vec(),
                Arc::new(Parsed {
                    config: Some(config),
                    ..Parsed::default()
                }),
            );
        }
        for path in ["app/src/util.ts", "app/src/main.ts", "scripts/build.ts"] {
            files.insert(path.as_bytes().to_vec(), "regular");
        }
        let deadline = Instant::now() + std::time::Duration::from_secs(10);
        let mut resolver = Resolver::new(&files, &parsed, deadline).with_project_references();
        // Inside the referenced project, its alias applies.
        let inside = resolver.resolve(b"app/src/main.ts", "@/util", "import");
        assert_eq!(
            inside.ok().map(|r| r.target),
            Some(b"app/src/util.ts".to_vec())
        );
        // Outside it, the project's default `**/*` does not reach: no claim.
        assert!(resolver
            .resolve(b"scripts/build.ts", "@/util", "import")
            .is_err());
        // Without the architecture mode, references stay unsupported.
        let mut plain = Resolver::new(&files, &parsed, deadline);
        assert!(plain
            .resolve(b"app/src/main.ts", "@/util", "import")
            .is_ok());
        assert!(matches!(
            plain.resolve(b"scripts/build.ts", "@/util", "import"),
            Err("web_configuration_unsupported")
        ));
    }

    #[test]
    fn several_stars_in_a_segment_match_only_when_allowed() {
        assert!(glob("**/*.test.*", "src/a/b.test.ts", true).unwrap());
        assert!(!glob("**/*.test.*", "src/a/b.ts", true).unwrap());
        assert!(!glob("**/*.test.*", "src/a.test", true).unwrap());
        assert!(glob("src/**/*", "src/x.ts", true).unwrap());
        assert!(matches!(
            glob("**/*.test.*", "a.test.ts", false),
            Err("web_configuration_unsupported")
        ));
        assert!(
            wildcard("*.spec.*", "a.spec.ts") && !wildcard("*a*a", "a") && wildcard("*a*a", "aa")
        );
    }
    #[test]
    fn inherited_profiles_cannot_exceed_cache_or_chain_limits_on_unwind() {
        let mut files = BTreeMap::new();
        let mut parsed = BTreeMap::new();
        for n in 0..20 {
            let raw = format!("config{n}.json").into_bytes();
            files.insert(raw.clone(), "regular");
            let config = if n == 0 {
                serde_json::json!({})
            } else {
                serde_json::json!({"extends":format!("./config{}.json", n - 1)})
            };
            parsed.insert(
                raw,
                Arc::new(Parsed {
                    config: Some(config),
                    ..Parsed::default()
                }),
            );
        }
        let mut resolver = Resolver::new(
            &files,
            &parsed,
            Instant::now() + std::time::Duration::from_secs(10),
        );
        for n in 0..20 {
            let result = resolver.profile(format!("config{n}.json").as_bytes(), &mut vec![]);
            assert_eq!(result.is_ok(), n < 16);
        }
        assert!(resolver
            .profiles
            .values()
            .all(|p| p.as_ref().unwrap().proof.len() <= 16));
        resolver.profiles.clear();
        for n in 0..499 {
            resolver.profiles.insert(
                format!("cached{n}.json").into_bytes(),
                Ok(Profile::default()),
            );
        }
        assert!(resolver.profile(b"config2.json", &mut vec![]).is_err());
        assert_eq!(resolver.profiles.len(), 500);
    }

    #[test]
    fn exhausted_configuration_budget_keeps_rejecting_new_scopes_without_growth() {
        let mut files = BTreeMap::from([(b"lib/Store.ts".to_vec(), "regular")]);
        let mut parsed = BTreeMap::new();
        for n in 0..600 {
            let raw = format!("areas/{n}/tsconfig.json").into_bytes();
            files.insert(raw.clone(), "regular");
            parsed.insert(raw, Arc::new(Parsed { config: Some(serde_json::json!({"compilerOptions":{"paths":{"@store":["../../lib/Store.ts"]}}})), ..Parsed::default() }));
        }
        let mut resolver = Resolver::new(
            &files,
            &parsed,
            Instant::now() + std::time::Duration::from_secs(10),
        );
        for n in 0..600 {
            let source = format!("areas/{n}/View.ts").into_bytes();
            let result = resolver.resolve(&source, "@store", "import");
            if n < 500 {
                assert_eq!(result.unwrap().target, b"lib/Store.ts");
            } else {
                assert!(matches!(result, Err("web_configuration_unsupported")));
            }
        }
        assert_eq!(resolver.profiles.len(), 500);
        assert!(resolver.resolved_bytes <= 1024 * 1024);
    }
}
