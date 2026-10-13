//! SM06.1: JavaScript/TypeScript (`package.json`) and Python (`pyproject.toml`)
//! package declarations. Packages are unhomed `application`/`library` entities that
//! own their directory; a workspace root that only aggregates members is a context
//! (`npm` or `python`) whose members occur in it; scripts are opaque `build_step`
//! entities; local dependencies are `references`. Every claim cites the bytes that
//! declare it. Nothing here evaluates code or runs a package manager.

use super::canonical;
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::text::{check_text, encode_path, owns, redact, sanitize_text};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
pub struct Declarations {
    pub entities: Vec<Entity>,
    pub relations: Vec<Relation>,
    pub evidence: Vec<Evidence>,
    pub contexts: Vec<Context>,
    pub occurrences: Vec<Occurrence>,
    /// Notes per adapter (`npm`, `python`), for that adapter's coverage record.
    pub notes: BTreeMap<&'static str, Vec<Note>>,
    pub counts: BTreeMap<&'static str, (u64, u64)>,
}

/// Frameworks whose presence in `dependencies`, with a start or dev script, makes a
/// package runnable. Names and descriptions never decide a kind.
const FRAMEWORKS: &[&str] = &[
    "react",
    "react-dom",
    "next",
    "express",
    "@docusaurus/core",
    "vue",
    "nuxt",
    "svelte",
    "@sveltejs/kit",
    "@angular/core",
    "fastify",
    "koa",
    "@nestjs/core",
    "hono",
    "@remix-run/react",
    "@remix-run/node",
    "astro",
    "solid-js",
    "preact",
    "gatsby",
    "electron",
];

fn b64(raw: &[u8]) -> String {
    if raw.is_empty() {
        ".".into()
    } else {
        URL_SAFE_NO_PAD.encode(raw)
    }
}

fn text(raw: &str, limit: usize, fallback: &str) -> String {
    let value = redact(&sanitize_text(raw.as_bytes(), limit));
    if check_text(&value, 1, limit, "text").is_ok() {
        value
    } else {
        fallback.into()
    }
}

fn parent_dir(path: &[u8]) -> Vec<u8> {
    path.iter()
        .rposition(|b| *b == b'/')
        .map(|i| path[..i].to_vec())
        .unwrap_or_default()
}

fn join(dir: &[u8], name: &[u8]) -> Vec<u8> {
    if dir.is_empty() {
        name.to_vec()
    } else {
        [dir, b"/", name].concat()
    }
}

/// Byte spans of JSON object members up to depth 2: `(key path, member start, value end)`.
fn json_members(source: &[u8]) -> Vec<(Vec<String>, usize, usize)> {
    let mut out = Vec::new();
    let mut stack: Vec<(bool, Option<String>)> = Vec::new(); // (is object, key of this container)
    let mut pending_key: Option<(String, usize)> = None;
    let mut open: Vec<(Vec<String>, usize)> = Vec::new(); // members awaiting their value end
    let mut i = 0;
    let path = |stack: &Vec<(bool, Option<String>)>| {
        stack
            .iter()
            .filter_map(|(_, k)| k.clone())
            .collect::<Vec<String>>()
    };
    while i < source.len() {
        match source[i] {
            b'"' => {
                let start = i;
                i += 1;
                while i < source.len() && source[i] != b'"' {
                    if source[i] == b'\\' {
                        i += 1;
                    }
                    i += 1;
                }
                let raw = &source[start..=i.min(source.len() - 1)];
                let value: Option<String> = serde_json::from_slice(raw).ok();
                let mut j = i + 1;
                while j < source.len() && source[j].is_ascii_whitespace() {
                    j += 1;
                }
                if stack.last().is_some_and(|(object, _)| *object)
                    && source.get(j) == Some(&b':')
                    && pending_key.is_none()
                {
                    pending_key = value.map(|k| (k, start));
                    i = j;
                } else if let Some((key, start)) = pending_key.take() {
                    // A string value completes its member.
                    let mut p = path(&stack);
                    p.push(key);
                    if p.len() <= 2 {
                        out.push((p, start, i + 1));
                    }
                }
            }
            b'{' | b'[' => {
                let key = pending_key.take();
                if let Some((key, start)) = &key {
                    let mut p = path(&stack);
                    p.push(key.clone());
                    open.push((p, *start));
                }
                stack.push((source[i] == b'{', key.map(|(k, _)| k)));
            }
            b'}' | b']' => {
                if let Some((_, Some(_))) = stack.pop() {
                    if let Some((p, start)) = open.pop() {
                        if p.len() <= 2 {
                            out.push((p, start, i + 1));
                        }
                    }
                }
            }
            b',' | b'\n' | b'\r' | b'\t' | b' ' | b':' => {}
            _ => {
                // A literal value (number, true, false, null) completes its member.
                if let Some((key, start)) = pending_key.take() {
                    let mut end = i;
                    while end < source.len() && !matches!(source[end], b',' | b'}' | b']' | b'\n') {
                        end += 1;
                    }
                    let mut p = path(&stack);
                    p.push(key);
                    if p.len() <= 2 {
                        out.push((p, start, end));
                    }
                    i = end.saturating_sub(1);
                }
            }
        }
        i += 1;
    }
    out
}

/// Line span of a TOML key within a table: `(start, end)` of the `key = …` line.
fn toml_line(source: &[u8], table: &str, key: &str) -> Option<(usize, usize)> {
    let mut current = String::new();
    let mut offset = 0;
    for line in source.split(|b| *b == b'\n') {
        let start = offset;
        offset += line.len() + 1;
        let text = String::from_utf8_lossy(line);
        let trimmed = text.trim();
        if trimmed.starts_with('[') {
            current = trimmed
                .trim_matches(|c| c == '[' || c == ']')
                .trim()
                .to_owned();
            if key.is_empty() && current == table {
                return Some((start, start + line.len()));
            }
            continue;
        }
        if current == table && !key.is_empty() {
            if let Some((k, _)) = trimmed.split_once('=') {
                if k.trim().trim_matches('"') == key {
                    return Some((start, start + line.len()));
                }
            }
        }
    }
    None
}

/// Records an adapter may add before it stops with an `analysis_budget` note;
/// together they stay well inside the publication's decode limits.
const MAX_DECLARED_ENTITIES: usize = 40_000;
const MAX_DECLARED_RELATIONS: usize = 80_000;
const MAX_DECLARED_CONTEXTS: usize = 500;
const MAX_WORKSPACE_PATTERNS: usize = 256;
const MAX_PATTERN_BYTES: usize = 1024;

/// `<adapter>:<local>`, or a hashed local part when the key would exceed the
/// identifier limit (a very long path or script name).
fn record_id(adapter: &str, local: String) -> String {
    let id = format!("{adapter}:{local}");
    if id.len() <= super::text::MAX_ID_BYTES {
        return id;
    }
    use sha2::{Digest, Sha256};
    format!("{adapter}:h.{:x}", Sha256::digest(local.as_bytes()))
}

struct Builder<'a> {
    inventory: &'a Inventory,
    out: Declarations,
    digests: BTreeMap<&'a [u8], [u8; 32]>,
    evidence_ids: BTreeSet<String>,
    relation_ids: BTreeSet<String>,
    entity_ids: BTreeSet<String>,
    budget_noted: BTreeSet<&'static str>,
}

impl Builder<'_> {
    /// Whether one more record of this sort fits; notes the first refusal.
    fn room(&mut self, adapter: &'static str, entities: bool) -> bool {
        let fits = if entities {
            self.out.entities.len() < MAX_DECLARED_ENTITIES
        } else {
            self.out.relations.len() < MAX_DECLARED_RELATIONS
        };
        if !fits && self.budget_noted.insert(adapter) {
            self.note(
                adapter,
                "analysis_budget",
                "Some declarations are not shown: the declaration budget is spent.".into(),
                None,
            );
        }
        fits
    }

    /// Evidence for `[start, end)` of `path`, or path-only evidence.
    fn evidence(&mut self, path: &[u8], span: Option<(usize, usize)>) -> String {
        let digest = format!(
            "sha256:{}",
            self.digests
                .get(path)
                .map(|d| d.iter().map(|b| format!("{b:02x}")).collect::<String>())
                .unwrap_or_default()
        );
        let source = self.inventory.kept.get(path);
        let (start, end) = match (span, source) {
            (Some((s, e)), Some(bytes)) if s < e && e <= bytes.len() => (s, e),
            _ => (0, 0),
        };
        let lines = |at: usize| {
            source.map_or(1, |b| {
                1 + b[..at.min(b.len())].iter().filter(|c| **c == b'\n').count() as u64
            })
        };
        let mut evidence = Evidence {
            id: String::new(),
            path: encode_path(path),
            digest,
            start: start as u64,
            end: end as u64,
            line_start: if end == 0 { 1 } else { lines(start) },
            line_end: if end == 0 {
                1
            } else {
                lines(end.saturating_sub(1).max(start))
            },
        };
        evidence.id = canonical::evidence_id(&evidence);
        let id = evidence.id.clone();
        if self.evidence_ids.insert(id.clone()) {
            self.out.evidence.push(evidence);
        }
        id
    }

    fn proof(&mut self, path: &[u8], span: Option<(usize, usize)>) -> Vec<ProofStep> {
        vec![ProofStep {
            evidence_id: self.evidence(path, span),
            claim: None,
        }]
    }

    fn relation(
        &mut self,
        adapter: &str,
        family: Family,
        source: &str,
        target: &str,
        proof: Vec<ProofStep>,
        conditions: Vec<Condition>,
    ) {
        let mut r = Relation {
            id: String::new(),
            family,
            source: source.into(),
            target: target.into(),
            adapter: adapter.into(),
            evidence_count: proof.len() as u64,
            proof,
            context_id: None,
            label: None,
            protocol: None,
            conditions,
        };
        r.id = canonical::relation_id(&r);
        if self.relation_ids.insert(r.id.clone()) {
            self.out.relations.push(r);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn entity(
        &mut self,
        id: String,
        kind: EntityKind,
        name: String,
        adapter: &str,
        owned: Vec<String>,
        proof: Vec<ProofStep>,
        context: Option<String>,
        unresolved: Option<&str>,
    ) {
        self.entity_ids.insert(id.clone());
        self.out.entities.push(Entity {
            id,
            kind,
            name,
            adapter: adapter.into(),
            owned_paths: owned,
            evidence_count: proof.len() as u64,
            proof,
            context_id: context,
            detail: None,
            reference: None,
            technology: None,
            unresolved: unresolved.map(str::to_owned),
            legacy_area_key: None,
        });
    }

    fn note(&mut self, adapter: &'static str, code: &str, message: String, path: Option<&[u8]>) {
        self.out.notes.entry(adapter).or_default().push(Note {
            code: code.into(),
            message: text(&message, 512, "Declaration not analyzed."),
            path: path.map(encode_path),
            subject_id: None,
            evidence_ids: Vec::new(),
        });
    }
}

/// Matches a workspace glob (`*` within one segment, `**` across segments) in
/// polynomial time: a two-pointer wildcard match per segment and a memoized walk
/// over segments.
fn glob(pattern: &[u8], path: &[u8]) -> bool {
    let pattern: Vec<&[u8]> = pattern
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty() && *p != b".")
        .collect();
    let path: Vec<&[u8]> = path.split(|b| *b == b'/').collect();
    fn segment(p: &[u8], s: &[u8]) -> bool {
        let (mut i, mut j) = (0, 0);
        let (mut star, mut mark) = (None, 0);
        while j < s.len() {
            if i < p.len() && p[i] != b'*' && p[i] == s[j] {
                i += 1;
                j += 1;
            } else if i < p.len() && p[i] == b'*' {
                star = Some(i);
                mark = j;
                i += 1;
            } else if let Some(at) = star {
                i = at + 1;
                mark += 1;
                j = mark;
            } else {
                return false;
            }
        }
        p[i..].iter().all(|b| *b == b'*')
    }
    // matched[a][b]: pattern[a..] matches path[b..].
    let mut matched = vec![vec![false; path.len() + 1]; pattern.len() + 1];
    matched[pattern.len()][path.len()] = true;
    for a in (0..pattern.len()).rev() {
        for b in (0..=path.len()).rev() {
            matched[a][b] = if pattern[a] == b"**" {
                matched[a + 1][b] || (b < path.len() && matched[a][b + 1])
            } else {
                b < path.len() && segment(pattern[a], path[b]) && matched[a + 1][b + 1]
            };
        }
    }
    matched[0][0]
}

/// Workspace patterns, bounded in count and length.
fn bounded_patterns(
    b: &mut Builder,
    adapter: &'static str,
    patterns: Vec<String>,
    manifest: &[u8],
) -> Vec<String> {
    let total = patterns.len();
    let kept: Vec<String> = patterns
        .into_iter()
        .filter(|p| p.len() <= MAX_PATTERN_BYTES)
        .take(MAX_WORKSPACE_PATTERNS)
        .collect();
    if kept.len() < total {
        b.note(
            adapter,
            "analysis_budget",
            format!(
                "{} workspace patterns are too long or too many and are ignored.",
                total - kept.len()
            ),
            Some(manifest),
        );
    }
    kept
}

/// Whether `dir` lies strictly inside `root` (by whole path segments), and the
/// path relative to it.
fn inside<'d>(root: &[u8], dir: &'d [u8]) -> Option<&'d [u8]> {
    if dir == root || !owns(root, dir) {
        return None;
    }
    Some(if root.is_empty() {
        dir
    } else {
        &dir[root.len() + 1..]
    })
}

/// PEP 503 normalized project name.
fn normalized(name: &str) -> String {
    let mut out = String::new();
    let mut separator = false;
    for c in name.chars() {
        if matches!(c, '-' | '_' | '.') {
            separator = true;
        } else {
            if separator && !out.is_empty() {
                out.push('-');
            }
            separator = false;
            out.push(c.to_ascii_lowercase());
        }
    }
    out
}

/// Whether a member's `version` satisfies a dependency range (`*`, exact, `^`, `~`,
/// `x` wildcards, `>=`). Unrecognized ranges are not local.
fn satisfies(range: &str, version: &str) -> bool {
    let parse = |v: &str| -> Option<Vec<Option<u64>>> {
        let v = v.trim().trim_start_matches('v');
        let core = v.split(['-', '+']).next()?;
        core.split('.')
            .map(|p| {
                if matches!(p, "x" | "X" | "*") {
                    Some(None)
                } else {
                    p.parse().ok().map(Some)
                }
            })
            .collect()
    };
    let Some(have) = parse(version).filter(|v| v.len() == 3 && v.iter().all(Option::is_some))
    else {
        return false;
    };
    let have: Vec<u64> = have.into_iter().map(Option::unwrap).collect();
    let range = range.trim();
    if range == "*" || range.is_empty() || range == "latest" {
        return true;
    }
    let (op, rest) = ["^", "~", ">=", "="]
        .iter()
        .find_map(|op| range.strip_prefix(op).map(|r| (*op, r)))
        .unwrap_or(("", range));
    let Some(want) = parse(rest) else {
        return false;
    };
    let at = |i: usize| want.get(i).copied().flatten();
    let pinned: Vec<u64> = (0..3).map(|i| at(i).unwrap_or(0)).collect();
    match op {
        ">=" => have >= pinned,
        "^" => {
            let first = pinned.iter().position(|p| *p != 0).unwrap_or(2);
            have >= pinned && have[..=first] == pinned[..=first]
        }
        "~" => have >= pinned && have[0] == pinned[0] && (at(1).is_none() || have[1] == pinned[1]),
        _ => (0..3).all(|i| at(i).is_none_or(|w| w == have[i])),
    }
}

struct NpmPackage {
    path: Vec<u8>,
    dir: Vec<u8>,
    json: Value,
    /// Member spans by key path; the first occurrence of a repeated key wins.
    spans: std::collections::HashMap<Vec<String>, (usize, usize)>,
}

fn span_index(
    members: Vec<(Vec<String>, usize, usize)>,
) -> std::collections::HashMap<Vec<String>, (usize, usize)> {
    let mut index = std::collections::HashMap::new();
    for (path, start, end) in members {
        index.entry(path).or_insert((start, end));
    }
    index
}

impl NpmPackage {
    fn span(&self, keys: &[&str]) -> Option<(usize, usize)> {
        self.spans
            .get(&keys.iter().map(|k| (*k).to_owned()).collect::<Vec<_>>())
            .copied()
    }
    /// Facts that make a root package own the repository root: being runnable,
    /// exporting an entry point, or having runtime dependencies. A tooling-only
    /// root manifest (linters, scripts) owns just itself.
    fn runtime(&self) -> bool {
        self.application()
            || ["main", "module", "exports", "bin"]
                .iter()
                .any(|k| self.has(k))
            || !self.deps("dependencies").is_empty()
    }
    fn has(&self, key: &str) -> bool {
        self.json.get(key).is_some_and(|v| !v.is_null())
    }
    fn deps(&self, section: &str) -> Vec<(String, String)> {
        self.json
            .get(section)
            .and_then(Value::as_object)
            .map_or_else(Vec::new, |m| {
                m.iter()
                    .filter_map(|(k, v)| v.as_str().map(|v| (k.clone(), v.to_owned())))
                    .collect()
            })
    }
    fn workspaces(&self) -> Option<Vec<String>> {
        let w = self.json.get("workspaces")?;
        let list = w
            .as_array()
            .or_else(|| w.get("packages").and_then(Value::as_array))?;
        Some(
            list.iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect(),
        )
    }
    fn aggregator(&self) -> bool {
        self.workspaces().is_some()
            && !["main", "module", "exports", "bin", "files"]
                .iter()
                .any(|k| self.has(k))
            && self.deps("dependencies").is_empty()
    }
    fn application(&self) -> bool {
        let bin = self.json.get("bin").is_some_and(|b| {
            b.as_str().is_some_and(|s| !s.is_empty())
                || b.as_object().is_some_and(|m| !m.is_empty())
        });
        let scripts = self.json.get("scripts").and_then(Value::as_object);
        let runnable = scripts.is_some_and(|s| s.contains_key("start") || s.contains_key("dev"));
        let framework = self
            .deps("dependencies")
            .iter()
            .any(|(name, _)| FRAMEWORKS.contains(&name.as_str()));
        bin || (runnable && framework && !["main", "module", "exports"].iter().any(|k| self.has(k)))
    }
    fn name(&self) -> String {
        self.json
            .get("name")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .unwrap_or_else(|| {
                if self.dir.is_empty() {
                    "package.json".into()
                } else {
                    String::from_utf8_lossy(&self.dir).into_owned()
                }
            })
    }
}

/// Builds npm and Python declarations from the kept manifests.
pub fn declarations(inventory: &Inventory) -> Declarations {
    let digests = inventory
        .entries
        .iter()
        .filter_map(|e| match &e.kind {
            Kind::Regular { digest, .. } => Some((e.path.as_slice(), *digest)),
            _ => None,
        })
        .collect();
    let mut b = Builder {
        inventory,
        out: Declarations::default(),
        digests,
        evidence_ids: BTreeSet::new(),
        relation_ids: BTreeSet::new(),
        entity_ids: BTreeSet::new(),
        budget_noted: BTreeSet::new(),
    };
    npm(&mut b);
    python(&mut b);
    b.out
}

fn in_node_modules(path: &[u8]) -> bool {
    path.split(|b| *b == b'/').any(|p| p == b"node_modules")
}

fn npm(b: &mut Builder) {
    let mut packages: Vec<NpmPackage> = Vec::new();
    for (path, bytes) in &b.inventory.kept {
        let name = path.rsplit(|c| *c == b'/').next().unwrap_or(path);
        if name != b"package.json" || in_node_modules(path) {
            continue;
        }
        match serde_json::from_slice::<Value>(bytes) {
            Ok(json) if json.is_object() => packages.push(NpmPackage {
                path: path.clone(),
                dir: parent_dir(path),
                json,
                spans: span_index(json_members(bytes)),
            }),
            _ => b.note(
                "npm",
                "unsupported_construct",
                "This package.json is not a JSON object.".into(),
                Some(path),
            ),
        }
    }
    if b.inventory
        .entries
        .iter()
        .any(|e| e.path.rsplit(|c| *c == b'/').next() == Some(b"pnpm-workspace.yaml"))
    {
        b.note(
            "npm",
            "unsupported_construct",
            "pnpm workspace files are not read yet; members are not grouped.".into(),
            None,
        );
    }
    let dirs: BTreeSet<Vec<u8>> = packages.iter().map(|p| p.dir.clone()).collect();
    let pkg_id = |dir: &[u8]| record_id("npm", format!("pkg:{}", b64(dir)));
    let ws_id = |dir: &[u8]| record_id("npm", format!("ws:{}", b64(dir)));
    let by_dir: BTreeMap<&[u8], &NpmPackage> =
        packages.iter().map(|p| (p.dir.as_slice(), p)).collect();
    let mut created: BTreeSet<String> = BTreeSet::new();

    // Workspaces: contexts and their members.
    let mut membership: BTreeMap<Vec<u8>, String> = BTreeMap::new(); // member dir → context id
                                                                     // Context → member name → (directory, declared version).
    let mut workspace_names: BTreeMap<String, BTreeMap<String, (Vec<u8>, String)>> =
        BTreeMap::new();
    for package in packages.iter().filter(|p| p.workspaces().is_some()) {
        if b.out.contexts.len() >= MAX_DECLARED_CONTEXTS {
            b.note(
                "npm",
                "analysis_budget",
                "Further workspaces are not shown: too many workspace roots.".into(),
                Some(&package.path),
            );
            break;
        }
        let context_id = ws_id(&package.dir);
        let mut members = BTreeSet::new();
        let patterns = bounded_patterns(
            b,
            "npm",
            package.workspaces().unwrap_or_default(),
            &package.path,
        );
        for pattern in patterns {
            let (negated, pattern) = match pattern.strip_prefix('!') {
                Some(rest) => (true, rest.to_owned()),
                None => (false, pattern),
            };
            let matched: Vec<Vec<u8>> = dirs
                .iter()
                .filter(|d| {
                    inside(&package.dir, d).is_some_and(|relative| {
                        glob(pattern.trim_end_matches('/').as_bytes(), relative)
                    })
                })
                .cloned()
                .collect();
            if matched.is_empty() && !negated {
                b.note(
                    "npm",
                    "workspace_glob_unmatched",
                    format!("Workspace pattern {pattern} matches no package."),
                    Some(&package.path),
                );
            }
            for dir in matched {
                if negated {
                    members.remove(&dir);
                } else {
                    members.insert(dir);
                }
            }
        }
        created.insert(context_id.clone());
        b.out.contexts.push(Context {
            id: context_id.clone(),
            kind: ContextKind::Npm,
            name: text(&package.name(), 256, "workspace"),
            adapter: "npm".into(),
            inputs: vec![encode_path(&package.path)],
            is_default: false,
            profiles: Vec::new(),
            parent_id: None,
            instantiated_by: None,
        });
        let names = workspace_names.entry(context_id.clone()).or_default();
        for dir in members {
            membership
                .entry(dir.clone())
                .or_insert_with(|| context_id.clone());
            if let Some(member) = by_dir.get(dir.as_slice()) {
                let version = member
                    .json
                    .get("version")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned();
                names.insert(member.name(), (dir.clone(), version));
            }
        }
    }

    // Packages and scripts.
    let mut declared = 0u64;
    for package in &packages {
        let aggregator = package.aggregator();
        let context = ws_id(&package.dir);
        let entity_id = pkg_id(&package.dir);
        if !aggregator {
            if !b.room("npm", true) {
                break;
            }
            let kind = if package.application() {
                EntityKind::Application
            } else {
                EntityKind::Library
            };
            let span = package.span(&["name"]).or(package.span(&[]));
            let proof = b.proof(&package.path, span);
            b.entity(
                entity_id.clone(),
                kind,
                text(&package.name(), 256, "package"),
                "npm",
                // A tooling-only root manifest owns itself, not the repository root.
                vec![encode_path(
                    if package.dir.is_empty() && !package.runtime() {
                        &package.path
                    } else {
                        &package.dir
                    },
                )],
                proof,
                None,
                None,
            );
            declared += 1;
            if let Some(ctx) = membership.get(&package.dir) {
                let mut o = Occurrence {
                    id: String::new(),
                    entity_id: entity_id.clone(),
                    context_id: ctx.clone(),
                    parent_entity_id: None,
                };
                o.id = canonical::occurrence_id(&o);
                b.out.occurrences.push(o);
            }
        }
        let scripts: Vec<String> = package
            .json
            .get("scripts")
            .and_then(Value::as_object)
            .map_or_else(Vec::new, |m| m.keys().cloned().collect());
        for script in scripts {
            if !b.room("npm", true) || (aggregator && !created.contains(&context)) {
                break;
            }
            let id = record_id(
                "npm",
                format!(
                    "script:{}:{}",
                    b64(&package.dir),
                    URL_SAFE_NO_PAD.encode(script.as_bytes())
                ),
            );
            let proof = b.proof(&package.path, package.span(&["scripts", script.as_str()]));
            let name = text(&format!("script {script}"), 256, "script");
            if aggregator {
                b.entity(
                    id,
                    EntityKind::BuildStep,
                    name,
                    "npm",
                    Vec::new(),
                    proof,
                    Some(context.clone()),
                    Some("scripted_build_unresolved"),
                );
            } else {
                b.entity(
                    id.clone(),
                    EntityKind::BuildStep,
                    name,
                    "npm",
                    Vec::new(),
                    proof,
                    None,
                    Some("scripted_build_unresolved"),
                );
                b.relation(
                    "npm",
                    Family::Contains,
                    &entity_id,
                    &id,
                    Vec::new(),
                    Vec::new(),
                );
            }
            declared += 1;
        }
    }

    // Local dependencies: workspace:/file:/link: specifiers, or a member of the same
    // workspace whose version satisfies the range.
    for package in packages.iter().filter(|p| !p.aggregator()) {
        let source = pkg_id(&package.dir);
        let context = membership.get(&package.dir);
        for (section, dev) in [
            ("dependencies", false),
            ("optionalDependencies", false),
            ("devDependencies", true),
        ] {
            for (name, spec) in package.deps(section) {
                let target_dir = if let Some(rest) = spec
                    .strip_prefix("file:")
                    .or_else(|| spec.strip_prefix("link:"))
                {
                    let joined = normalize(&join(&package.dir, rest.as_bytes()));
                    joined.filter(|d| dirs.contains(d))
                } else if let Some(context) = context {
                    let names = workspace_names.get(context);
                    names.and_then(|n| n.get(&name)).and_then(|(dir, version)| {
                        let local = spec.starts_with("workspace:") || satisfies(&spec, version);
                        local.then(|| dir.clone())
                    })
                } else {
                    None
                };
                let Some(target_dir) = target_dir else {
                    continue;
                };
                let target = pkg_id(&target_dir);
                if target_dir == package.dir
                    || by_dir
                        .get(target_dir.as_slice())
                        .is_none_or(|p| p.aggregator())
                    || !b.entity_ids.contains(&source)
                    || !b.entity_ids.contains(&target)
                    || !b.room("npm", false)
                {
                    continue;
                }
                let proof = b.proof(&package.path, package.span(&[section, name.as_str()]));
                let conditions = if dev {
                    vec![Condition {
                        kind: ConditionKind::BuildScope,
                        subject: "dev".into(),
                        value: None,
                        negated: false,
                    }]
                } else {
                    Vec::new()
                };
                b.relation(
                    "npm",
                    Family::References,
                    &source,
                    &target,
                    proof,
                    conditions,
                );
            }
        }
    }
    let relations = b
        .out
        .relations
        .iter()
        .filter(|r| r.adapter == "npm")
        .count() as u64;
    if !packages.is_empty() {
        b.out.counts.insert("npm", (declared, relations));
    }
}

/// Resolves `.` and `..` in a relative path; `None` if it leaves the repository.
fn normalize(path: &[u8]) -> Option<Vec<u8>> {
    let mut parts: Vec<&[u8]> = Vec::new();
    for part in path.split(|b| *b == b'/') {
        match part {
            b"" | b"." => {}
            b".." => {
                parts.pop()?;
            }
            other => parts.push(other),
        }
    }
    Some(parts.join(&b'/'))
}

fn python(b: &mut Builder) {
    struct Project {
        path: Vec<u8>,
        dir: Vec<u8>,
        toml: toml::Value,
        source: Vec<u8>,
    }
    let mut projects = Vec::new();
    for (path, bytes) in &b.inventory.kept {
        if path.rsplit(|c| *c == b'/').next() != Some(b"pyproject.toml") {
            continue;
        }
        match std::str::from_utf8(bytes)
            .ok()
            .and_then(|s| s.parse::<toml::Value>().ok())
        {
            Some(toml) => projects.push(Project {
                path: path.clone(),
                dir: parent_dir(path),
                toml,
                source: bytes.clone(),
            }),
            None => b.note(
                "python",
                "unsupported_construct",
                "This pyproject.toml is not valid TOML.".into(),
                Some(path),
            ),
        }
    }
    // Only a `[project]` table declares a project.
    let declares = |p: &Project| p.toml.get("project").is_some_and(toml::Value::is_table);
    let dirs: BTreeSet<Vec<u8>> = projects
        .iter()
        .filter(|p| declares(p))
        .map(|p| p.dir.clone())
        .collect();
    let pkg_id = |dir: &[u8]| record_id("python", format!("pkg:{}", b64(dir)));
    let project_name = |p: &Project| {
        p.toml
            .get("project")
            .and_then(|t| t.get("name"))
            .and_then(toml::Value::as_str)
            .map(normalized)
    };
    let mut created: BTreeSet<String> = BTreeSet::new();
    let mut membership: BTreeMap<Vec<u8>, String> = BTreeMap::new();
    for project in &projects {
        let Some(workspace) = project
            .toml
            .get("tool")
            .and_then(|t| t.get("uv"))
            .and_then(|u| u.get("workspace"))
        else {
            continue;
        };
        if b.out.contexts.len() >= MAX_DECLARED_CONTEXTS {
            b.note(
                "python",
                "analysis_budget",
                "Further workspaces are not shown: too many workspace roots.".into(),
                Some(&project.path),
            );
            break;
        }
        let context_id = record_id("python", format!("ws:{}", b64(&project.dir)));
        let patterns: Vec<String> = workspace
            .get("members")
            .and_then(toml::Value::as_array)
            .map_or_else(Vec::new, |a| {
                a.iter()
                    .filter_map(|v| v.as_str().map(str::to_owned))
                    .collect()
            });
        let excludes: Vec<String> = workspace
            .get("exclude")
            .and_then(toml::Value::as_array)
            .map_or_else(Vec::new, |a| {
                a.iter()
                    .filter_map(|v| v.as_str().map(str::to_owned))
                    .collect()
            });
        let patterns = bounded_patterns(b, "python", patterns, &project.path);
        let excludes = bounded_patterns(b, "python", excludes, &project.path);
        for pattern in &patterns {
            let matched: Vec<&Vec<u8>> = dirs
                .iter()
                .filter(|d| {
                    inside(&project.dir, d).is_some_and(|relative| {
                        glob(pattern.as_bytes(), relative)
                            && !excludes.iter().any(|x| glob(x.as_bytes(), relative))
                    })
                })
                .collect();
            if matched.is_empty() {
                b.note(
                    "python",
                    "workspace_glob_unmatched",
                    format!("Workspace member pattern {pattern} matches no project."),
                    Some(&project.path),
                );
            }
            for dir in matched {
                membership
                    .entry(dir.clone())
                    .or_insert_with(|| context_id.clone());
            }
        }
        created.insert(context_id.clone());
        b.out.contexts.push(Context {
            id: context_id,
            kind: ContextKind::Python,
            name: text(
                &project
                    .toml
                    .get("project")
                    .and_then(|p| p.get("name"))
                    .and_then(toml::Value::as_str)
                    .map_or_else(|| "uv workspace".to_owned(), str::to_owned),
                256,
                "workspace",
            ),
            adapter: "python".into(),
            inputs: vec![encode_path(&project.path)],
            is_default: false,
            profiles: Vec::new(),
            parent_id: None,
            instantiated_by: None,
        });
    }
    let mut declared = 0;
    for project in &projects {
        let Some(table) = project.toml.get("project").filter(|t| t.is_table()) else {
            continue;
        };
        if !b.room("python", true) {
            break;
        }
        let name = table.get("name").and_then(toml::Value::as_str).map_or_else(
            || String::from_utf8_lossy(&project.dir).into_owned(),
            str::to_owned,
        );
        let scripts = ["scripts", "gui-scripts"].iter().any(|k| {
            table
                .get(k)
                .and_then(toml::Value::as_table)
                .is_some_and(|t| !t.is_empty())
        });
        let entrypoint = project
            .toml
            .get("tool")
            .and_then(|t| t.get("fastapi"))
            .and_then(|f| f.get("entrypoint"))
            .is_some();
        let kind = if scripts || entrypoint {
            EntityKind::Application
        } else {
            EntityKind::Library
        };
        let id = pkg_id(&project.dir);
        let span = toml_line(&project.source, "project", "name").or(toml_line(
            &project.source,
            "project",
            "",
        ));
        let proof = b.proof(&project.path, span);
        b.entity(
            id.clone(),
            kind,
            text(&name, 256, "project"),
            "python",
            vec![encode_path(&project.dir)],
            proof,
            None,
            None,
        );
        declared += 1;
        if let Some(ctx) = membership.get(&project.dir) {
            let mut o = Occurrence {
                id: String::new(),
                entity_id: id,
                context_id: ctx.clone(),
                parent_entity_id: None,
            };
            o.id = canonical::occurrence_id(&o);
            b.out.occurrences.push(o);
        }
    }
    // Local sources: `[tool.uv.sources] name = { workspace = true }` or `{ path = "…" }`.
    for project in projects.iter().filter(|p| declares(p)) {
        let Some(sources) = project
            .toml
            .get("tool")
            .and_then(|t| t.get("uv"))
            .and_then(|u| u.get("sources"))
            .and_then(toml::Value::as_table)
        else {
            continue;
        };
        for (name, source) in sources {
            let target = if let Some(path) = source.get("path").and_then(toml::Value::as_str) {
                normalize(&join(&project.dir, path.as_bytes())).filter(|d| dirs.contains(d))
            } else if source.get("workspace").and_then(toml::Value::as_bool) == Some(true) {
                let wanted = normalized(name);
                projects
                    .iter()
                    .filter(|p| declares(p))
                    .find(|p| project_name(p).as_deref() == Some(wanted.as_str()))
                    .map(|p| p.dir.clone())
            } else {
                None
            };
            let Some(target) = target.filter(|t| *t != project.dir) else {
                continue;
            };
            let (source_id, target_id) = (pkg_id(&project.dir), pkg_id(&target));
            if !b.entity_ids.contains(&source_id)
                || !b.entity_ids.contains(&target_id)
                || !b.room("python", false)
            {
                continue;
            }
            let proof = b.proof(
                &project.path,
                toml_line(&project.source, "tool.uv.sources", name),
            );
            b.relation(
                "python",
                Family::References,
                &source_id,
                &target_id,
                proof,
                Vec::new(),
            );
        }
    }
    let relations = b
        .out
        .relations
        .iter()
        .filter(|r| r.adapter == "python")
        .count() as u64;
    if !projects.is_empty() {
        b.out.counts.insert("python", (declared, relations));
    }
}

/// Moves each top-level source group under the deepest package whose owned path
/// covers all of the group's paths.
pub fn reparent_groups(entities: &[Entity], relations: &mut [Relation], repository_id: &str) {
    let packages: Vec<(&Entity, Vec<u8>)> = entities
        .iter()
        .filter(|e| {
            matches!(e.kind, EntityKind::Application | EntityKind::Library)
                && e.owned_paths.len() == 1
        })
        .filter_map(|e| {
            super::text::decode_path(&e.owned_paths[0], true)
                .ok()
                .map(|raw| (e, raw))
        })
        .collect();
    let groups: BTreeMap<&str, Vec<Vec<u8>>> = entities
        .iter()
        .filter(|e| e.kind == EntityKind::SourceGroup)
        .map(|e| {
            (
                e.id.as_str(),
                e.owned_paths
                    .iter()
                    .filter_map(|p| super::text::decode_path(p, false).ok())
                    .collect(),
            )
        })
        .collect();
    for relation in relations.iter_mut() {
        if relation.family != Family::Contains || relation.source != repository_id {
            continue;
        }
        let Some(paths) = groups.get(relation.target.as_str()) else {
            continue;
        };
        let best = packages
            .iter()
            .filter(|(_, root)| paths.iter().all(|p| owns(root, p)))
            .max_by(|a, b| a.1.len().cmp(&b.1.len()).then_with(|| b.0.id.cmp(&a.0.id)));
        if let Some((package, _)) = best {
            relation.source = package.id.clone();
            relation.adapter = "structure".into();
            relation.id = canonical::relation_id(relation);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn globs_and_ranges() {
        assert!(glob(b"packages/*", b"packages/math"));
        assert!(!glob(b"packages/*", b"packages/math/sub"));
        assert!(glob(b"examples/**", b"examples/a/b"));
        assert!(glob(b"excalidraw-app", b"excalidraw-app"));
        assert!(glob(b"pkg-*", b"pkg-one") && !glob(b"pkg-*", b"lib-one"));
        assert!(satisfies("0.18.0", "0.18.0") && satisfies("*", "0.18.0"));
        assert!(
            satisfies("^1.2.0", "1.9.0")
                && !satisfies("^1.2.0", "2.0.0")
                && !satisfies("^0.2.0", "0.3.0")
        );
        assert!(satisfies("~1.2.0", "1.2.9") && !satisfies("~1.2.0", "1.3.0"));
        assert!(
            satisfies("1.x", "1.4.2")
                && satisfies(">=1.0.0", "3.0.0")
                && !satisfies("not-a-range", "1.0.0")
        );
    }

    #[test]
    fn json_member_spans_cover_declarations() {
        let source = br#"{
  "name": "pkg",
  "scripts": { "build": "tsc", "test:ui": "x" },
  "dependencies": { "@a/b": "1.0.0" },
  "private": true
}"#;
        let spans = json_members(source);
        let find = |keys: &[&str]| {
            spans
                .iter()
                .find(|(p, _, _)| p.iter().map(String::as_str).eq(keys.iter().copied()))
                .map(|(_, s, e)| &source[*s..*e])
        };
        assert_eq!(find(&["name"]), Some(&br#""name": "pkg""#[..]));
        assert_eq!(
            find(&["scripts", "test:ui"]),
            Some(&br#""test:ui": "x""#[..])
        );
        assert_eq!(
            find(&["dependencies", "@a/b"]),
            Some(&br#""@a/b": "1.0.0""#[..])
        );
        assert!(
            find(&["scripts"]).is_some_and(|s| s.starts_with(b"\"scripts\"") && s.ends_with(b"}"))
        );
        assert_eq!(find(&["private"]), Some(&br#""private": true"#[..]));
    }
}
