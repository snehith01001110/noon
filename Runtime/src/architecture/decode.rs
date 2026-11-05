//! Stages 3–4 of the architecture decoder: the envelope, then a typed walk over a
//! lexically checked `serde_json::Value`. The walk is hand-written rather than
//! derived because serde would accept a struct spelled as a positional array and
//! reports failures in document order; here each object reports its byte-smallest
//! unknown key first, then visits fields in the order the contract lists them, which
//! the Swift decoder repeats exactly.

use super::model::*;
use super::{clip, fail, ArchitectureError, Code};
use serde_json::{Map, Value};

type Result<T> = std::result::Result<T, ArchitectureError>;

/// Stage 3: `schema`, then `schema_version`.
pub fn envelope(document: &Value) -> Result<()> {
    let Value::Object(map) = document else {
        return fail(Code::InvalidValue, "publication is not an object");
    };
    match map.get("schema") {
        None => return fail(Code::MissingField, "missing schema"),
        Some(Value::String(schema)) if schema == SCHEMA => {}
        Some(_) => return fail(Code::UnsupportedSchema, "unsupported schema"),
    }
    match map.get("schema_version") {
        None => fail(Code::MissingField, "missing schema_version"),
        // EN2: version 1, or 2 (fields and values this reader doesn't know).
        Some(Value::Number(n))
            if n.as_u64()
                .is_some_and(|v| (SCHEMA_VERSION..=MAX_SCHEMA_VERSION).contains(&v)) =>
        {
            Ok(())
        }
        Some(_) => fail(Code::UnsupportedSchema, "unsupported schema_version"),
    }
}

thread_local! {
    /// EN2: the walk is of a version 2 document: an object's unknown fields
    /// are kept (in its tree), and an enumeration's unknown values too.
    static OPEN: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

fn open() -> bool {
    OPEN.with(std::cell::Cell::get)
}

/// The strict parse for version 1, the open one for version 2.
fn pick<T>(
    strict: fn(&str) -> Option<T>,
    open_parse: fn(&str) -> Option<T>,
) -> fn(&str) -> Option<T> {
    if open() {
        open_parse
    } else {
        strict
    }
}

struct Obj<'a> {
    map: &'a Map<String, Value>,
    at: String,
}

fn object<'a>(value: &'a Value, allowed: &[&str], at: String) -> Result<Obj<'a>> {
    let Value::Object(map) = value else {
        return fail(Code::InvalidValue, format!("{at} is not an object"));
    };
    // serde_json's map is ordered by key bytes, so the first unknown key is the smallest.
    if let Some(key) = map
        .keys()
        .find(|key| !open() && !allowed.contains(&key.as_str()))
    {
        return fail(
            Code::UnknownField,
            format!("{at} has unknown field {}", clip(key)),
        );
    }
    Ok(Obj { map, at })
}

impl<'a> Obj<'a> {
    fn path(&self, key: &str) -> String {
        format!("{}.{key}", self.at)
    }

    fn required(&self, key: &str) -> Result<&'a Value> {
        self.map.get(key).ok_or_else(|| {
            ArchitectureError::new(Code::MissingField, format!("missing {}", self.path(key)))
        })
    }

    fn string(&self, key: &str) -> Result<String> {
        as_string(self.required(key)?, &self.path(key))
    }

    fn opt_string(&self, key: &str) -> Result<Option<String>> {
        self.map
            .get(key)
            .map(|value| as_string(value, &self.path(key)))
            .transpose()
    }

    fn integer(&self, key: &str) -> Result<u64> {
        match self.required(key)? {
            Value::Number(n) if n.as_u64().is_some() => Ok(n.as_u64().unwrap_or_default()),
            _ => fail(
                Code::InvalidValue,
                format!("{} is not an integer", self.path(key)),
            ),
        }
    }

    fn opt_integer(&self, key: &str) -> Result<Option<u64>> {
        match self.map.contains_key(key) {
            true => self.integer(key).map(Some),
            false => Ok(None),
        }
    }

    fn boolean(&self, key: &str) -> Result<bool> {
        match self.required(key)? {
            Value::Bool(b) => Ok(*b),
            _ => fail(
                Code::InvalidValue,
                format!("{} is not a boolean", self.path(key)),
            ),
        }
    }

    fn enumeration<T>(&self, key: &str, parse: fn(&str) -> Option<T>) -> Result<T> {
        let text = self.string(key)?;
        parse(&text).ok_or_else(|| {
            ArchitectureError::new(
                Code::InvalidValue,
                format!("{} has unknown value {}", self.path(key), clip(&text)),
            )
        })
    }

    /// A required array, failing at the first element past `limit`; each element is
    /// decoded before the next is counted.
    fn array<T>(
        &self,
        key: &str,
        limit: usize,
        mut element: impl FnMut(&'a Value, String) -> Result<T>,
    ) -> Result<Vec<T>> {
        let path = self.path(key);
        let Value::Array(items) = self.required(key)? else {
            return fail(Code::InvalidValue, format!("{path} is not an array"));
        };
        let mut out = Vec::new();
        for (index, item) in items.iter().enumerate() {
            if index == limit {
                return fail(
                    Code::TooMany,
                    format!("{path} has more than {limit} elements"),
                );
            }
            out.push(element(item, format!("{path}[{index}]"))?);
        }
        Ok(out)
    }

    fn strings(&self, key: &str, limit: usize) -> Result<Vec<String>> {
        self.array(key, limit, |value, at| as_string(value, &at))
    }
}

fn as_string(value: &Value, at: &str) -> Result<String> {
    match value {
        Value::String(text) => Ok(text.clone()),
        _ => fail(Code::InvalidValue, format!("{at} is not a string")),
    }
}

/// Stage 4: the typed walk. Call after `envelope`.
pub fn publication(document: &Value) -> Result<Publication> {
    let version = document
        .get("schema_version")
        .and_then(Value::as_u64)
        .unwrap_or(SCHEMA_VERSION);
    if version >= 2 {
        extended_checks(document)?;
    }
    // Reset however the walk ends (a panic included).
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            OPEN.with(|open| open.set(false));
        }
    }
    let _reset = Reset;
    OPEN.with(|open| open.set(version >= 2));
    super::model::begin_document();
    walk(document)
}

/// EN2 review: what a version 2 tree must be, before the typed walk (both
/// decoders, in this order). Every object key is a lowercase identifier
/// (`[a-z][a-z0-9_]{0,63}`, as every key this version knows is), so readers
/// that compare keys as text (Unicode-equivalent ones merge in Swift) read
/// the same document; then each record, unknown fields included, is at most
/// 256 KiB, and so is the rest (the header the store serves; EN2's second
/// review: two in one reply stay far under the app's 8 MiB frame).
fn extended_checks(document: &Value) -> Result<()> {
    fn keys(value: &Value, at: &str) -> Result<()> {
        match value {
            Value::Object(map) => {
                for (key, child) in map {
                    if super::model::unknown_spelling(key).is_none() {
                        return fail(
                            Code::UnknownField,
                            format!(
                                "{at} has field {} that isn't a lowercase identifier",
                                clip(key)
                            ),
                        );
                    }
                    keys(child, at)?;
                }
                Ok(())
            }
            Value::Array(items) => items.iter().try_for_each(|item| keys(item, at)),
            _ => Ok(()),
        }
    }
    keys(document, "publication")?;
    for collection in COLLECTIONS {
        if let Some(Value::Array(items)) = document.get(collection) {
            for (index, item) in items.iter().enumerate() {
                if super::canonical::tree_value_bytes(item).len() > MAX_RECORD_BYTES {
                    return fail(
                        Code::TooLarge,
                        format!("{collection}[{index}] is larger than 256 KiB"),
                    );
                }
            }
        }
    }
    if let Value::Object(map) = document {
        let header: Map<String, Value> = map
            .iter()
            .filter(|(key, _)| !COLLECTIONS.contains(&key.as_str()))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect();
        if super::canonical::tree_value_bytes(&Value::Object(header)).len() > MAX_RECORD_BYTES {
            return fail(
                Code::TooLarge,
                "the publication without its records is larger than 256 KiB",
            );
        }
    }
    Ok(())
}

const COLLECTIONS: [&str; 6] = [
    "entities",
    "relations",
    "evidence",
    "contexts",
    "coverage",
    "occurrences",
];

fn walk(document: &Value) -> Result<Publication> {
    let o = object(
        document,
        &[
            "schema",
            "schema_version",
            "project_id",
            "generation",
            "tier",
            "profile",
            "input_fingerprint",
            "semantic_revision",
            "publication_id",
            "adapters",
            "entities",
            "relations",
            "evidence",
            "contexts",
            "coverage",
            "occurrences",
        ],
        "publication".into(),
    )?;
    let publication = Publication {
        schema: o.string("schema")?,
        schema_version: o.integer("schema_version")?,
        project_id: o.string("project_id")?,
        generation: o.integer("generation")?,
        tier: o.enumeration("tier", Tier::parse)?,
        profile: versioned(o.required("profile")?, o.path("profile"))?,
        input_fingerprint: o.string("input_fingerprint")?,
        semantic_revision: o.string("semantic_revision")?,
        publication_id: o.string("publication_id")?,
        adapters: o.array("adapters", MAX_ADAPTERS, versioned)?,
        entities: o.array("entities", MAX_ENTITIES, entity)?,
        relations: o.array("relations", MAX_RELATIONS, relation)?,
        evidence: o.array("evidence", MAX_EVIDENCE, evidence)?,
        contexts: o.array("contexts", MAX_CONTEXTS, context)?,
        coverage: o.array("coverage", MAX_COVERAGE, coverage)?,
        occurrences: o.array("occurrences", MAX_OCCURRENCES, occurrence)?,
        extended: None,
    };
    let owned: usize = publication
        .entities
        .iter()
        .map(|e| e.owned_paths.len())
        .sum();
    if owned > MAX_TOTAL_OWNED_PATHS {
        return fail(
            Code::TooMany,
            format!("more than {MAX_TOTAL_OWNED_PATHS} owned paths"),
        );
    }
    Ok(publication)
}

fn versioned(value: &Value, at: String) -> Result<Versioned> {
    let o = object(value, &["id", "version"], at)?;
    Ok(Versioned {
        id: o.string("id")?,
        version: o.integer("version")?,
    })
}

fn proof_step(value: &Value, at: String) -> Result<ProofStep> {
    let o = object(value, &["evidence_id", "claim"], at)?;
    Ok(ProofStep {
        evidence_id: o.string("evidence_id")?,
        claim: o.opt_string("claim")?,
    })
}

fn entity(value: &Value, at: String) -> Result<Entity> {
    let o = object(
        value,
        &[
            "id",
            "kind",
            "name",
            "adapter",
            "owned_paths",
            "proof",
            "evidence_count",
            "context_id",
            "detail",
            "reference",
            "technology",
            "unresolved",
            "legacy_area_key",
            "file_count",
            "source_file_count",
        ],
        at,
    )?;
    Ok(Entity {
        id: o.string("id")?,
        kind: o.enumeration("kind", pick(EntityKind::parse, EntityKind::parse_open))?,
        name: o.string("name")?,
        adapter: o.string("adapter")?,
        owned_paths: o.strings("owned_paths", MAX_OWNED_PATHS)?,
        proof: o.array("proof", MAX_PROOF, proof_step)?,
        evidence_count: o.integer("evidence_count")?,
        context_id: o.opt_string("context_id")?,
        detail: o.opt_string("detail")?,
        reference: o.opt_string("reference")?,
        technology: o
            .map
            .get("technology")
            .map(|value| technology(value, o.path("technology")))
            .transpose()?,
        unresolved: o.opt_string("unresolved")?,
        legacy_area_key: o.opt_string("legacy_area_key")?,
        file_count: o.opt_integer("file_count")?,
        source_file_count: o.opt_integer("source_file_count")?,
    })
}

fn technology(value: &Value, at: String) -> Result<Technology> {
    let o = object(value, &["id", "label", "basis"], at)?;
    let id = o.string("id")?;
    let label = o.string("label")?;
    let b = object(o.required("basis")?, &["kind", "key"], o.path("basis"))?;
    let basis = Basis {
        kind: b.enumeration("kind", pick(BasisKind::parse, BasisKind::parse_open))?,
        key: b.string("key")?,
    };
    Ok(Technology { id, label, basis })
}

fn condition(value: &Value, at: String) -> Result<Condition> {
    let o = object(value, &["kind", "subject", "value", "negated"], at)?;
    Ok(Condition {
        kind: o.enumeration(
            "kind",
            pick(ConditionKind::parse, ConditionKind::parse_open),
        )?,
        subject: o.string("subject")?,
        value: o.opt_string("value")?,
        negated: o.boolean("negated")?,
    })
}

fn relation(value: &Value, at: String) -> Result<Relation> {
    let o = object(
        value,
        &[
            "id",
            "family",
            "source",
            "target",
            "adapter",
            "proof",
            "evidence_count",
            "context_id",
            "label",
            "protocol",
            "conditions",
        ],
        at,
    )?;
    Ok(Relation {
        id: o.string("id")?,
        family: o.enumeration("family", pick(Family::parse, Family::parse_open))?,
        source: o.string("source")?,
        target: o.string("target")?,
        adapter: o.string("adapter")?,
        proof: o.array("proof", MAX_PROOF, proof_step)?,
        evidence_count: o.integer("evidence_count")?,
        context_id: o.opt_string("context_id")?,
        label: o.opt_string("label")?,
        protocol: o.opt_string("protocol")?,
        conditions: o.array("conditions", MAX_CONDITIONS, condition)?,
    })
}

fn evidence(value: &Value, at: String) -> Result<Evidence> {
    let o = object(
        value,
        &[
            "id",
            "path",
            "digest",
            "start",
            "end",
            "line_start",
            "line_end",
        ],
        at,
    )?;
    Ok(Evidence {
        id: o.string("id")?,
        path: o.string("path")?,
        digest: o.string("digest")?,
        start: o.integer("start")?,
        end: o.integer("end")?,
        line_start: o.integer("line_start")?,
        line_end: o.integer("line_end")?,
    })
}

fn context(value: &Value, at: String) -> Result<Context> {
    let o = object(
        value,
        &[
            "id",
            "kind",
            "name",
            "adapter",
            "inputs",
            "is_default",
            "profiles",
            "parent_id",
            "instantiated_by",
        ],
        at,
    )?;
    Ok(Context {
        id: o.string("id")?,
        kind: o.enumeration("kind", pick(ContextKind::parse, ContextKind::parse_open))?,
        name: o.string("name")?,
        adapter: o.string("adapter")?,
        inputs: o.strings("inputs", MAX_INPUTS)?,
        is_default: o.boolean("is_default")?,
        profiles: o.strings("profiles", MAX_PROFILES)?,
        parent_id: o.opt_string("parent_id")?,
        instantiated_by: o.opt_string("instantiated_by")?,
    })
}

fn note(value: &Value, at: String) -> Result<Note> {
    let o = object(
        value,
        &["code", "message", "path", "subject_id", "evidence_ids"],
        at,
    )?;
    Ok(Note {
        code: o.string("code")?,
        message: o.string("message")?,
        path: o.opt_string("path")?,
        subject_id: o.opt_string("subject_id")?,
        evidence_ids: o.strings("evidence_ids", MAX_NOTE_EVIDENCE)?,
    })
}

fn coverage(value: &Value, at: String) -> Result<Coverage> {
    let o = object(
        value,
        &[
            "id",
            "entity_id",
            "adapter",
            "status",
            "declarations",
            "relations",
            "notes",
            "omitted_notes",
        ],
        at,
    )?;
    Ok(Coverage {
        id: o.string("id")?,
        entity_id: o.string("entity_id")?,
        adapter: o.string("adapter")?,
        status: o.enumeration(
            "status",
            pick(CoverageStatus::parse, CoverageStatus::parse_open),
        )?,
        declarations: o.integer("declarations")?,
        relations: o.integer("relations")?,
        notes: o.array("notes", MAX_NOTES, note)?,
        omitted_notes: o.integer("omitted_notes")?,
    })
}

fn occurrence(value: &Value, at: String) -> Result<Occurrence> {
    let o = object(
        value,
        &["id", "entity_id", "context_id", "parent_entity_id"],
        at,
    )?;
    Ok(Occurrence {
        id: o.string("id")?,
        entity_id: o.string("entity_id")?,
        context_id: o.string("context_id")?,
        parent_entity_id: o.opt_string("parent_entity_id")?,
    })
}
