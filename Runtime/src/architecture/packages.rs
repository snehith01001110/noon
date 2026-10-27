//! SM06.1: JavaScript/TypeScript (`package.json`) and Python (`pyproject.toml`)
//! package declarations. Packages are unhomed `application`/`library` entities that
//! own their directory; a workspace root that only aggregates members is a context
//! (`npm` or `python`) whose members occur in it; scripts are opaque `build_step`
//! entities; local dependencies are `references`. Every claim cites the bytes that
//! declare it. Nothing here evaluates code or runs a package manager. The Cargo
//! adapter (`cargo.rs`, SM06.2) shares this builder and its budget.

use super::canonical;
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::text::{check_text, encode_path, owns, redact, sanitize_text};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default, Clone)]
pub struct Declarations {
    pub entities: Vec<Entity>,
    pub relations: Vec<Relation>,
    pub evidence: Vec<Evidence>,
    pub contexts: Vec<Context>,
    pub occurrences: Vec<Occurrence>,
    /// Notes per adapter (`npm`, `python`), for that adapter's coverage record.
    pub notes: BTreeMap<&'static str, Vec<Note>>,
    /// Notes past the stored bound per adapter, counted as omitted.
    pub omitted_notes: BTreeMap<&'static str, u64>,
    /// Analyzed service images (SM10.2), for later adapters (SM11).
    pub images: Vec<super::compose::ServiceImage>,
    /// Routes servers answer (SM14.3, from the FastAPI adapter), for client adapters.
    pub routes: Vec<HttpRoute>,
    /// The route table was cut short by its bounds, so a match may be partial.
    pub routes_partial: bool,
    /// Kubernetes workloads (SM16.1), for code-level adapters (SM16.2).
    pub workloads: Vec<WorkloadFact>,
    /// Dockerfiles Compose services build (SM25): the rest are standalone images.
    pub built_dockerfiles: std::collections::BTreeSet<Vec<u8>>,
    /// Skaffold artifacts' build contexts (SM25): a Dockerfile directly in one is
    /// Skaffold's, since a profile may select it.
    pub image_dirs: std::collections::BTreeSet<Vec<u8>>,
    pub counts: BTreeMap<&'static str, (u64, u64)>,
}

/// A cited line and what it shows.
pub type Step = (Vec<u8>, Option<(usize, usize)>, String);

/// A Kubernetes workload as code-level adapters see it (SM16.1 → SM16.2): its
/// entity and context, the Skaffold artifact source directory its image is
/// built from (with the lines that say so), and its resolved configured
/// endpoints (env name, target workload entity, proof).
#[derive(Clone, Debug, Default)]
pub struct WorkloadFact {
    pub entity: String,
    pub context: String,
    pub source: Option<Vec<u8>>,
    /// The index of the container whose image is the artifact.
    pub source_container: Option<usize>,
    pub source_proof: Vec<Step>,
    pub endpoints: Vec<Endpoint>,
}

/// A resolved configured endpoint of a workload: the env name, the target
/// workload entity, its proof, and the container that sets it (`None` for an
/// init container).
#[derive(Clone, Debug)]
pub struct Endpoint {
    pub env: String,
    pub target: String,
    pub steps: Vec<Step>,
    pub container: Option<usize>,
}

/// An HTTP route a server answers (SM14.3): the server, the component that
/// declares it, its method and full path pattern, the conditions under which it
/// exists, and the declaring line.
#[derive(Clone, Debug)]
pub struct HttpRoute {
    pub server: String,
    pub component: String,
    pub method: String,
    pub path: String,
    pub conditions: Vec<Condition>,
    pub cite: (Vec<u8>, Option<(usize, usize)>),
}

/// SM24: a package that serves a page or deploys a Worker is an application: an
/// `index.html` that loads a module script, or a wrangler configuration, beside
/// its package.json. A package that declares an entry point (`main`, `module`,
/// `exports`) is a library whatever page sits beside it (a Vite library's demo
/// `index.html`). Names and descriptions still decide nothing.
fn web_entry(inventory: &Inventory, dir: &[u8], exports_entry: bool) -> bool {
    let module_page = !exports_entry
        && inventory
            .kept
            .get(&join(dir, b"index.html"))
            .is_some_and(|page| super::webimports::module_page(page));
    module_page
        || [
            b"wrangler.json".as_slice(),
            b"wrangler.jsonc",
            b"wrangler.toml",
        ]
        .iter()
        .any(|name| {
            // Entries are sorted by path.
            let path = join(dir, name);
            inventory
                .entries
                .binary_search_by(|e| e.path.as_slice().cmp(&path))
                .is_ok()
        })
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

pub(super) fn b64(raw: &[u8]) -> String {
    if raw.is_empty() {
        ".".into()
    } else {
        URL_SAFE_NO_PAD.encode(raw)
    }
}

pub(super) fn text(raw: &str, limit: usize, fallback: &str) -> String {
    let value = redact(&sanitize_text(raw.as_bytes(), limit));
    if check_text(&value, 1, limit, "text").is_ok() {
        value
    } else {
        fallback.into()
    }
}

pub(super) fn parent_dir(path: &[u8]) -> Vec<u8> {
    path.iter()
        .rposition(|b| *b == b'/')
        .map(|i| path[..i].to_vec())
        .unwrap_or_default()
}

pub(super) fn join(dir: &[u8], name: &[u8]) -> Vec<u8> {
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

/// Table and key names without quotes, so `target.'cfg(unix)'` and the parsed
/// `cfg(unix)` agree.
pub(super) fn bare(s: &str) -> String {
    s.replace(['\'', '"'], "")
}

/// One-pass index of a TOML file's lines: `key = …` lines per table, and each
/// table's header line. Table names are interned (without quotes), so a long header
/// costs its length once however many keys follow it, and the first occurrence of
/// a table or key wins.
pub(super) struct TomlIndex {
    tables: std::collections::HashMap<String, usize>,
    headers: std::collections::HashMap<usize, (usize, usize)>,
    keys: std::collections::HashMap<(usize, String), (usize, usize)>,
}

impl TomlIndex {
    pub(super) fn new(source: &[u8]) -> TomlIndex {
        let mut index = TomlIndex {
            tables: std::collections::HashMap::new(),
            headers: std::collections::HashMap::new(),
            keys: std::collections::HashMap::new(),
        };
        index.tables.insert(String::new(), 0);
        let mut current = 0;
        let mut offset = 0;
        for line in source.split(|b| *b == b'\n') {
            let start = offset;
            offset += line.len() + 1;
            let text = String::from_utf8_lossy(line);
            let trimmed = text.trim();
            let span = (start, start + line.len());
            if trimmed.starts_with('[') {
                let name = bare(trimmed.trim_matches(|c| c == '[' || c == ']').trim());
                let next = index.tables.len();
                current = *index.tables.entry(name).or_insert(next);
                index.headers.entry(current).or_insert(span);
                continue;
            }
            if let Some((key, _)) = trimmed.split_once('=') {
                let key = key.trim().trim_matches(['"', '\'']);
                // `a.b = …` also answers lookups for `a`.
                let first = key
                    .split('.')
                    .next()
                    .unwrap_or(key)
                    .trim()
                    .trim_matches(['"', '\'']);
                index.keys.entry((current, key.to_owned())).or_insert(span);
                index
                    .keys
                    .entry((current, first.to_owned()))
                    .or_insert(span);
            }
        }
        index
    }

    /// The interned ID of a table, for repeated lookups under one long header.
    pub(super) fn table(&self, table: &str) -> Option<usize> {
        self.tables.get(&bare(table)).copied()
    }

    /// `key = …` in table `id`, or that table's header line when `key` is empty.
    pub(super) fn at(&self, id: usize, key: &str) -> Option<(usize, usize)> {
        if key.is_empty() {
            self.headers.get(&id).copied()
        } else {
            self.keys.get(&(id, key.to_owned())).copied()
        }
    }

    pub(super) fn get(&self, table: &str, key: &str) -> Option<(usize, usize)> {
        self.at(self.table(table)?, key)
    }
}

/// What declarations may add, so the publication stays inside the decode limits and
/// the 48 MiB budget alongside the source groups.
#[derive(Clone, Copy, Debug)]
pub struct Budget {
    pub entities: usize,
    pub relations: usize,
    pub bytes: usize,
}

pub(super) const MAX_DECLARED_CONTEXTS: usize = 500;
/// Distinct notes kept per adapter; more are counted as omitted.
const MAX_STORED_NOTES: usize = 256;
const MAX_WORKSPACE_PATTERNS: usize = 256;
const MAX_PATTERN_BYTES: usize = 1024;
const MAX_PATTERN_SEGMENTS: usize = 64;
/// Total glob work (pattern segments × path segments, summed) per publication.
const GLOB_WORK: u64 = 50_000_000;

/// `<adapter>:<local>`, or a hashed local part when the key would exceed the
/// identifier limit (a very long path or script name).
pub(super) fn record_id(adapter: &str, local: String) -> String {
    let id = format!("{adapter}:{local}");
    if id.len() <= super::text::MAX_ID_BYTES {
        return id;
    }
    use sha2::{Digest, Sha256};
    format!("{adapter}:h.{:x}", Sha256::digest(local.as_bytes()))
}

/// Where a record's proof points: a file and an optional byte span within it.
pub(super) type Cite<'c> = (&'c [u8], Option<(usize, usize)>);

/// A relation's context, label and protocol.
#[derive(Default)]
pub(super) struct Placement {
    pub context: Option<String>,
    pub label: Option<String>,
    pub protocol: Option<String>,
}

pub(super) struct Builder<'a> {
    pub(super) inventory: &'a Inventory,
    pub(super) out: Declarations,
    budget: Budget,
    bytes: usize,
    digests: BTreeMap<&'a [u8], [u8; 32]>,
    newlines: std::collections::HashMap<Vec<u8>, Vec<usize>>,
    evidence_ids: BTreeSet<String>,
    relation_ids: BTreeSet<String>,
    pub(super) entity_ids: BTreeSet<String>,
    occurrence_ids: BTreeSet<String>,
    budget_noted: BTreeSet<&'static str>,
    glob_work: u64,
}

impl<'a> Builder<'a> {
    pub(super) fn new(inventory: &'a Inventory, budget: Budget) -> Self {
        let digests = inventory
            .entries
            .iter()
            .filter_map(|e| match &e.kind {
                Kind::Regular { digest, .. } => Some((e.path.as_slice(), *digest)),
                _ => None,
            })
            .collect();
        Builder {
            inventory,
            out: Declarations::default(),
            budget,
            bytes: 0,
            digests,
            newlines: std::collections::HashMap::new(),
            evidence_ids: BTreeSet::new(),
            relation_ids: BTreeSet::new(),
            entity_ids: BTreeSet::new(),
            occurrence_ids: BTreeSet::new(),
            budget_noted: BTreeSet::new(),
            glob_work: 0,
        }
    }

    fn spent(&mut self, adapter: &'static str) {
        if self.budget_noted.insert(adapter) {
            self.note(
                adapter,
                "analysis_budget",
                "Some declarations are not shown: the declaration budget is spent.".into(),
                None,
            );
        }
    }

    /// Accepts an entity published by an earlier tier or adapter as a relation
    /// end (its record is not added again).
    pub(super) fn know(&mut self, id: &str) {
        self.entity_ids.insert(id.to_owned());
    }

    /// Whether `path` is a regular file of the inventory.
    pub(super) fn has_file(&self, path: &[u8]) -> bool {
        self.digests.contains_key(path)
    }

    /// 1-based line of byte `at` in `path` (a kept file), via a cached newline index.
    fn line(&mut self, path: &[u8], at: usize) -> u64 {
        let Some(source) = self.inventory.kept.get(path) else {
            return 1;
        };
        let positions = self.newlines.entry(path.to_vec()).or_insert_with(|| {
            source
                .iter()
                .enumerate()
                .filter(|(_, b)| **b == b'\n')
                .map(|(i, _)| i)
                .collect()
        });
        1 + positions.partition_point(|p| *p < at) as u64
    }

    fn make_evidence(&mut self, cite: Cite) -> Evidence {
        let (path, span) = cite;
        let digest = format!(
            "sha256:{}",
            self.digests
                .get(path)
                .map(|d| d.iter().map(|b| format!("{b:02x}")).collect::<String>())
                .unwrap_or_default()
        );
        let length = self.inventory.kept.get(path).map(Vec::len);
        let (start, end) = match (span, length) {
            (Some((s, e)), Some(len)) if s < e && e <= len => (s, e),
            _ => (0, 0),
        };
        let (line_start, line_end) = if end == 0 {
            (1, 1)
        } else {
            (
                self.line(path, start),
                self.line(path, (end - 1).max(start)),
            )
        };
        let mut evidence = Evidence {
            id: String::new(),
            path: encode_path(path),
            digest,
            start: start as u64,
            end: end as u64,
            line_start,
            line_end,
        };
        evidence.id = canonical::evidence_id(&evidence);
        evidence
    }

    /// Adds `bytes` of records if they fit; otherwise notes the budget once.
    fn fits(&mut self, adapter: &'static str, bytes: usize, entity: bool) -> bool {
        let count_ok = if entity {
            self.out.entities.len() < self.budget.entities
        } else {
            self.out.relations.len() < self.budget.relations
        };
        if count_ok && self.bytes + bytes <= self.budget.bytes {
            self.bytes += bytes;
            true
        } else {
            self.spent(adapter);
            false
        }
    }

    fn keep_evidence(&mut self, evidence: Evidence) -> String {
        let id = evidence.id.clone();
        if self.evidence_ids.insert(id.clone()) {
            self.out.evidence.push(evidence);
        }
        id
    }

    /// Adds an entity (with its cited evidence) if the budget allows.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn entity(
        &mut self,
        adapter: &'static str,
        id: String,
        kind: EntityKind,
        name: String,
        owned: Vec<String>,
        cite: Cite,
        context: Option<String>,
        unresolved: Option<&str>,
    ) -> bool {
        if self.entity_ids.contains(&id) {
            return true;
        }
        let evidence = self.make_evidence(cite);
        let mut entity = Entity {
            id: id.clone(),
            kind,
            name,
            adapter: adapter.into(),
            owned_paths: owned,
            proof: vec![ProofStep {
                evidence_id: evidence.id.clone(),
                claim: None,
            }],
            evidence_count: 1,
            context_id: context,
            detail: None,
            reference: None,
            technology: None,
            unresolved: unresolved.map(str::to_owned),
            legacy_area_key: None,
            file_count: None,
            source_file_count: None,
        };
        let new_evidence = !self.evidence_ids.contains(&evidence.id);
        let cost = canonical::entity(&entity, true).bytes().len()
            + if new_evidence {
                canonical::evidence(&evidence).bytes().len()
            } else {
                0
            };
        if !self.fits(adapter, cost, true) {
            return false;
        }
        entity.proof[0].evidence_id = self.keep_evidence(evidence);
        self.entity_ids.insert(id);
        self.out.entities.push(entity);
        true
    }

    /// Adds a relation between existing entities if the budget allows. `cite` is
    /// required except for `contains`.
    pub(super) fn relation(
        &mut self,
        adapter: &'static str,
        family: Family,
        source: &str,
        target: &str,
        cite: Option<Cite>,
        conditions: Vec<Condition>,
    ) -> bool {
        let proof = cite.into_iter().map(|c| (c, None)).collect();
        self.relation_with(
            adapter,
            family,
            source,
            target,
            proof,
            Placement::default(),
            conditions,
        )
    }

    /// Adds a relation with ordered proof steps (each a cite and an optional
    /// claim), placed in a context with a label and protocol.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn relation_with(
        &mut self,
        adapter: &'static str,
        family: Family,
        source: &str,
        target: &str,
        proof: Vec<(Cite, Option<String>)>,
        placement: Placement,
        conditions: Vec<Condition>,
    ) -> bool {
        if !self.entity_ids.contains(source) || !self.entity_ids.contains(target) {
            return false;
        }
        let mut evidence: Vec<Evidence> = Vec::new();
        let mut steps: Vec<ProofStep> = Vec::new();
        for (cite, claim) in proof {
            let e = self.make_evidence(cite);
            if steps.iter().any(|s| s.evidence_id == e.id) || steps.len() >= 64 {
                continue;
            }
            steps.push(ProofStep {
                evidence_id: e.id.clone(),
                claim: claim.map(|c| text(&c, 256, "declared")),
            });
            evidence.push(e);
        }
        let mut r = Relation {
            id: String::new(),
            family,
            source: source.into(),
            target: target.into(),
            adapter: adapter.into(),
            evidence_count: steps.len() as u64,
            proof: steps,
            context_id: placement.context,
            label: placement.label,
            protocol: placement.protocol,
            conditions,
        };
        r.id = canonical::relation_id(&r);
        if self.relation_ids.contains(&r.id) {
            return true;
        }
        let new_evidence: Vec<Evidence> = evidence
            .into_iter()
            .filter(|e| !self.evidence_ids.contains(&e.id))
            .collect();
        let cost = canonical::relation(&r, true).bytes().len()
            + new_evidence
                .iter()
                .map(|e| canonical::evidence(e).bytes().len())
                .sum::<usize>();
        if !self.fits(adapter, cost, false) {
            return false;
        }
        for e in new_evidence {
            self.keep_evidence(e);
        }
        self.relation_ids.insert(r.id.clone());
        self.out.relations.push(r);
        true
    }

    /// Appends a proof step to an accepted entity (at most 64 steps; the count
    /// keeps every site).
    pub(super) fn add_proof(&mut self, id: &str, cite: Cite, claim: Option<String>) {
        if !self.entity_ids.contains(id) {
            return;
        }
        let evidence = self.make_evidence(cite);
        let Some(index) = self.out.entities.iter().rposition(|e| e.id == id) else {
            return;
        };
        if self.out.entities[index]
            .proof
            .iter()
            .any(|s| s.evidence_id == evidence.id)
        {
            return;
        }
        self.out.entities[index].evidence_count += 1;
        if self.out.entities[index].proof.len() >= 64 {
            return;
        }
        let claim = claim.map(|c| text(&c, 256, "declared"));
        self.bytes += evidence.id.len() + claim.as_ref().map_or(0, String::len) + 32;
        if !self.evidence_ids.contains(&evidence.id) {
            self.bytes += canonical::evidence(&evidence).bytes().len();
        }
        let evidence_id = self.keep_evidence(evidence);
        self.out.entities[index]
            .proof
            .push(ProofStep { evidence_id, claim });
    }

    /// Changes display fields of an accepted entity, charging the size change.
    pub(super) fn update(&mut self, id: &str, change: impl FnOnce(&mut Entity)) {
        if let Some(entity) = self.out.entities.iter_mut().rev().find(|e| e.id == id) {
            let before = canonical::entity(entity, true).bytes().len();
            change(entity);
            let after = canonical::entity(entity, true).bytes().len();
            self.bytes = (self.bytes + after).saturating_sub(before);
        }
    }

    /// Adds an occurrence of an accepted entity, once.
    pub(super) fn occurrence(&mut self, entity_id: &str, context_id: &str) {
        self.occurrence_under(entity_id, context_id, None)
    }

    /// Adds an occurrence under `parent` (which must occur in the same context).
    pub(super) fn occurrence_under(
        &mut self,
        entity_id: &str,
        context_id: &str,
        parent: Option<&str>,
    ) {
        if !self.entity_ids.contains(entity_id)
            || parent.is_some_and(|p| !self.entity_ids.contains(p))
        {
            return;
        }
        let mut o = Occurrence {
            id: String::new(),
            entity_id: entity_id.into(),
            context_id: context_id.into(),
            parent_entity_id: parent.map(str::to_owned),
        };
        o.id = canonical::occurrence_id(&o);
        if !self.occurrence_ids.insert(o.id.clone()) {
            return;
        }
        self.bytes += canonical::occurrence(&o).bytes().len();
        self.out.occurrences.push(o);
    }

    pub(super) fn context(&mut self, adapter: &'static str, context: Context) -> bool {
        if self.out.contexts.len() >= MAX_DECLARED_CONTEXTS {
            self.note(
                adapter,
                "analysis_budget",
                "Further workspaces are not shown: too many workspace roots.".into(),
                None,
            );
            return false;
        }
        self.bytes += canonical::context(&context).bytes().len();
        self.out.contexts.push(context);
        true
    }

    /// A note about one declared record.
    pub(super) fn note_about(
        &mut self,
        adapter: &'static str,
        code: &str,
        message: String,
        path: Option<&[u8]>,
        subject: &str,
    ) {
        let note = Self::make_note(code, message, path, Some(subject));
        self.push_note(adapter, note);
    }

    /// Sets an accepted entity's `detail` (1–256 bytes of display text).
    pub(super) fn detail(&mut self, id: &str, detail: &str) {
        let value = text(detail, 256, "");
        if value.is_empty() {
            return;
        }
        if let Some(entity) = self.out.entities.iter_mut().rev().find(|e| e.id == id) {
            self.bytes += value.len() + 16;
            entity.detail = Some(value);
        }
    }

    pub(super) fn note(
        &mut self,
        adapter: &'static str,
        code: &str,
        message: String,
        path: Option<&[u8]>,
    ) {
        let note = Self::make_note(code, message, path, None);
        self.push_note(adapter, note);
    }

    fn make_note(code: &str, message: String, path: Option<&[u8]>, subject: Option<&str>) -> Note {
        Note {
            code: code.into(),
            message: text(&message, 512, "Declaration not analyzed."),
            path: path
                .filter(|p| super::text::is_safe_relative(p))
                .map(encode_path),
            subject_id: subject.map(str::to_owned),
            evidence_ids: Vec::new(),
        }
    }

    /// Keeps at most [`MAX_STORED_NOTES`] distinct notes per adapter (more than
    /// the 64 a coverage record shows) and counts the rest as omitted, so a
    /// hostile input cannot grow memory through notes.
    fn push_note(&mut self, adapter: &'static str, note: Note) {
        let stored = self.out.notes.entry(adapter).or_default();
        // Budget notes sort first and say what is missing, so they keep room.
        let full = stored.len() >= MAX_STORED_NOTES
            && (note.code != "analysis_budget"
                || stored
                    .iter()
                    .filter(|n| n.code == "analysis_budget")
                    .count()
                    >= 64);
        if full {
            *self.out.omitted_notes.entry(adapter).or_default() += 1;
        } else if !stored.contains(&note) {
            stored.push(note);
        }
    }

    /// Charges `units` of matching work; false (with one note) once the
    /// publication's budget is spent.
    pub(super) fn charge(&mut self, adapter: &'static str, units: u64) -> bool {
        self.glob_work = self.glob_work.saturating_add(units);
        if self.glob_work <= GLOB_WORK {
            return true;
        }
        if self.budget_noted.insert("glob") {
            self.note(
                adapter,
                "analysis_budget",
                "Workspace patterns are too costly to expand; some members are not grouped.".into(),
                None,
            );
        }
        false
    }

    /// Whether the matching budget is spent. Membership loops stop then, so roots ×
    /// patterns × directories stays bounded however many there are.
    pub(super) fn matching_spent(&self) -> bool {
        self.glob_work > GLOB_WORK
    }

    /// Whether `dir` lies inside `root` and its relative path matches `pattern`.
    /// Every candidate costs one unit plus the match work.
    pub(super) fn matches(
        &mut self,
        adapter: &'static str,
        root: &[u8],
        pattern: &str,
        dir: &[u8],
    ) -> bool {
        if !self.charge(adapter, 1) {
            return false;
        }
        let Some(relative) = inside(root, dir) else {
            return false;
        };
        let pattern = pattern.trim_end_matches('/').as_bytes();
        let segments = |b: &[u8]| b.split(|c| *c == b'/').count() as u64;
        self.charge(adapter, segments(pattern) * segments(relative)) && glob(pattern, relative)
    }

    /// Whether an exclusion pattern matches `dir`. Once the budget is spent this
    /// answers true, so an unchecked exclusion never admits a member.
    pub(super) fn excluded(
        &mut self,
        adapter: &'static str,
        root: &[u8],
        excludes: &[String],
        dir: &[u8],
    ) -> bool {
        for pattern in excludes {
            if self.matches(adapter, root, pattern, dir) {
                return true;
            }
        }
        self.matching_spent()
    }
}

/// Matches a workspace glob (`*` within one segment, `**` across segments) in
/// polynomial time: a two-pointer wildcard match per segment and a memoized walk
/// over segments. Runs of `**` count as one.
pub(super) fn glob(pattern: &[u8], path: &[u8]) -> bool {
    let mut pattern: Vec<&[u8]> = pattern
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty() && *p != b".")
        .collect();
    pattern.dedup_by(|a, b| *a == b"**" && *b == b"**");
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

/// Workspace patterns, bounded in count, length and segments.
pub(super) fn bounded_patterns(
    b: &mut Builder,
    adapter: &'static str,
    patterns: Vec<String>,
    manifest: &[u8],
) -> Vec<String> {
    let total = patterns.len();
    let kept: Vec<String> = patterns
        .into_iter()
        .filter(|p| p.len() <= MAX_PATTERN_BYTES && p.split('/').count() <= MAX_PATTERN_SEGMENTS)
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
pub(super) fn inside<'d>(root: &[u8], dir: &'d [u8]) -> Option<&'d [u8]> {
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

/// Builds npm, Python and Cargo declarations from the kept manifests, within
/// `budget`. Records are added by value: every package first, then local
/// references, then scripts, so a tight budget drops scripts before packages.
pub fn declarations(inventory: &Inventory, budget: Budget) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    let npm = Npm::read(&mut b);
    let python = Python::read(&mut b);
    let cargo = super::cargo::Cargo::read(&mut b);
    let swiftpm = super::swift::SwiftPm::read(&mut b);
    let xcode = super::swift::Xcode::read(&mut b);
    npm.packages(&mut b);
    python.packages(&mut b);
    cargo.packages(&mut b);
    swiftpm.packages(&mut b);
    xcode.targets(&mut b);
    cargo.binaries(&mut b);
    swiftpm.targets(&mut b);
    npm.references(&mut b);
    python.references(&mut b);
    cargo.references(&mut b);
    swiftpm.references(&mut b);
    swiftpm.remote(&mut b);
    xcode.references(&mut b, &swiftpm);
    npm.scripts(&mut b);
    xcode.phases(&mut b);
    for (adapter, present) in [
        ("npm", !npm.packages.is_empty()),
        ("python", !python.projects.is_empty()),
        ("cargo", cargo.present()),
        ("swiftpm", swiftpm.present()),
        ("xcode", xcode.present()),
    ] {
        if present || b.out.notes.contains_key(adapter) {
            let declared = b
                .out
                .entities
                .iter()
                .filter(|e| e.adapter == adapter)
                .count() as u64;
            let related = b
                .out
                .relations
                .iter()
                .filter(|r| r.adapter == adapter)
                .count() as u64;
            b.out.counts.insert(adapter, (declared, related));
        }
    }
    b.out
}

fn in_node_modules(path: &[u8]) -> bool {
    path.split(|b| *b == b'/').any(|p| p == b"node_modules")
}

struct Npm {
    packages: Vec<NpmPackage>,
    /// Member directory → its workspace context.
    membership: BTreeMap<Vec<u8>, String>,
    /// Context → member name → (directory, declared version).
    names: BTreeMap<String, BTreeMap<String, (Vec<u8>, String)>>,
    contexts: BTreeSet<String>,
}

fn npm_package(dir: &[u8]) -> String {
    record_id("npm", format!("pkg:{}", b64(dir)))
}

fn npm_workspace(dir: &[u8]) -> String {
    record_id("npm", format!("ws:{}", b64(dir)))
}

impl Npm {
    fn read(b: &mut Builder) -> Npm {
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
        let dirs: Vec<Vec<u8>> = packages.iter().map(|p| p.dir.clone()).collect();
        let mut npm = Npm {
            packages: Vec::new(),
            membership: BTreeMap::new(),
            names: BTreeMap::new(),
            contexts: BTreeSet::new(),
        };
        for package in packages.iter().filter(|p| p.workspaces().is_some()) {
            let context_id = npm_workspace(&package.dir);
            let mut members = BTreeSet::new();
            for pattern in bounded_patterns(
                b,
                "npm",
                package.workspaces().unwrap_or_default(),
                &package.path,
            ) {
                let (negated, pattern) = match pattern.strip_prefix('!') {
                    Some(rest) => (true, rest.to_owned()),
                    None => (false, pattern),
                };
                let pattern = pattern.trim_end_matches('/').to_owned();
                let mut matched = Vec::new();
                for dir in &dirs {
                    if b.matching_spent() {
                        break;
                    }
                    if b.matches("npm", &package.dir, &pattern, dir) {
                        matched.push(dir.clone());
                    }
                }
                if matched.is_empty() && !negated && !b.matching_spent() {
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
            let created = b.context(
                "npm",
                Context {
                    id: context_id.clone(),
                    kind: ContextKind::Npm,
                    name: text(&package.name(), 256, "workspace"),
                    adapter: "npm".into(),
                    inputs: vec![encode_path(&package.path)],
                    is_default: false,
                    profiles: Vec::new(),
                    parent_id: None,
                    instantiated_by: None,
                },
            );
            if !created {
                continue;
            }
            npm.contexts.insert(context_id.clone());
            let by_dir: BTreeMap<&[u8], &NpmPackage> =
                packages.iter().map(|p| (p.dir.as_slice(), p)).collect();
            let names = npm.names.entry(context_id.clone()).or_default();
            for dir in members {
                npm.membership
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
        npm.packages = packages;
        npm
    }

    fn packages(&self, b: &mut Builder) {
        for package in self.packages.iter().filter(|p| !p.aggregator()) {
            let id = npm_package(&package.dir);
            let exports_entry = ["main", "module", "exports"].iter().any(|k| package.has(k));
            let entry = web_entry(b.inventory, &package.dir, exports_entry);
            let kind = if package.application() || entry {
                EntityKind::Application
            } else {
                EntityKind::Library
            };
            // A tooling-only root manifest owns itself, not the repository root.
            let owned = encode_path(if package.dir.is_empty() && !package.runtime() && !entry {
                &package.path
            } else {
                &package.dir
            });
            let span = package.span(&["name"]);
            if b.entity(
                "npm",
                id.clone(),
                kind,
                text(&package.name(), 256, "package"),
                vec![owned],
                (&package.path, span),
                None,
                None,
            ) {
                if let Some(context) = self.membership.get(&package.dir) {
                    b.occurrence(&id, context);
                }
            }
        }
    }

    /// `workspace:`/`file:`/`link:` specifiers to a package directory, or a member of
    /// the same workspace whose version satisfies the range.
    fn references(&self, b: &mut Builder) {
        let dirs: BTreeMap<&[u8], &NpmPackage> = self
            .packages
            .iter()
            .map(|p| (p.dir.as_slice(), p))
            .collect();
        for package in self.packages.iter().filter(|p| !p.aggregator()) {
            let source = npm_package(&package.dir);
            let context = self.membership.get(&package.dir);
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
                        normalize(&join(&package.dir, rest.as_bytes()))
                            .filter(|d| dirs.contains_key(d.as_slice()))
                    } else {
                        context
                            .and_then(|c| self.names.get(c))
                            .and_then(|n| n.get(&name))
                            .and_then(|(dir, version)| {
                                (spec.starts_with("workspace:") || satisfies(&spec, version))
                                    .then(|| dir.clone())
                            })
                    };
                    let Some(target_dir) = target_dir else {
                        continue;
                    };
                    if target_dir == package.dir
                        || dirs
                            .get(target_dir.as_slice())
                            .is_none_or(|p| p.aggregator())
                    {
                        continue;
                    }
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
                        &npm_package(&target_dir),
                        Some((&package.path, package.span(&[section, name.as_str()]))),
                        conditions,
                    );
                }
            }
        }
    }

    fn scripts(&self, b: &mut Builder) {
        for package in &self.packages {
            let aggregator = package.aggregator();
            let context = npm_workspace(&package.dir);
            if aggregator && !self.contexts.contains(&context) {
                continue;
            }
            let owner = npm_package(&package.dir);
            if !aggregator && !b.entity_ids.contains(&owner) {
                continue;
            }
            let scripts: Vec<String> = package
                .json
                .get("scripts")
                .and_then(Value::as_object)
                .map_or_else(Vec::new, |m| m.keys().cloned().collect());
            for script in scripts {
                let id = record_id(
                    "npm",
                    format!(
                        "script:{}:{}",
                        b64(&package.dir),
                        URL_SAFE_NO_PAD.encode(script.as_bytes())
                    ),
                );
                let name = text(&format!("script {script}"), 256, "script");
                let cite = (
                    package.path.as_slice(),
                    package.span(&["scripts", script.as_str()]),
                );
                let home = aggregator.then(|| context.clone());
                if !b.entity(
                    "npm",
                    id.clone(),
                    EntityKind::BuildStep,
                    name,
                    Vec::new(),
                    cite,
                    home,
                    Some("scripted_build_unresolved"),
                ) {
                    return;
                }
                if !aggregator {
                    b.relation("npm", Family::Contains, &owner, &id, None, Vec::new());
                }
            }
        }
    }
}

/// Resolves `.` and `..` in a relative path; `None` if it leaves the repository.
pub(super) fn normalize(path: &[u8]) -> Option<Vec<u8>> {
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

struct PythonProject {
    path: Vec<u8>,
    dir: Vec<u8>,
    toml: toml::Value,
    lines: TomlIndex,
}

impl PythonProject {
    fn declares(&self) -> bool {
        self.toml.get("project").is_some_and(toml::Value::is_table)
    }
    fn name(&self) -> Option<String> {
        self.toml
            .get("project")
            .and_then(|t| t.get("name"))
            .and_then(toml::Value::as_str)
            .map(str::to_owned)
    }
    fn line(&self, table: &str, key: &str) -> Option<(usize, usize)> {
        self.lines.get(table, key)
    }
}

fn python_package(dir: &[u8]) -> String {
    record_id("python", format!("pkg:{}", b64(dir)))
}

struct Python {
    projects: Vec<PythonProject>,
    membership: BTreeMap<Vec<u8>, String>,
}

impl Python {
    fn read(b: &mut Builder) -> Python {
        let mut projects = Vec::new();
        for (path, bytes) in &b.inventory.kept {
            if path.rsplit(|c| *c == b'/').next() != Some(b"pyproject.toml") {
                continue;
            }
            match std::str::from_utf8(bytes)
                .ok()
                .and_then(|s| s.parse::<toml::Value>().ok())
            {
                Some(toml) => projects.push(PythonProject {
                    path: path.clone(),
                    dir: parent_dir(path),
                    toml,
                    lines: TomlIndex::new(bytes),
                }),
                None => b.note(
                    "python",
                    "unsupported_construct",
                    "This pyproject.toml is not valid TOML.".into(),
                    Some(path),
                ),
            }
        }
        let dirs: Vec<Vec<u8>> = projects
            .iter()
            .filter(|p| p.declares())
            .map(|p| p.dir.clone())
            .collect();
        let mut membership = BTreeMap::new();
        for project in &projects {
            let Some(workspace) = project
                .toml
                .get("tool")
                .and_then(|t| t.get("uv"))
                .and_then(|u| u.get("workspace"))
            else {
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
            let patterns = bounded_patterns(b, "python", list("members"), &project.path);
            let excludes = bounded_patterns(b, "python", list("exclude"), &project.path);
            let context_id = record_id("python", format!("ws:{}", b64(&project.dir)));
            let created = b.context(
                "python",
                Context {
                    id: context_id.clone(),
                    kind: ContextKind::Python,
                    name: text(
                        &project.name().unwrap_or_else(|| "uv workspace".into()),
                        256,
                        "workspace",
                    ),
                    adapter: "python".into(),
                    inputs: vec![encode_path(&project.path)],
                    is_default: false,
                    profiles: Vec::new(),
                    parent_id: None,
                    instantiated_by: None,
                },
            );
            if !created {
                continue;
            }
            for pattern in &patterns {
                let mut matched = Vec::new();
                for dir in &dirs {
                    if b.matching_spent() {
                        break;
                    }
                    if b.matches("python", &project.dir, pattern, dir)
                        && !b.excluded("python", &project.dir, &excludes, dir)
                    {
                        matched.push(dir.clone());
                    }
                }
                if matched.is_empty() && !b.matching_spent() {
                    b.note(
                        "python",
                        "workspace_glob_unmatched",
                        format!("Workspace member pattern {pattern} matches no project."),
                        Some(&project.path),
                    );
                }
                for dir in matched {
                    membership.entry(dir).or_insert_with(|| context_id.clone());
                }
            }
        }
        Python {
            projects,
            membership,
        }
    }

    fn packages(&self, b: &mut Builder) {
        for project in self.projects.iter().filter(|p| p.declares()) {
            let table = &project.toml["project"];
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
            let id = python_package(&project.dir);
            let name = project
                .name()
                .unwrap_or_else(|| String::from_utf8_lossy(&project.dir).into_owned());
            let span = project
                .line("project", "name")
                .or(project.line("project", ""));
            if b.entity(
                "python",
                id.clone(),
                kind,
                text(&name, 256, "project"),
                vec![encode_path(&project.dir)],
                (&project.path, span),
                None,
                None,
            ) {
                if let Some(context) = self.membership.get(&project.dir) {
                    b.occurrence(&id, context);
                }
            }
        }
    }

    /// `[tool.uv.sources] name = { workspace = true }` or `{ path = "…" }`.
    fn references(&self, b: &mut Builder) {
        let by_name: BTreeMap<String, &[u8]> = self
            .projects
            .iter()
            .filter(|p| p.declares())
            .filter_map(|p| p.name().map(|n| (normalized(&n), p.dir.as_slice())))
            .collect();
        let dirs: BTreeSet<&[u8]> = self
            .projects
            .iter()
            .filter(|p| p.declares())
            .map(|p| p.dir.as_slice())
            .collect();
        for project in self.projects.iter().filter(|p| p.declares()) {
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
                    normalize(&join(&project.dir, path.as_bytes()))
                        .filter(|d| dirs.contains(d.as_slice()))
                } else if source.get("workspace").and_then(toml::Value::as_bool) == Some(true) {
                    by_name.get(&normalized(name)).map(|d| d.to_vec())
                } else {
                    None
                };
                let Some(target) = target.filter(|t| *t != project.dir) else {
                    continue;
                };
                let cite = (
                    project.path.as_slice(),
                    project.line("tool.uv.sources", name),
                );
                b.relation(
                    "python",
                    Family::References,
                    &python_package(&project.dir),
                    &python_package(&target),
                    Some(cite),
                    Vec::new(),
                );
            }
        }
    }
}

/// Moves each source group under the deepest package whose owned path covers it,
/// whenever that package is deeper than the group's current container (the
/// repository, or a covering directory group). A package's own root folder nested
/// under a directory group therefore moves under the package, and every folder
/// inside the package then follows it. Packages are found by walking the group
/// path's prefixes against an index of package roots, so this stays linear in the
/// number of groups times path depth.
pub fn reparent_groups(entities: &[Entity], relations: &mut [Relation], repository_id: &str) {
    // Package root → the package (the smallest ID among packages sharing a root).
    // Every owned path is a root, so a target with several folders (AM3) adopts
    // each of them.
    let mut roots: BTreeMap<Vec<u8>, &Entity> = BTreeMap::new();
    for e in entities
        .iter()
        .filter(|e| matches!(e.kind, EntityKind::Application | EntityKind::Library))
    {
        for owned in &e.owned_paths {
            let Ok(root) = super::text::decode_path(owned, true) else {
                continue;
            };
            roots
                .entry(root)
                .and_modify(|best| {
                    if e.id < best.id {
                        *best = e
                    }
                })
                .or_insert(e);
        }
    }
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
    // The deepest package covering every path: candidates are the first path's
    // prefixes at segment boundaries (and the root), deepest first.
    let covering = |paths: &[Vec<u8>]| -> Option<(&Entity, usize)> {
        let first = paths.first()?;
        let mut cuts: Vec<usize> = first
            .iter()
            .enumerate()
            .filter(|(_, b)| **b == b'/')
            .map(|(i, _)| i)
            .collect();
        cuts.push(first.len());
        cuts.reverse();
        cuts.push(0);
        cuts.into_iter().find_map(|cut| {
            let root = &first[..cut];
            let package = roots.get(root)?;
            paths
                .iter()
                .all(|p| owns(root, p))
                .then_some((*package, root.len()))
        })
    };
    for relation in relations.iter_mut() {
        if relation.family != Family::Contains {
            continue;
        }
        let Some(paths) = groups.get(relation.target.as_str()) else {
            continue;
        };
        // How deep the current container is: the repository is shallower than any
        // package; a group is as deep as its longest path covering the member.
        let depth: isize = if relation.source == repository_id {
            -1
        } else if let Some(container) = groups.get(relation.source.as_str()) {
            container
                .iter()
                .filter(|c| paths.iter().all(|p| owns(c, p)))
                .map(|c| c.len() as isize)
                .max()
                .unwrap_or(isize::MAX)
        } else {
            continue; // already under a package or another entity
        };
        if let Some((package, root)) = covering(paths) {
            if root as isize > depth {
                relation.source = package.id.clone();
                relation.adapter = "structure".into();
                relation.id = canonical::relation_id(relation);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inventory(files: Vec<(String, Vec<u8>)>) -> Inventory {
        use crate::architecture::inventory::{Entry, Stats};
        let entries = files
            .iter()
            .map(|(path, bytes)| Entry {
                path: path.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [7; 32],
                    size: bytes.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .collect();
        let kept = files
            .into_iter()
            .map(|(path, bytes)| (path.into_bytes(), bytes))
            .collect();
        Inventory {
            entries,
            kept,
            head: String::new(),
            index_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        }
    }

    const ROOMY: Budget = Budget {
        entities: 40_000,
        relations: 80_000,
        bytes: 40 * 1024 * 1024,
    };

    #[test]
    fn a_tight_budget_keeps_every_package_and_trims_scripts_first() {
        let mut files = vec![(
            "package.json".to_owned(),
            br#"{"private": true, "workspaces": ["p/*"]}"#.to_vec(),
        )];
        for i in 0..50 {
            let scripts: Vec<String> = (0..20).map(|j| format!(r#""s{j}": "x""#)).collect();
            files.push((format!("p/{i:02}/package.json"), format!(r#"{{"name": "p{i:02}", "version": "1.0.0", "main": "i.js", "scripts": {{{}}}}}"#, scripts.join(",")).into_bytes()));
        }
        let declarations = declarations(
            &inventory(files),
            Budget {
                entities: 120,
                relations: 1000,
                bytes: 40 * 1024 * 1024,
            },
        );
        let packages = declarations
            .entities
            .iter()
            .filter(|e| e.kind == EntityKind::Library)
            .count();
        let scripts = declarations
            .entities
            .iter()
            .filter(|e| e.kind == EntityKind::BuildStep)
            .count();
        assert_eq!(packages, 50, "every package is kept");
        assert_eq!(packages + scripts, 120);
        assert!(declarations.notes["npm"]
            .iter()
            .any(|n| n.code == "analysis_budget"));
        // Every relation's endpoints exist.
        let ids: BTreeSet<&str> = declarations
            .entities
            .iter()
            .map(|e| e.id.as_str())
            .collect();
        assert!(declarations
            .relations
            .iter()
            .all(|r| ids.contains(r.source.as_str()) && ids.contains(r.target.as_str())));
    }

    #[test]
    fn a_module_page_makes_an_application_unless_the_package_exports_an_entry() {
        let page = b"<!doctype html><script type=\"module\" src=\"./main.js\"></script>".to_vec();
        let kind = |manifest: &str| {
            let out = declarations(
                &inventory(vec![
                    ("site/package.json".into(), manifest.as_bytes().to_vec()),
                    ("site/index.html".into(), page.clone()),
                    ("site/main.js".into(), b"export {};".to_vec()),
                ]),
                ROOMY,
            );
            out.entities
                .iter()
                .find(|e| e.name == "site")
                .map(|e| e.kind)
        };
        assert_eq!(
            kind(r#"{"name": "site", "private": true}"#),
            Some(EntityKind::Application)
        );
        // A Vite library with a demo page stays a library.
        for entry in [
            r#""main": "./dist/a.js""#,
            r#""module": "./dist/a.mjs""#,
            r#""exports": "./dist/a.js""#,
        ] {
            assert_eq!(
                kind(&format!(r#"{{"name": "site", {entry}}}"#)),
                Some(EntityKind::Library),
                "{entry}"
            );
        }
    }

    #[test]
    fn hostile_manifest_sizes_and_patterns_stay_fast() {
        // A 1 MiB manifest: 25k scripts and 40k `file:` dependencies.
        let mut body = String::from(r#"{"name": "big", "main": "i.js", "scripts": {"#);
        body.push_str(
            &(0..25_000)
                .map(|i| format!(r#""s{i}": "x""#))
                .collect::<Vec<_>>()
                .join(","),
        );
        body.push_str(r#"}, "dependencies": {"#);
        body.push_str(
            &(0..40_000)
                .map(|i| format!(r#""d{i}": "file:./p""#))
                .collect::<Vec<_>>()
                .join(","),
        );
        body.push_str("}}");
        let mut files = vec![
            ("package.json".to_owned(), body.into_bytes()),
            ("p/package.json".to_owned(), br#"{"name": "p"}"#.to_vec()),
        ];
        // 256 deep `**` patterns over 300 deep packages.
        let pattern = format!("{}z", "**/".repeat(340));
        let patterns: Vec<String> = (0..256).map(|i| format!(r#""{pattern}{i}""#)).collect();
        files.push((
            "w/package.json".to_owned(),
            format!(
                r#"{{"private": true, "workspaces": [{}]}}"#,
                patterns.join(",")
            )
            .into_bytes(),
        ));
        for i in 0..300 {
            files.push((
                format!("w/{}z{i}/package.json", "d/".repeat(380)),
                br#"{"name": "deep"}"#.to_vec(),
            ));
        }
        let started = std::time::Instant::now();
        let declarations = declarations(&inventory(files), ROOMY);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(20),
            "{:?}",
            started.elapsed()
        );
        assert!(declarations.entities.iter().any(|e| e.name == "big"));
    }

    #[test]
    fn membership_work_is_bounded_across_roots_patterns_and_directories() {
        // 500 roots of each kind × 256 patterns × 20,000 package directories would be
        // billions of candidate checks without the shared matching budget.
        let patterns: Vec<String> = (0..256).map(|i| format!(r#""x{i}/*""#)).collect();
        let mut files = Vec::new();
        for i in 0..500 {
            files.push((
                format!("r{i:03}/package.json"),
                format!(
                    r#"{{"private": true, "workspaces": [{}]}}"#,
                    patterns.join(",")
                )
                .into_bytes(),
            ));
            files.push((
                format!("c{i:03}/Cargo.toml"),
                format!(
                    "[workspace]\nmembers = [{}]\nexclude = [{}]\n",
                    patterns.join(","),
                    patterns.join(",")
                )
                .into_bytes(),
            ));
        }
        for i in 0..20_000 {
            files.push((
                format!("p/{i:05}/package.json"),
                br#"{"name": "p"}"#.to_vec(),
            ));
            files.push((
                format!("p/{i:05}/Cargo.toml"),
                b"[package]\nname = \"p\"\n".to_vec(),
            ));
        }
        let started = std::time::Instant::now();
        let declarations = declarations(&inventory(files), ROOMY);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(30),
            "{:?}",
            started.elapsed()
        );
        assert!(declarations
            .notes
            .values()
            .flatten()
            .any(|n| n.code == "analysis_budget"));
    }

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

    /// AM3: a target owning several folders adopts each folder group; a folder
    /// another package declares stays with the smaller ID, and a group whose
    /// paths span two of its folders stays where it is.
    #[test]
    fn a_package_with_several_folders_adopts_each_of_them() {
        let entity = |id: &str, kind: EntityKind, paths: &[&str]| Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: "fixture".into(),
            owned_paths: paths.iter().map(|p| encode_path(p.as_bytes())).collect(),
            proof: Vec::new(),
            evidence_count: 0,
            context_id: None,
            detail: None,
            reference: None,
            technology: None,
            unresolved: None,
            legacy_area_key: None,
            file_count: None,
            source_file_count: None,
        };
        let entities = vec![
            entity("repo", EntityKind::Repository, &[""]),
            entity(
                "xcode:app",
                EntityKind::Application,
                &["App", "Core", "Pkg"],
            ),
            entity("swiftpm:pkg", EntityKind::Library, &["Pkg"]),
            entity("dir:app", EntityKind::SourceGroup, &["App"]),
            entity("dir:core", EntityKind::SourceGroup, &["Core"]),
            entity("dir:pkg", EntityKind::SourceGroup, &["Pkg"]),
            entity("dir:both", EntityKind::SourceGroup, &["App/x", "Core/y"]),
            entity("dir:docs", EntityKind::SourceGroup, &["docs"]),
        ];
        let contains = |target: &str| Relation {
            id: format!("contains:{target}"),
            family: Family::Contains,
            source: "repo".into(),
            target: target.into(),
            adapter: "structure".into(),
            proof: Vec::new(),
            evidence_count: 0,
            context_id: None,
            label: None,
            protocol: None,
            conditions: Vec::new(),
        };
        let mut relations: Vec<Relation> =
            ["dir:app", "dir:core", "dir:pkg", "dir:both", "dir:docs"]
                .into_iter()
                .map(contains)
                .collect();
        reparent_groups(&entities, &mut relations, "repo");
        let parent = |group: &str| {
            relations
                .iter()
                .find(|r| r.target == group)
                .map(|r| r.source.as_str())
                .unwrap()
        };
        assert_eq!(parent("dir:app"), "xcode:app");
        assert_eq!(parent("dir:core"), "xcode:app");
        assert_eq!(parent("dir:pkg"), "swiftpm:pkg");
        assert_eq!(parent("dir:both"), "repo");
        assert_eq!(parent("dir:docs"), "repo");
    }
}
