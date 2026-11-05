//! Canonical bytes, derived identifiers and hashes of `architecture_map_v1`. The
//! writer is hand-written (not `serde_json::to_vec`) so key order, string escaping
//! and integer spelling are fixed by the contract rather than a library version.

use super::model::*;
use sha2::{Digest, Sha256};

/// A canonical JSON value; object keys are sorted by UTF-8 bytes when written.
pub enum Canon {
    Object(Vec<(&'static str, Canon)>),
    Array(Vec<Canon>),
    Text(String),
    Integer(u64),
    Bool(bool),
}

impl Canon {
    pub fn write(&self, out: &mut Vec<u8>) {
        match self {
            Canon::Object(fields) => {
                let mut sorted: Vec<&(&str, Canon)> = fields.iter().collect();
                sorted.sort_by(|a, b| a.0.as_bytes().cmp(b.0.as_bytes()));
                out.push(b'{');
                for (index, (key, value)) in sorted.into_iter().enumerate() {
                    if index > 0 {
                        out.push(b',');
                    }
                    write_text(key, out);
                    out.push(b':');
                    value.write(out);
                }
                out.push(b'}');
            }
            Canon::Array(items) => {
                out.push(b'[');
                for (index, item) in items.iter().enumerate() {
                    if index > 0 {
                        out.push(b',');
                    }
                    item.write(out);
                }
                out.push(b']');
            }
            Canon::Text(text) => write_text(text, out),
            Canon::Integer(value) => out.extend_from_slice(value.to_string().as_bytes()),
            Canon::Bool(value) => out.extend_from_slice(if *value { b"true" } else { b"false" }),
        }
    }

    pub fn bytes(&self) -> Vec<u8> {
        let mut out = Vec::new();
        self.write(&mut out);
        out
    }
}

fn write_text(text: &str, out: &mut Vec<u8>) {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    out.push(b'"');
    for &byte in text.as_bytes() {
        match byte {
            b'"' => out.extend_from_slice(b"\\\""),
            b'\\' => out.extend_from_slice(b"\\\\"),
            0x00..=0x1F => out.extend_from_slice(&[
                b'\\',
                b'u',
                b'0',
                b'0',
                HEX[(byte >> 4) as usize],
                HEX[(byte & 15) as usize],
            ]),
            _ => out.push(byte),
        }
    }
    out.push(b'"');
}

/// Object builder that omits absent optional fields.
struct Fields(Vec<(&'static str, Canon)>);

impl Fields {
    fn new() -> Self {
        Fields(Vec::new())
    }
    fn text(mut self, key: &'static str, value: &str) -> Self {
        self.0.push((key, Canon::Text(value.to_string())));
        self
    }
    fn opt(mut self, key: &'static str, value: &Option<String>) -> Self {
        if let Some(value) = value {
            self.0.push((key, Canon::Text(value.clone())));
        }
        self
    }
    fn int(mut self, key: &'static str, value: u64) -> Self {
        self.0.push((key, Canon::Integer(value)));
        self
    }
    fn boolean(mut self, key: &'static str, value: bool) -> Self {
        self.0.push((key, Canon::Bool(value)));
        self
    }
    fn texts(mut self, key: &'static str, values: &[String]) -> Self {
        self.0.push((
            key,
            Canon::Array(values.iter().map(|v| Canon::Text(v.clone())).collect()),
        ));
        self
    }
    fn value(mut self, key: &'static str, value: Canon) -> Self {
        self.0.push((key, value));
        self
    }
    fn done(self) -> Canon {
        Canon::Object(self.0)
    }
}

fn versioned(v: &Versioned) -> Canon {
    Fields::new()
        .text("id", &v.id)
        .int("version", v.version)
        .done()
}

fn proof(steps: &[ProofStep]) -> Canon {
    Canon::Array(
        steps
            .iter()
            .map(|s| {
                Fields::new()
                    .text("evidence_id", &s.evidence_id)
                    .opt("claim", &s.claim)
                    .done()
            })
            .collect(),
    )
}

/// `full` includes proof and evidence counts; the semantic form omits them.
pub fn entity(e: &Entity, full: bool) -> Canon {
    let mut f = Fields::new()
        .text("id", &e.id)
        .text("kind", e.kind.as_str())
        .text("name", &e.name)
        .text("adapter", &e.adapter);
    f = f.texts("owned_paths", &e.owned_paths);
    if full {
        f = f
            .value("proof", proof(&e.proof))
            .int("evidence_count", e.evidence_count);
    }
    f = f
        .opt("context_id", &e.context_id)
        .opt("detail", &e.detail)
        .opt("reference", &e.reference);
    if let Some(t) = &e.technology {
        let basis = Fields::new()
            .text("kind", t.basis.kind.as_str())
            .text("key", &t.basis.key)
            .done();
        f = f.value(
            "technology",
            Fields::new()
                .text("id", &t.id)
                .text("label", &t.label)
                .value("basis", basis)
                .done(),
        );
    }
    f = f
        .opt("unresolved", &e.unresolved)
        .opt("legacy_area_key", &e.legacy_area_key);
    if let Some(n) = e.file_count {
        f = f.int("file_count", n);
    }
    if let Some(n) = e.source_file_count {
        f = f.int("source_file_count", n);
    }
    f.done()
}

pub fn condition(c: &Condition) -> Canon {
    Fields::new()
        .text("kind", c.kind.as_str())
        .text("subject", &c.subject)
        .opt("value", &c.value)
        .boolean("negated", c.negated)
        .done()
}

pub fn conditions(cs: &[Condition]) -> Canon {
    Canon::Array(cs.iter().map(condition).collect())
}

pub fn relation(r: &Relation, full: bool) -> Canon {
    let mut f = Fields::new()
        .text("id", &r.id)
        .text("family", r.family.as_str())
        .text("source", &r.source)
        .text("target", &r.target)
        .text("adapter", &r.adapter);
    if full {
        f = f
            .value("proof", proof(&r.proof))
            .int("evidence_count", r.evidence_count);
    }
    f.opt("context_id", &r.context_id)
        .opt("label", &r.label)
        .opt("protocol", &r.protocol)
        .value("conditions", conditions(&r.conditions))
        .done()
}

pub fn evidence(e: &Evidence) -> Canon {
    Fields::new()
        .text("id", &e.id)
        .text("path", &e.path)
        .text("digest", &e.digest)
        .int("start", e.start)
        .int("end", e.end)
        .int("line_start", e.line_start)
        .int("line_end", e.line_end)
        .done()
}

pub fn context(c: &Context) -> Canon {
    Fields::new()
        .text("id", &c.id)
        .text("kind", c.kind.as_str())
        .text("name", &c.name)
        .text("adapter", &c.adapter)
        .texts("inputs", &c.inputs)
        .boolean("is_default", c.is_default)
        .texts("profiles", &c.profiles)
        .opt("parent_id", &c.parent_id)
        .opt("instantiated_by", &c.instantiated_by)
        .done()
}

pub fn note(n: &Note, full: bool) -> Canon {
    let f = Fields::new()
        .text("code", &n.code)
        .text("message", &n.message)
        .opt("path", &n.path)
        .opt("subject_id", &n.subject_id);
    if full {
        f.texts("evidence_ids", &n.evidence_ids)
    } else {
        f
    }
    .done()
}

pub fn coverage(c: &Coverage, full: bool) -> Canon {
    Fields::new()
        .text("id", &c.id)
        .text("entity_id", &c.entity_id)
        .text("adapter", &c.adapter)
        .text("status", c.status.as_str())
        .int("declarations", c.declarations)
        .int("relations", c.relations)
        .value(
            "notes",
            Canon::Array(c.notes.iter().map(|n| note(n, full)).collect()),
        )
        .int("omitted_notes", c.omitted_notes)
        .done()
}

pub fn occurrence(o: &Occurrence) -> Canon {
    Fields::new()
        .text("id", &o.id)
        .text("entity_id", &o.entity_id)
        .text("context_id", &o.context_id)
        .opt("parent_entity_id", &o.parent_entity_id)
        .done()
}

fn records(p: &Publication, full: bool) -> Vec<(&'static str, Canon)> {
    vec![
        (
            "entities",
            Canon::Array(p.entities.iter().map(|e| entity(e, full)).collect()),
        ),
        (
            "relations",
            Canon::Array(p.relations.iter().map(|r| relation(r, full)).collect()),
        ),
        (
            "contexts",
            Canon::Array(p.contexts.iter().map(context).collect()),
        ),
        (
            "coverage",
            Canon::Array(p.coverage.iter().map(|c| coverage(c, full)).collect()),
        ),
        (
            "occurrences",
            Canon::Array(p.occurrences.iter().map(occurrence).collect()),
        ),
    ]
}

/// The whole publication, envelope included.
pub fn publication(p: &Publication) -> Canon {
    let mut fields = vec![
        ("project_id", Canon::Text(p.project_id.clone())),
        ("generation", Canon::Integer(p.generation)),
        (
            "input_fingerprint",
            Canon::Text(p.input_fingerprint.clone()),
        ),
        ("publication_id", Canon::Text(p.publication_id.clone())),
    ];
    fields.extend(identity_fields(p));
    Canon::Object(fields)
}

/// Every field `publication_id` covers.
fn identity_fields(p: &Publication) -> Vec<(&'static str, Canon)> {
    let mut fields = vec![
        ("schema", Canon::Text(p.schema.clone())),
        ("schema_version", Canon::Integer(p.schema_version)),
        ("tier", Canon::Text(p.tier.as_str().to_string())),
        ("profile", versioned(&p.profile)),
        (
            "semantic_revision",
            Canon::Text(p.semantic_revision.clone()),
        ),
        (
            "adapters",
            Canon::Array(p.adapters.iter().map(versioned).collect()),
        ),
        (
            "evidence",
            Canon::Array(p.evidence.iter().map(evidence).collect()),
        ),
    ];
    fields.extend(records(p, true));
    fields
}

pub fn sha256_label(bytes: &[u8]) -> String {
    format!("sha256:{}", hex(&Sha256::digest(bytes)))
}

fn hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(HEX[(byte >> 4) as usize] as char);
        out.push(HEX[(byte & 15) as usize] as char);
    }
    out
}

pub fn semantic_revision(p: &Publication) -> String {
    if let Some(tree) = &p.extended {
        return sha256_label(&tree_bytes(tree, Form::Semantic, p));
    }
    let mut fields = vec![
        ("schema", Canon::Text("atlas.architecture-semantic".into())),
        ("schema_version", Canon::Integer(SCHEMA_VERSION)),
    ];
    fields.extend(records(p, false));
    sha256_label(&Canon::Object(fields).bytes())
}

pub fn publication_id(p: &Publication) -> String {
    if let Some(tree) = &p.extended {
        return sha256_label(&tree_bytes(tree, Form::Identity, p));
    }
    sha256_label(&Canon::Object(identity_fields(p)).bytes())
}

/// The whole publication's canonical bytes: a version 2 document's from its
/// tree (EN2), with the envelope as `p` has it.
pub fn publication_bytes(p: &Publication) -> Vec<u8> {
    match &p.extended {
        Some(tree) => tree_bytes(tree, Form::Whole, p),
        None => publication(p).bytes(),
    }
}

/// EN2: which of a version 2 tree's fields a form covers.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Form {
    /// Everything as the tree has it (a record, a header).
    Raw,
    /// Everything, the envelope as the typed publication has it.
    Whole,
    /// What `publication_id` covers: all but the envelope.
    Identity,
    /// What `semantic_revision` covers: the records (and any field this
    /// reader doesn't know), without proof, evidence counts and note
    /// evidence, under the semantic schema's name.
    Semantic,
}

const ENVELOPE: [&str; 4] = [
    "project_id",
    "generation",
    "input_fingerprint",
    "publication_id",
];
/// Top-level fields the semantic form leaves out (besides the envelope).
const NOT_SEMANTIC: [&str; 5] = [
    "semantic_revision",
    "tier",
    "profile",
    "adapters",
    "evidence",
];

/// EN2: any part of a version 2 tree's canonical bytes, as it is (a record
/// the store serves, one whose size is checked).
pub fn tree_value_bytes(value: &serde_json::Value) -> Vec<u8> {
    let mut out = Vec::new();
    write_tree(value, Form::Raw, None, &mut Vec::new(), &mut out);
    out
}

/// A tree's canonical bytes in `form`: keys sorted by bytes, spelled as
/// `Canon` writes them (the lexical stage leaves only objects, arrays,
/// strings, integers and booleans).
fn tree_bytes(tree: &serde_json::Value, form: Form, p: &Publication) -> Vec<u8> {
    let mut out = Vec::new();
    let mut path = Vec::new();
    write_tree(tree, form, Some(p), &mut path, &mut out);
    out
}

fn write_tree<'a>(
    value: &'a serde_json::Value,
    form: Form,
    p: Option<&Publication>,
    path: &mut Vec<&'a str>,
    out: &mut Vec<u8>,
) {
    use serde_json::Value;
    match value {
        Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort_by(|a, b| a.as_bytes().cmp(b.as_bytes()));
            out.push(b'{');
            let mut first = true;
            for key in keys {
                let top = path.is_empty();
                let skip = match form {
                    Form::Raw | Form::Whole => false,
                    Form::Identity => top && ENVELOPE.contains(&key.as_str()),
                    Form::Semantic => {
                        (top && (ENVELOPE.contains(&key.as_str())
                            || NOT_SEMANTIC.contains(&key.as_str())))
                            || (matches!(path.as_slice(), ["entities", "*"] | ["relations", "*"])
                                && matches!(key.as_str(), "proof" | "evidence_count"))
                            || (path.as_slice() == ["coverage", "*", "notes", "*"]
                                && key == "evidence_ids")
                    }
                };
                if skip {
                    continue;
                }
                if !std::mem::take(&mut first) {
                    out.push(b',');
                }
                write_text(key, out);
                out.push(b':');
                match (top, form, key.as_str(), p) {
                    (true, Form::Semantic, "schema", _) => {
                        write_text("atlas.architecture-semantic", out)
                    }
                    (true, Form::Whole, "project_id", Some(p)) => write_text(&p.project_id, out),
                    (true, Form::Whole, "generation", Some(p)) => {
                        out.extend_from_slice(p.generation.to_string().as_bytes())
                    }
                    (true, Form::Whole, "input_fingerprint", Some(p)) => {
                        write_text(&p.input_fingerprint, out)
                    }
                    (true, Form::Whole, "publication_id", Some(p)) => {
                        write_text(&p.publication_id, out)
                    }
                    _ => {
                        path.push(key);
                        write_tree(&map[key.as_str()], form, p, path, out);
                        path.pop();
                    }
                }
            }
            out.push(b'}');
        }
        Value::Array(items) => {
            out.push(b'[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(b',');
                }
                path.push("*");
                write_tree(item, form, p, path, out);
                path.pop();
            }
            out.push(b']');
        }
        Value::String(text) => write_text(text, out),
        Value::Number(n) => {
            out.extend_from_slice(n.as_u64().unwrap_or_default().to_string().as_bytes())
        }
        Value::Bool(value) => out.extend_from_slice(if *value { b"true" } else { b"false" }),
        // Refused by the lexical stage.
        Value::Null => out.extend_from_slice(b"null"),
    }
}

/// `H(tag, fields…)`: SHA-256 over each part as an 8-byte big-endian length then its
/// bytes; an absent field is zero-length.
pub fn derived(tag: &str, fields: &[Option<&[u8]>]) -> String {
    let mut hasher = Sha256::new();
    for part in std::iter::once(Some(tag.as_bytes())).chain(fields.iter().copied()) {
        let part = part.unwrap_or_default();
        hasher.update((part.len() as u64).to_be_bytes());
        hasher.update(part);
    }
    hex(&hasher.finalize())
}

pub fn relation_id(r: &Relation) -> String {
    let conditions = conditions(&r.conditions).bytes();
    fn text(value: &Option<String>) -> Option<&[u8]> {
        value.as_deref().map(str::as_bytes)
    }
    format!(
        "relation:{}",
        derived(
            "atlas.relation.v1",
            &[
                Some(r.adapter.as_bytes()),
                Some(r.family.as_str().as_bytes()),
                Some(r.source.as_bytes()),
                Some(r.target.as_bytes()),
                text(&r.context_id),
                text(&r.label),
                text(&r.protocol),
                Some(&conditions),
            ],
        )
    )
}

pub fn evidence_id(e: &Evidence) -> String {
    let (start, end) = (e.start.to_string(), e.end.to_string());
    format!(
        "evidence:{}",
        derived(
            "atlas.evidence.v1",
            &[
                Some(e.path.as_bytes()),
                Some(e.digest.as_bytes()),
                Some(start.as_bytes()),
                Some(end.as_bytes())
            ]
        )
    )
}

pub fn coverage_id(c: &Coverage) -> String {
    format!(
        "coverage:{}",
        derived(
            "atlas.coverage.v1",
            &[Some(c.adapter.as_bytes()), Some(c.entity_id.as_bytes())]
        )
    )
}

pub fn occurrence_id(o: &Occurrence) -> String {
    format!(
        "occurrence:{}",
        derived(
            "atlas.occurrence.v1",
            &[Some(o.entity_id.as_bytes()), Some(o.context_id.as_bytes())]
        )
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::model::Versioned;

    /// SM17: an adapter version bump changes which publication this is and what
    /// the cache reuses, never the facts' meaning or their identities.
    #[test]
    fn an_adapter_version_bump_changes_the_publication_not_its_meaning() {
        let path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures/architecture/vectors/valid-base.json");
        let p = crate::architecture::validate::decode_publication(&std::fs::read(path).unwrap())
            .unwrap();
        let mut bumped = p.clone();
        bumped.adapters[0].version += 1;
        assert_eq!(semantic_revision(&bumped), semantic_revision(&p));
        assert_ne!(publication_id(&bumped), publication_id(&p));
        // Validation re-derives every record ID and both hashes: the stored IDs
        // still hold under the bumped adapter.
        assert!(
            crate::architecture::validate::validate(&bumped).is_err(),
            "a stale ID is caught"
        );
        bumped.publication_id = publication_id(&bumped);
        crate::architecture::validate::validate(&bumped).unwrap();
        // The extraction cache keys by adapter version, so a bump re-extracts.
        let (old, new) = (
            Versioned {
                id: "web_imports".into(),
                version: 1,
            },
            Versioned {
                id: "web_imports".into(),
                version: 2,
            },
        );
        let profile = Versioned {
            id: "default".into(),
            version: 1,
        };
        let key = |a: &Versioned| crate::architecture::cache::key(&[7; 32], b"a.ts", a, &profile);
        assert_ne!(key(&old), key(&new));
        assert_eq!(key(&old), key(&old.clone()));
    }
}
