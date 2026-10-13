//! SM06.2: Cargo declarations. A package is an unhomed `application` when it has a
//! binary, otherwise a `library`. Each binary — explicit `[[bin]]` (any `path`) or
//! implicit (`src/main.rs`, `src/bin/*.rs`, `src/bin/*/main.rs`) — is an
//! `application` under its package. A `[workspace]` is a `cargo` context whose
//! members (listed, the root package, and path dependencies inside it) occur in it.
//! Path dependencies, including `workspace = true` inheritance, are `references`,
//! with predicates kept as conditions: optional dependencies get
//! `feature_enabled`, `cfg(...)` or triple targets get `target_matches`, and dev
//! and build dependencies get `build_scope`. Nothing is built or evaluated.

use super::canonical;
use super::model::*;
use super::packages::{
    b64, bounded_patterns, inside, join, normalize, parent_dir, record_id, text, toml_index,
    Builder, Cite,
};
use super::text::{check_text, encode_path, is_safe_relative};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};

type Span = (usize, usize);

/// Table and key names compared without quotes, so `target.'cfg(unix)'` and the
/// parsed `cfg(unix)` agree.
fn bare(s: &str) -> String {
    s.replace(['\'', '"'], "")
}

struct Manifest {
    path: Vec<u8>,
    dir: Vec<u8>,
    toml: toml::Value,
    /// `(bare table, key)` → line span, and `(bare table, "")` → header line.
    lines: HashMap<(String, String), Span>,
    /// Each `[[bin]]` table, header to last line, in file order.
    bin_tables: Vec<Span>,
}

impl Manifest {
    fn name(&self) -> Option<String> {
        self.toml
            .get("package")?
            .get("name")?
            .as_str()
            .map(str::to_owned)
    }
    fn workspace(&self) -> Option<&toml::value::Table> {
        self.toml.get("workspace").and_then(toml::Value::as_table)
    }
    /// `key = …` in `[table]`, a `[table.key]` header, or the `[table]` header.
    fn line(&self, table: &str, key: &str) -> Option<Span> {
        let table = bare(table);
        let get = |t: &str, k: &str| self.lines.get(&(t.to_owned(), k.to_owned())).copied();
        if key.is_empty() {
            return get(&table, "");
        }
        get(&table, key).or_else(|| get(&format!("{table}.{key}"), ""))
    }
}

/// Spans of `[[bin]]` tables: from the header to the last non-blank line.
fn bin_tables(source: &[u8]) -> Vec<Span> {
    let mut out = Vec::new();
    let mut open: Option<Span> = None;
    let mut offset = 0;
    for line in source.split(|b| *b == b'\n') {
        let start = offset;
        offset += line.len() + 1;
        let text = String::from_utf8_lossy(line);
        let trimmed = text.trim();
        if trimmed.starts_with('[') {
            out.extend(open.take());
            if trimmed.split('#').next().unwrap_or("").trim() == "[[bin]]" {
                open = Some((start, start + line.len()));
            }
        } else if let Some(span) = open.as_mut() {
            if !trimmed.is_empty() && !trimmed.starts_with('#') {
                span.1 = start + line.len();
            }
        }
    }
    out.extend(open);
    out
}

fn package_id(dir: &[u8]) -> String {
    record_id("cargo", format!("pkg:{}", b64(dir)))
}

/// One dependency entry with a local path.
struct Dependency<'m> {
    section: String,
    key: &'m str,
    table: &'m toml::value::Table,
    target: Option<String>,
    scope: Option<&'static str>,
    dir: Vec<u8>,
}

/// A binary: name, main file, and the `[[bin]]` table declaring it, if any.
struct Binary {
    name: String,
    file: Vec<u8>,
    table: Option<Span>,
}

pub(super) struct Cargo {
    manifests: Vec<Manifest>,
    /// Package directory → index into `manifests`.
    packages: BTreeMap<Vec<u8>, usize>,
    /// Member directory → its workspace context.
    membership: BTreeMap<Vec<u8>, String>,
    /// Member directory → index of its workspace manifest.
    workspace_of: BTreeMap<Vec<u8>, usize>,
    binaries: BTreeMap<Vec<u8>, Vec<Binary>>,
}

impl Cargo {
    pub(super) fn present(&self) -> bool {
        !self.manifests.is_empty()
    }

    pub(super) fn read(b: &mut Builder) -> Cargo {
        let mut manifests = Vec::new();
        for (path, bytes) in &b.inventory.kept {
            if path.rsplit(|c| *c == b'/').next() != Some(b"Cargo.toml") {
                continue;
            }
            match std::str::from_utf8(bytes)
                .ok()
                .and_then(|s| s.parse::<toml::Value>().ok())
            {
                Some(toml) => {
                    let mut raw: Vec<((String, String), Span)> =
                        toml_index(bytes).into_iter().collect();
                    raw.sort_by_key(|(_, span)| *span);
                    let mut lines = HashMap::new();
                    for ((table, key), span) in raw {
                        lines.entry((bare(&table), bare(&key))).or_insert(span);
                    }
                    manifests.push(Manifest {
                        path: path.clone(),
                        dir: parent_dir(path),
                        toml,
                        lines,
                        bin_tables: bin_tables(bytes),
                    });
                }
                None => b.note(
                    "cargo",
                    "unsupported_construct",
                    "This Cargo.toml is not valid TOML.".into(),
                    Some(path),
                ),
            }
        }
        let packages: BTreeMap<Vec<u8>, usize> = manifests
            .iter()
            .enumerate()
            .filter(|(_, m)| m.name().is_some())
            .map(|(i, m)| (m.dir.clone(), i))
            .collect();
        let roots: BTreeSet<&[u8]> = manifests
            .iter()
            .filter(|m| m.workspace().is_some())
            .map(|m| m.dir.as_slice())
            .collect();
        let mut cargo = Cargo {
            manifests: Vec::new(),
            packages: BTreeMap::new(),
            membership: BTreeMap::new(),
            workspace_of: BTreeMap::new(),
            binaries: BTreeMap::new(),
        };
        for (index, manifest) in manifests.iter().enumerate() {
            let Some(workspace) = manifest.workspace() else {
                continue;
            };
            let list = |key: &str| -> Vec<String> {
                workspace
                    .get(key)
                    .and_then(toml::Value::as_array)
                    .map_or_else(Vec::new, |a| {
                        a.iter()
                            .filter_map(|v| v.as_str().map(str::to_owned))
                            .collect()
                    })
            };
            let patterns = bounded_patterns(b, "cargo", list("members"), &manifest.path);
            let excludes = bounded_patterns(b, "cargo", list("exclude"), &manifest.path);
            let context_id = record_id("cargo", format!("ws:{}", b64(&manifest.dir)));
            // Named by its directory, or by the root package at the repository root.
            let folder = manifest
                .dir
                .rsplit(|c| *c == b'/')
                .next()
                .filter(|f| !f.is_empty())
                .map(|f| String::from_utf8_lossy(f).into_owned());
            let name = folder
                .or_else(|| manifest.name())
                .unwrap_or_else(|| "workspace".into());
            let created = b.context(
                "cargo",
                Context {
                    id: context_id.clone(),
                    kind: ContextKind::Cargo,
                    name: text(&name, 256, "workspace"),
                    adapter: "cargo".into(),
                    inputs: vec![encode_path(&manifest.path)],
                    is_default: false,
                    profiles: Vec::new(),
                    parent_id: None,
                    instantiated_by: None,
                },
            );
            if !created {
                continue;
            }
            // A package belongs to one workspace; a nested `[workspace]` is its own root.
            let eligible = |dir: &[u8], membership: &BTreeMap<Vec<u8>, String>| {
                packages.contains_key(dir)
                    && !membership.contains_key(dir)
                    && (dir == manifest.dir.as_slice() || !roots.contains(dir))
            };
            let mut members: Vec<Vec<u8>> = Vec::new();
            let mut seen: BTreeSet<Vec<u8>> = BTreeSet::new();
            if eligible(&manifest.dir, &cargo.membership) {
                members.push(manifest.dir.clone()); // the root package is a member
                seen.insert(manifest.dir.clone());
            }
            for pattern in &patterns {
                let pattern = pattern.trim_end_matches('/');
                if pattern == "." || pattern.is_empty() {
                    continue; // the root package, already a member
                }
                let mut matched = 0;
                for dir in packages.keys() {
                    if b.matching_spent() {
                        break;
                    }
                    if b.matches("cargo", &manifest.dir, pattern, dir)
                        && !b.excluded("cargo", &manifest.dir, &excludes, dir)
                    {
                        matched += 1;
                        if eligible(dir, &cargo.membership) && seen.insert(dir.clone()) {
                            members.push(dir.clone());
                        }
                    }
                }
                if matched == 0 && !b.matching_spent() {
                    b.note(
                        "cargo",
                        "workspace_glob_unmatched",
                        format!("Workspace member pattern {pattern} matches no package."),
                        Some(&manifest.path),
                    );
                }
            }
            // Path dependencies inside the workspace directory are members too.
            // Each package is a member of one workspace, so this visits it once.
            let mut queue: VecDeque<Vec<u8>> = members.iter().cloned().collect();
            while let Some(dir) = queue.pop_front() {
                let member = &manifests[packages[&dir]];
                for dependency in dependencies(member, Some(manifest)) {
                    if inside(&manifest.dir, &dependency.dir).is_none()
                        || !eligible(&dependency.dir, &cargo.membership)
                        || seen.contains(&dependency.dir)
                        || b.excluded("cargo", &manifest.dir, &excludes, &dependency.dir)
                    {
                        continue;
                    }
                    if seen.insert(dependency.dir.clone()) {
                        members.push(dependency.dir.clone());
                        queue.push_back(dependency.dir);
                    }
                }
            }
            for member in members {
                cargo.membership.insert(member.clone(), context_id.clone());
                cargo.workspace_of.insert(member, index);
            }
        }
        let files: BTreeSet<&[u8]> = b
            .inventory
            .entries
            .iter()
            .map(|e| e.path.as_slice())
            .collect();
        for (dir, &index) in &packages {
            cargo
                .binaries
                .insert(dir.clone(), binaries(&manifests[index], &files));
        }
        cargo.manifests = manifests;
        cargo.packages = packages;
        cargo
    }

    pub(super) fn packages(&self, b: &mut Builder) {
        for (dir, &index) in &self.packages {
            let manifest = &self.manifests[index];
            let id = package_id(dir);
            let kind = if self.binaries[dir].is_empty() {
                EntityKind::Library
            } else {
                EntityKind::Application
            };
            let span = manifest
                .line("package", "name")
                .or(manifest.line("package", ""));
            let name = text(&manifest.name().unwrap_or_default(), 256, "package");
            if b.entity(
                "cargo",
                id.clone(),
                kind,
                name,
                vec![encode_path(dir)],
                (&manifest.path, span),
                None,
                None,
            ) {
                if let Some(context) = self.membership.get(dir) {
                    b.occurrence(&id, context);
                }
            }
        }
    }

    pub(super) fn binaries(&self, b: &mut Builder) {
        for (dir, binaries) in &self.binaries {
            let package = package_id(dir);
            if !b.entity_ids.contains(&package) {
                continue;
            }
            let manifest = &self.manifests[self.packages[dir]];
            for binary in binaries {
                let id = record_id(
                    "cargo",
                    format!(
                        "bin:{}:{}",
                        b64(dir),
                        URL_SAFE_NO_PAD.encode(binary.name.as_bytes())
                    ),
                );
                // A `[[bin]]` table cites itself; an implicit binary cites its main file.
                let main_file = is_safe_relative(&binary.file) && b.has_file(&binary.file);
                let cite: Cite = match (binary.table, main_file) {
                    (Some(span), _) => (&manifest.path, Some(span)),
                    (None, true) => (&binary.file, None),
                    (None, false) => (&manifest.path, manifest.line("package", "name")),
                };
                let owned = if is_safe_relative(&binary.file) {
                    vec![encode_path(&binary.file)]
                } else {
                    Vec::new()
                };
                if b.entity(
                    "cargo",
                    id.clone(),
                    EntityKind::Application,
                    text(&binary.name, 256, "binary"),
                    owned,
                    cite,
                    None,
                    None,
                ) {
                    b.relation("cargo", Family::Contains, &package, &id, None, Vec::new());
                }
            }
        }
    }

    /// Path dependencies (and inherited workspace paths) as `references`, with the
    /// optional, target and scope predicates as conditions.
    pub(super) fn references(&self, b: &mut Builder) {
        for (dir, &index) in &self.packages {
            let manifest = &self.manifests[index];
            let source = package_id(dir);
            if !b.entity_ids.contains(&source) {
                continue;
            }
            let package_name = manifest.name().unwrap_or_default();
            // `dep:<name>` → the features that enable it, in one pass.
            let mut enabled_by: HashMap<&str, Vec<&str>> = HashMap::new();
            for (feature, list) in manifest
                .toml
                .get("features")
                .and_then(toml::Value::as_table)
                .into_iter()
                .flatten()
            {
                for item in list
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(toml::Value::as_str)
                {
                    if let Some(name) = item.strip_prefix("dep:") {
                        let features = enabled_by.entry(name).or_default();
                        if features.last() != Some(&feature.as_str()) {
                            features.push(feature);
                        }
                    }
                }
            }
            let workspace = self.workspace_of.get(dir).map(|&w| &self.manifests[w]);
            for dependency in dependencies(manifest, workspace) {
                if dependency.dir == *dir || !self.packages.contains_key(&dependency.dir) {
                    continue;
                }
                let flag = |kind, subject: String| Condition {
                    kind,
                    subject,
                    value: None,
                    negated: false,
                };
                let mut conditions = Vec::new();
                if dependency
                    .table
                    .get("optional")
                    .and_then(toml::Value::as_bool)
                    == Some(true)
                {
                    let enabling = enabled_by
                        .get(dependency.key)
                        .map_or(&[][..], Vec::as_slice);
                    conditions.push(match enabling {
                        // Without a `dep:` use, Cargo defines an implicit feature named after it.
                        [] => flag(
                            ConditionKind::FeatureEnabled,
                            format!("{package_name}/{}", dependency.key),
                        ),
                        [one] => flag(
                            ConditionKind::FeatureEnabled,
                            format!("{package_name}/{one}"),
                        ),
                        many => flag(
                            ConditionKind::Expression,
                            format!(
                                "any of features {}",
                                many.iter()
                                    .map(|f| format!("{package_name}/{f}"))
                                    .collect::<Vec<_>>()
                                    .join(", ")
                            ),
                        ),
                    });
                }
                if let Some(target) = &dependency.target {
                    conditions.push(flag(ConditionKind::TargetMatches, target.clone()));
                }
                if let Some(scope) = dependency.scope {
                    conditions.push(flag(ConditionKind::BuildScope, scope.into()));
                }
                // A subject the text grammar refuses is dropped, never the relation.
                conditions.retain(|c| check_text(&c.subject, 1, 256, "condition").is_ok());
                conditions.sort_by_key(|c| canonical::condition(c).bytes());
                conditions.dedup();
                let cite = (
                    manifest.path.as_slice(),
                    manifest.line(&dependency.section, dependency.key),
                );
                b.relation(
                    "cargo",
                    Family::References,
                    &source,
                    &package_id(&dependency.dir),
                    Some(cite),
                    conditions,
                );
            }
        }
    }
}

/// Every dependency entry of `manifest` that names a local path, directly or
/// through `workspace = true` inheritance from `workspace`.
fn dependencies<'m>(
    manifest: &'m Manifest,
    workspace: Option<&'m Manifest>,
) -> Vec<Dependency<'m>> {
    const SECTIONS: [(&str, Option<&str>); 3] = [
        ("dependencies", None),
        ("dev-dependencies", Some("dev")),
        ("build-dependencies", Some("build")),
    ];
    let mut sections: Vec<(
        String,
        &toml::value::Table,
        Option<String>,
        Option<&'static str>,
    )> = Vec::new();
    for (section, scope) in SECTIONS {
        if let Some(table) = manifest.toml.get(section).and_then(toml::Value::as_table) {
            sections.push((section.to_owned(), table, None, scope));
        }
    }
    for (spec, target) in manifest
        .toml
        .get("target")
        .and_then(toml::Value::as_table)
        .into_iter()
        .flatten()
    {
        for (section, scope) in SECTIONS {
            if let Some(table) = target.get(section).and_then(toml::Value::as_table) {
                sections.push((
                    format!("target.{spec}.{section}"),
                    table,
                    Some(spec.clone()),
                    scope,
                ));
            }
        }
    }
    let mut out = Vec::new();
    for (section, table, target, scope) in sections {
        for (key, entry) in table {
            let Some(entry) = entry.as_table() else {
                continue;
            };
            let dir = if let Some(path) = entry.get("path").and_then(toml::Value::as_str) {
                normalize(&join(&manifest.dir, path.as_bytes()))
            } else if entry.get("workspace").and_then(toml::Value::as_bool) == Some(true) {
                workspace.and_then(|ws| {
                    let inherited = ws.workspace()?.get("dependencies")?.get(key.as_str())?;
                    normalize(&join(&ws.dir, inherited.get("path")?.as_str()?.as_bytes()))
                })
            } else {
                None
            };
            if let Some(dir) = dir {
                out.push(Dependency {
                    section: section.clone(),
                    key,
                    table: entry,
                    target: target.clone(),
                    scope,
                    dir,
                });
            }
        }
    }
    out
}

/// The package's binaries, explicit then implicit, without duplicate names or files.
fn binaries(manifest: &Manifest, files: &BTreeSet<&[u8]>) -> Vec<Binary> {
    let dir = &manifest.dir;
    let name = manifest.name().unwrap_or_default();
    let mut out: Vec<Binary> = Vec::new();
    let mut names: BTreeSet<String> = BTreeSet::new();
    let mut taken: BTreeSet<Vec<u8>> = BTreeSet::new();
    let declared = manifest
        .toml
        .get("bin")
        .and_then(toml::Value::as_array)
        .map_or(&[][..], Vec::as_slice);
    // Tables line up with `[[bin]]` headers unless some are written inline.
    let tables = (manifest.bin_tables.len() == declared.len()).then_some(&manifest.bin_tables);
    for (i, bin) in declared.iter().enumerate() {
        let Some(bin_name) = bin.get("name").and_then(toml::Value::as_str) else {
            continue;
        };
        let file = match bin.get("path").and_then(toml::Value::as_str) {
            Some(path) => join(dir, path.as_bytes()),
            None => [
                format!("src/bin/{bin_name}.rs"),
                format!("src/bin/{bin_name}/main.rs"),
            ]
            .into_iter()
            .map(|p| join(dir, p.as_bytes()))
            .find(|f| files.contains(f.as_slice()))
            .unwrap_or_else(|| {
                if bin_name == name {
                    join(dir, b"src/main.rs")
                } else {
                    join(dir, format!("src/bin/{bin_name}.rs").as_bytes())
                }
            }),
        };
        if !names.insert(bin_name.to_owned()) {
            continue;
        }
        let file = normalize(&file).unwrap_or_default();
        taken.insert(file.clone());
        out.push(Binary {
            name: bin_name.to_owned(),
            file,
            table: tables.map(|t| t[i]),
        });
    }
    let autobins = manifest
        .toml
        .get("package")
        .and_then(|p| p.get("autobins"))
        .and_then(toml::Value::as_bool)
        != Some(false);
    if !autobins {
        return out;
    }
    let mut implicit: Vec<(String, Vec<u8>)> = Vec::new();
    let main = join(dir, b"src/main.rs");
    if files.contains(main.as_slice()) {
        implicit.push((name.clone(), main));
    }
    let bin_dir = join(dir, b"src/bin/");
    let mut found: Vec<(String, Vec<u8>)> = files
        .range(bin_dir.as_slice()..)
        .take_while(|f| f.starts_with(&bin_dir))
        .filter_map(|f| {
            match f[bin_dir.len()..]
                .split(|c| *c == b'/')
                .collect::<Vec<_>>()
                .as_slice()
            {
                [file] if file.len() > 3 && file.ends_with(b".rs") => Some((
                    String::from_utf8_lossy(&file[..file.len() - 3]).into_owned(),
                    f.to_vec(),
                )),
                [folder, b"main.rs"] => {
                    Some((String::from_utf8_lossy(folder).into_owned(), f.to_vec()))
                }
                _ => None,
            }
        })
        .collect();
    found.sort();
    implicit.extend(found);
    for (bin_name, file) in implicit {
        if !names.contains(&bin_name) && taken.insert(file.clone()) {
            names.insert(bin_name.clone());
            out.push(Binary {
                name: bin_name,
                file,
                table: None,
            });
        }
    }
    out
}
