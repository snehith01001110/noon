//! The staged `architecture_map_v1` decoder and validator. Each stage visits the
//! envelope, then adapters, entities, relations, evidence, contexts, coverage and
//! occurrences, records in array order and fields in contract order, and reports the
//! first failure; `ArchitectureProtocol.swift` repeats the same order.

use super::canonical::{self, Canon};
use super::decode;
use super::lexical;
use super::model::*;
use super::text::*;
use super::{clip, fail, ArchitectureError, Code};
use std::collections::{BTreeMap, BTreeSet, HashMap};

type Result<T> = std::result::Result<T, ArchitectureError>;

/// Decodes and fully validates one publication document.
pub fn decode_publication(bytes: &[u8]) -> Result<Publication> {
    if bytes.len() > MAX_BYTES {
        return fail(Code::TooLarge, "publication is larger than 64 MiB");
    }
    lexical::check(bytes)?;
    let document: serde_json::Value = serde_json::from_slice(bytes)
        .map_err(|error| ArchitectureError::new(Code::MalformedJson, error.to_string()))?;
    decode::envelope(&document)?;
    let mut publication = decode::publication(&document)?;
    // EN2: a version 2 document keeps its tree (its unknown fields).
    if publication.schema_version >= 2 {
        publication.extended = Some(std::sync::Arc::new(document));
    } else {
        drop(document);
    }
    validate(&publication)?;
    Ok(publication)
}

/// Stages 5–9 on an already typed publication (producers call this before writing).
pub fn validate(p: &Publication) -> Result<()> {
    grammar(p)?;
    arrays(p)?;
    structure(p)?;
    derived_ids(p)?;
    hashes(p)
}

/// The first decode count limit a typed publication exceeds, if any. `validate`
/// checks grammar and structure; these limits are enforced when decoding.
pub fn exceeds_limits(p: &Publication) -> Option<String> {
    let counts = [
        ("entities", p.entities.len(), MAX_ENTITIES),
        ("relations", p.relations.len(), MAX_RELATIONS),
        ("evidence records", p.evidence.len(), MAX_EVIDENCE),
        ("contexts", p.contexts.len(), MAX_CONTEXTS),
        ("coverage records", p.coverage.len(), MAX_COVERAGE),
        ("occurrences", p.occurrences.len(), MAX_OCCURRENCES),
        ("adapters", p.adapters.len(), MAX_ADAPTERS),
        (
            "owned paths",
            p.entities.iter().map(|e| e.owned_paths.len()).sum(),
            MAX_TOTAL_OWNED_PATHS,
        ),
    ];
    if let Some((what, count, limit)) = counts.into_iter().find(|(_, count, limit)| count > limit) {
        return Some(format!("{count} {what} exceed the limit of {limit}"));
    }
    // Per-record bounds the decoder enforces, so a worker never writes what a
    // reader rejects.
    let records = p
        .contexts
        .iter()
        .flat_map(|c| {
            [
                ("context inputs", c.inputs.len(), MAX_INPUTS),
                ("context profiles", c.profiles.len(), MAX_PROFILES),
            ]
        })
        .chain(
            p.entities
                .iter()
                .map(|e| ("entity proof steps", e.proof.len(), MAX_PROOF)),
        )
        .chain(p.relations.iter().flat_map(|r| {
            [
                ("relation proof steps", r.proof.len(), MAX_PROOF),
                ("relation conditions", r.conditions.len(), MAX_CONDITIONS),
            ]
        }))
        .chain(
            p.coverage
                .iter()
                .map(|c| ("coverage notes", c.notes.len(), MAX_NOTES)),
        );
    records
        .into_iter()
        .find(|(_, count, limit)| count > limit)
        .map(|(what, count, limit)| {
            format!("{count} {what} in one record exceed the limit of {limit}")
        })
}

/// Canonical bytes of a valid publication.
pub fn encode_publication(p: &Publication) -> Vec<u8> {
    canonical::publication_bytes(p)
}

// --- stage 5: field grammar -------------------------------------------------

fn ascii_grammar(value: &str, first: fn(u8) -> bool, rest: fn(u8) -> bool, max: usize) -> bool {
    let bytes = value.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= max
        && first(bytes[0])
        && bytes[1..].iter().all(|b| rest(*b))
}

fn lower_or_digit(b: u8) -> bool {
    b.is_ascii_lowercase() || b.is_ascii_digit()
}

pub fn is_note_code(value: &str) -> bool {
    ascii_grammar(
        value,
        |b| b.is_ascii_lowercase(),
        |b| lower_or_digit(b) || b == b'_',
        64,
    )
}

pub fn is_profile_name(value: &str) -> bool {
    ascii_grammar(
        value,
        |b| b.is_ascii_alphanumeric(),
        |b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'),
        64,
    )
}

fn is_environment_name(value: &str) -> bool {
    ascii_grammar(
        value,
        |b| b.is_ascii_alphabetic() || b == b'_',
        |b| b.is_ascii_alphanumeric() || b == b'_',
        128,
    )
}

fn is_technology_id(value: &str) -> bool {
    ascii_grammar(
        value,
        lower_or_digit,
        |b| lower_or_digit(b) || matches!(b, b'_' | b'.' | b'-'),
        64,
    )
}

fn is_protocol(value: &str) -> bool {
    ascii_grammar(
        value,
        |b| b.is_ascii_lowercase(),
        |b| lower_or_digit(b) || matches!(b, b'+' | b'.' | b'-'),
        32,
    )
}

pub fn is_legacy_area_key(value: &str) -> bool {
    let suffix = value
        .strip_prefix("dir:")
        .or_else(|| value.strip_prefix("module-family:"));
    suffix.is_some_and(|s| {
        ascii_grammar(
            s,
            |b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'),
            |b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'),
            4_000,
        )
    })
}

fn invalid<T>(message: impl Into<String>) -> Result<T> {
    fail(Code::InvalidValue, message)
}

fn adapter_field(adapter: &str, at: &str) -> Result<()> {
    if !is_adapter_id(adapter) || RESERVED_ADAPTERS.contains(&adapter) {
        return fail(
            Code::InvalidIdentifier,
            format!("{at} adapter {} is not an adapter ID", clip(adapter)),
        );
    }
    Ok(())
}

fn optional_text(value: &Option<String>, max: usize, field: &str) -> Result<()> {
    value
        .as_deref()
        .map_or(Ok(()), |text| check_text(text, 1, max, field))
}

fn proof_grammar(proof: &[ProofStep], evidence_count: u64, at: &str) -> Result<()> {
    for step in proof {
        check_derived_id(&step.evidence_id, "evidence", &format!("{at} proof"))?;
        optional_text(&step.claim, 256, &format!("{at} claim"))?;
    }
    if evidence_count < proof.len() as u64 {
        return invalid(format!("{at} evidence_count is below its proof length"));
    }
    Ok(())
}

fn record_size(record: Canon, at: &str) -> Result<()> {
    if record.bytes().len() > MAX_RECORD_BYTES {
        return fail(Code::TooLarge, format!("{at} is larger than 256 KiB"));
    }
    Ok(())
}

fn grammar(p: &Publication) -> Result<()> {
    if !is_uuid(&p.project_id) {
        return fail(
            Code::InvalidIdentifier,
            "project_id is not a lowercase UUID",
        );
    }
    if !is_adapter_id(&p.profile.id) {
        return fail(
            Code::InvalidIdentifier,
            "profile id is not an adapter-style ID",
        );
    }
    if !(1..=65_535).contains(&p.profile.version) {
        return invalid("profile version is out of range");
    }
    for (field, value) in [
        ("input_fingerprint", &p.input_fingerprint),
        ("semantic_revision", &p.semantic_revision),
        ("publication_id", &p.publication_id),
    ] {
        if !is_digest(value) {
            return invalid(format!("{field} is not a sha256 digest"));
        }
    }
    for adapter in &p.adapters {
        adapter_field(&adapter.id, "adapters")?;
        if !(1..=65_535).contains(&adapter.version) {
            return invalid(format!("adapter {} version is out of range", adapter.id));
        }
    }
    if !p.adapters.iter().any(|a| a.id == "atlas") {
        return invalid("adapters must include atlas");
    }
    for e in &p.entities {
        entity_grammar(e)?;
    }
    for r in &p.relations {
        relation_grammar(r)?;
    }
    for e in &p.evidence {
        evidence_grammar(e)?;
    }
    for c in &p.contexts {
        context_grammar(c)?;
    }
    for c in &p.coverage {
        coverage_grammar(c)?;
    }
    for o in &p.occurrences {
        check_derived_id(&o.id, "occurrence", "occurrence id")?;
        check_record_id(&o.entity_id, None, "occurrence entity_id")?;
        check_record_id(&o.context_id, None, "occurrence context_id")?;
        if let Some(parent) = &o.parent_entity_id {
            check_record_id(parent, None, "occurrence parent_entity_id")?;
        }
        record_size(canonical::occurrence(o), "occurrence")?;
    }
    Ok(())
}

pub(super) fn entity_grammar(e: &Entity) -> Result<()> {
    adapter_field(&e.adapter, "entity")?;
    check_record_id(&e.id, Some(&e.adapter), "entity id")?;
    let at = format!("entity {}", clip(&e.id));
    check_text(&e.name, 1, 256, &format!("{at} name"))?;
    for path in &e.owned_paths {
        // The root is owned by the repository and by packages declared at the root.
        decode_path(
            path,
            // EN2: rules about specific kinds leave a newer schema's alone.
            matches!(
                e.kind,
                EntityKind::Repository
                    | EntityKind::Application
                    | EntityKind::Library
                    | EntityKind::Unknown(_)
            ),
        )?;
    }
    proof_grammar(&e.proof, e.evidence_count, &at)?;
    if let Some(context) = &e.context_id {
        check_record_id(context, None, &format!("{at} context_id"))?;
    }
    optional_text(&e.detail, 256, &format!("{at} detail"))?;
    optional_text(&e.reference, 256, &format!("{at} reference"))?;
    if let Some(t) = &e.technology {
        if !is_technology_id(&t.id) {
            return fail(
                Code::InvalidIdentifier,
                format!("{at} technology id is invalid"),
            );
        }
        check_text(&t.label, 1, 64, &format!("{at} technology label"))?;
        check_text(&t.basis.key, 1, 256, &format!("{at} technology basis key"))?;
    }
    if let Some(code) = &e.unresolved {
        if !is_note_code(code) {
            return invalid(format!("{at} unresolved is not a code"));
        }
        use EntityKind::*;
        if !matches!(
            e.kind,
            Interface | ExternalEndpoint | Ingress | Setting | BuildStep | Unknown(_)
        ) {
            return invalid(format!(
                "{at} kind {} cannot be unresolved",
                e.kind.as_str()
            ));
        }
    }
    if let Some(key) = &e.legacy_area_key {
        if e.kind != EntityKind::SourceGroup || !is_legacy_area_key(key) {
            return fail(
                Code::LegacyArea,
                format!("{at} has an invalid legacy_area_key"),
            );
        }
    }
    match (e.file_count, e.source_file_count) {
        (None, None) => {}
        (Some(files), Some(source))
            if matches!(e.kind, EntityKind::SourceGroup | EntityKind::Unknown(_))
                && source <= files => {}
        _ => {
            return invalid(format!(
                "{at} file counts need a source_group, both counts and source_file_count at most file_count"
            ))
        }
    }
    record_size(canonical::entity(e, true), &at)
}

fn relation_grammar(r: &Relation) -> Result<()> {
    check_derived_id(&r.id, "relation", "relation id")?;
    let at = format!("relation {}", clip(&r.id));
    check_record_id(&r.source, None, &format!("{at} source"))?;
    check_record_id(&r.target, None, &format!("{at} target"))?;
    adapter_field(&r.adapter, &at)?;
    proof_grammar(&r.proof, r.evidence_count, &at)?;
    if r.family == Family::Contains && (r.context_id.is_some() || !r.conditions.is_empty()) {
        return invalid(format!("{at}: contains takes no context or conditions"));
    }
    if let Some(context) = &r.context_id {
        check_record_id(context, None, &format!("{at} context_id"))?;
    }
    optional_text(&r.label, 256, &format!("{at} label"))?;
    if let Some(protocol) = &r.protocol {
        if !is_protocol(protocol) {
            return invalid(format!("{at} protocol is invalid"));
        }
    }
    for c in &r.conditions {
        condition_grammar(c, &at)?;
    }
    record_size(canonical::relation(r, true), &at)
}

pub(super) fn condition_grammar(c: &Condition, at: &str) -> Result<()> {
    let at = format!("{at} condition {}", c.kind.as_str());
    if c.kind.is_known() && (c.kind == ConditionKind::EnvironmentEquals) != c.value.is_some() {
        return invalid(format!(
            "{at}: value is required exactly for environment_equals"
        ));
    }
    match c.kind {
        ConditionKind::EnvironmentEquals => {
            if !is_environment_name(&c.subject) {
                return invalid(format!("{at} subject is not an environment variable name"));
            }
        }
        ConditionKind::ProfileActive => {
            if !is_profile_name(&c.subject) {
                return invalid(format!("{at} subject is not a profile name"));
            }
        }
        ConditionKind::BuildScope => {
            if !matches!(c.subject.as_str(), "dev" | "build" | "test") {
                return invalid(format!("{at} subject is not a build scope"));
            }
        }
        ConditionKind::FeatureEnabled => {
            check_text(&c.subject, 1, 256, &at)?;
            let parts: Vec<&str> = c.subject.split('/').collect();
            if parts.len() != 2 || parts.iter().any(|part| part.is_empty()) {
                return invalid(format!("{at} subject is not package/feature"));
            }
        }
        ConditionKind::TargetMatches | ConditionKind::Expression | ConditionKind::Unknown(_) => {
            check_text(&c.subject, 1, 256, &at)?
        }
    }
    if let Some(value) = &c.value {
        check_text(value, 0, 256, &format!("{at} value"))?;
        if is_sensitive_key(&c.subject) {
            return fail(
                Code::UnredactedCredential,
                format!("{at} compares a credential variable"),
            );
        }
    }
    Ok(())
}

fn evidence_grammar(e: &Evidence) -> Result<()> {
    check_derived_id(&e.id, "evidence", "evidence id")?;
    decode_path(&e.path, false)?;
    if !is_digest(&e.digest) {
        return invalid("evidence digest is not a sha256 digest");
    }
    let path_only = e.start == 0 && e.end == 0 && e.line_start == 1 && e.line_end == 1;
    if !(e.start < e.end || path_only) {
        return invalid(format!(
            "evidence {} has an empty or reversed range",
            clip(&e.id)
        ));
    }
    if e.line_start == 0 || e.line_start > e.line_end {
        return invalid(format!("evidence {} has invalid lines", clip(&e.id)));
    }
    record_size(canonical::evidence(e), "evidence")
}

fn context_grammar(c: &Context) -> Result<()> {
    adapter_field(&c.adapter, "context")?;
    check_record_id(&c.id, Some(&c.adapter), "context id")?;
    let at = format!("context {}", clip(&c.id));
    check_text(&c.name, 1, 256, &format!("{at} name"))?;
    for input in &c.inputs {
        decode_path(input, false)?;
    }
    if let Some(profile) = c.profiles.iter().find(|p| !is_profile_name(p)) {
        return invalid(format!("{at} profile {} is invalid", clip(profile)));
    }
    if c.is_default && !c.profiles.is_empty() {
        return invalid(format!("{at}: a default context has no profiles"));
    }
    if let Some(parent) = &c.parent_id {
        check_record_id(parent, None, &format!("{at} parent_id"))?;
    }
    if let Some(entity) = &c.instantiated_by {
        check_record_id(entity, None, &format!("{at} instantiated_by"))?;
    }
    record_size(canonical::context(c), &at)
}

fn coverage_grammar(c: &Coverage) -> Result<()> {
    check_derived_id(&c.id, "coverage", "coverage id")?;
    check_record_id(&c.entity_id, None, "coverage entity_id")?;
    adapter_field(&c.adapter, "coverage")?;
    for n in &c.notes {
        if !is_note_code(&n.code) {
            return invalid(format!("note code {} is invalid", clip(&n.code)));
        }
        check_text(&n.message, 1, 512, "note message")?;
        if let Some(path) = &n.path {
            decode_path(path, false)?;
        }
        if let Some(subject) = &n.subject_id {
            if check_record_id(subject, None, "note subject_id").is_err() {
                check_derived_id(subject, "relation", "note subject_id")?;
            }
        }
        for id in &n.evidence_ids {
            check_derived_id(id, "evidence", "note evidence_ids")?;
        }
    }
    if c.omitted_notes > 0 && c.notes.len() < MAX_NOTES {
        return invalid("omitted_notes is set although fewer than 64 notes are present");
    }
    record_size(canonical::coverage(c, true), "coverage")
}

// --- stage 6: array rules -----------------------------------------------------

/// Strictly increasing record IDs: equal neighbours are duplicates, others unsorted.
fn record_order<'a>(ids: impl Iterator<Item = &'a str>, what: &str) -> Result<()> {
    let mut previous: Option<&str> = None;
    for id in ids {
        if let Some(prev) = previous {
            match prev.as_bytes().cmp(id.as_bytes()) {
                std::cmp::Ordering::Equal => {
                    return fail(
                        Code::DuplicateIdentifier,
                        format!("{what} {} appears twice", clip(id)),
                    )
                }
                std::cmp::Ordering::Greater => {
                    return fail(Code::NotCanonical, format!("{what} are not sorted by id"))
                }
                std::cmp::Ordering::Less => {}
            }
        }
        previous = Some(id);
    }
    Ok(())
}

fn strictly_increasing<T: Ord>(items: impl Iterator<Item = T>, what: &str) -> Result<()> {
    let mut previous: Option<T> = None;
    for item in items {
        if previous.as_ref().is_some_and(|prev| *prev >= item) {
            return fail(
                Code::NotCanonical,
                format!("{what} are not sorted and unique"),
            );
        }
        previous = Some(item);
    }
    Ok(())
}

fn unique_proof(proof: &[ProofStep], at: &str) -> Result<()> {
    let mut seen = BTreeSet::new();
    if proof
        .iter()
        .any(|step| !seen.insert(step.evidence_id.as_str()))
    {
        return fail(Code::NotCanonical, format!("{at} proof repeats evidence"));
    }
    Ok(())
}

/// `(code, message, path, subject_id)`; an absent field sorts first.
type NoteKey<'a> = (&'a [u8], &'a [u8], Option<&'a [u8]>, Option<&'a [u8]>);

fn note_key(n: &Note) -> NoteKey<'_> {
    (
        n.code.as_bytes(),
        n.message.as_bytes(),
        n.path.as_deref().map(str::as_bytes),
        n.subject_id.as_deref().map(str::as_bytes),
    )
}

fn arrays(p: &Publication) -> Result<()> {
    for pair in p.adapters.windows(2) {
        match pair[0].id.as_bytes().cmp(pair[1].id.as_bytes()) {
            std::cmp::Ordering::Equal => {
                return fail(
                    Code::MixedVersions,
                    format!("adapter {} is listed twice", pair[0].id),
                )
            }
            std::cmp::Ordering::Greater => {
                return fail(Code::NotCanonical, "adapters are not sorted by id")
            }
            std::cmp::Ordering::Less => {}
        }
    }
    record_order(p.entities.iter().map(|e| e.id.as_str()), "entities")?;
    for e in &p.entities {
        let raw: Vec<Vec<u8>> = e
            .owned_paths
            .iter()
            .map(|path| decode_path(path, true))
            .collect::<Result<_>>()?;
        strictly_increasing(raw.iter(), "owned_paths")?;
        unique_proof(&e.proof, "entity")?;
    }
    record_order(p.relations.iter().map(|r| r.id.as_str()), "relations")?;
    for r in &p.relations {
        unique_proof(&r.proof, "relation")?;
        strictly_increasing(
            r.conditions.iter().map(|c| canonical::condition(c).bytes()),
            "conditions",
        )?;
    }
    record_order(p.evidence.iter().map(|e| e.id.as_str()), "evidence")?;
    record_order(p.contexts.iter().map(|c| c.id.as_str()), "contexts")?;
    for c in &p.contexts {
        let mut seen = BTreeSet::new();
        if c.inputs.iter().any(|input| !seen.insert(input.as_str())) {
            return fail(Code::NotCanonical, "context inputs repeat a path");
        }
        strictly_increasing(c.profiles.iter().map(|s| s.as_bytes()), "profiles")?;
    }
    record_order(p.coverage.iter().map(|c| c.id.as_str()), "coverage")?;
    for c in &p.coverage {
        strictly_increasing(c.notes.iter().map(note_key), "notes")?;
        for n in &c.notes {
            strictly_increasing(
                n.evidence_ids.iter().map(|s| s.as_bytes()),
                "note evidence_ids",
            )?;
        }
    }
    record_order(p.occurrences.iter().map(|o| o.id.as_str()), "occurrences")
}

// --- stage 7: references and structure -------------------------------------------

struct Index<'a> {
    entities: BTreeMap<&'a str, &'a Entity>,
    relations: BTreeSet<&'a str>,
    evidence: BTreeSet<&'a str>,
    contexts: BTreeMap<&'a str, &'a Context>,
    adapters: BTreeSet<&'a str>,
}

impl<'a> Index<'a> {
    fn new(p: &'a Publication) -> Self {
        Index {
            entities: p.entities.iter().map(|e| (e.id.as_str(), e)).collect(),
            relations: p.relations.iter().map(|r| r.id.as_str()).collect(),
            evidence: p.evidence.iter().map(|e| e.id.as_str()).collect(),
            contexts: p.contexts.iter().map(|c| (c.id.as_str(), c)).collect(),
            adapters: p.adapters.iter().map(|a| a.id.as_str()).collect(),
        }
    }

    fn adapter(&self, id: &str) -> Result<()> {
        self.check(self.adapters.contains(id), "adapter", id)
    }
    fn entity(&self, id: &str) -> Result<()> {
        self.check(self.entities.contains_key(id), "entity", id)
    }
    fn context(&self, id: &str) -> Result<()> {
        self.check(self.contexts.contains_key(id), "context", id)
    }
    fn proof(&self, proof: &[ProofStep]) -> Result<()> {
        proof.iter().try_for_each(|step| {
            self.check(
                self.evidence.contains(step.evidence_id.as_str()),
                "evidence",
                &step.evidence_id,
            )
        })
    }
    fn check(&self, found: bool, what: &str, id: &str) -> Result<()> {
        if !found {
            return fail(
                Code::DanglingReference,
                format!("unknown {what} {}", clip(id)),
            );
        }
        Ok(())
    }
    fn home(&self, entity: &str) -> Option<&'a str> {
        self.entities
            .get(entity)
            .and_then(|e| e.context_id.as_deref())
    }
}

fn structure(p: &Publication) -> Result<()> {
    let index = Index::new(p);
    references(p, &index)?;

    let repositories: Vec<&Entity> = p
        .entities
        .iter()
        .filter(|e| e.kind == EntityKind::Repository)
        .collect();
    if repositories.len() != 1 || repositories[0].owned_paths != [String::new()] {
        return fail(
            Code::RepositoryEntity,
            "a publication has exactly one repository entity, owning the root",
        );
    }

    for e in &p.entities {
        if e.proof.is_empty() && !matches!(e.kind, EntityKind::Repository | EntityKind::SourceGroup)
        {
            return fail(
                Code::MissingEvidence,
                format!("entity {} has no proof", clip(&e.id)),
            );
        }
    }
    for r in &p.relations {
        if r.proof.is_empty() && r.family != Family::Contains {
            return fail(
                Code::MissingEvidence,
                format!("relation {} has no proof", clip(&r.id)),
            );
        }
    }

    for r in &p.relations {
        if matches!(
            r.family,
            Family::Routes | Family::ConfiguredEndpoint | Family::StartsAfter
        ) && r.context_id.is_none()
        {
            return fail(
                Code::MissingContext,
                format!(
                    "{} relation {} has no context",
                    r.family.as_str(),
                    clip(&r.id)
                ),
            );
        }
    }

    context_rules(p, &index)?;
    containment(p, &index)?;

    for r in &p.relations {
        incompatible(&r.conditions, &r.id)?;
    }

    if p.tier == Tier::Structure {
        use Family::*;
        if let Some(r) = p.relations.iter().find(|r| {
            !matches!(
                r.family,
                Contains | Builds | Packages | Imports | References | StartsAfter | Unknown(_)
            )
        }) {
            return fail(
                Code::TierViolation,
                format!(
                    "a structure publication cannot contain {} relations",
                    r.family.as_str()
                ),
            );
        }
    }

    let mut defaults = BTreeSet::new();
    for c in p.contexts.iter().filter(|c| c.is_default) {
        if !defaults.insert((c.kind, c.parent_id.as_deref())) {
            return invalid(format!("more than one default {} context", c.kind.as_str()));
        }
    }
    Ok(())
}

fn references(p: &Publication, index: &Index) -> Result<()> {
    for e in &p.entities {
        index.adapter(&e.adapter)?;
        index.proof(&e.proof)?;
        if let Some(context) = &e.context_id {
            index.context(context)?;
        }
    }
    for r in &p.relations {
        index.entity(&r.source)?;
        index.entity(&r.target)?;
        index.adapter(&r.adapter)?;
        index.proof(&r.proof)?;
        if let Some(context) = &r.context_id {
            index.context(context)?;
        }
    }
    for c in &p.contexts {
        index.adapter(&c.adapter)?;
        if let Some(parent) = &c.parent_id {
            index.context(parent)?;
        }
        if let Some(entity) = &c.instantiated_by {
            index.entity(entity)?;
        }
    }
    for c in &p.coverage {
        index.entity(&c.entity_id)?;
        index.adapter(&c.adapter)?;
        for n in &c.notes {
            if let Some(subject) = &n.subject_id {
                let found = index.entities.contains_key(subject.as_str())
                    || index.relations.contains(subject.as_str());
                index.check(found, "subject", subject)?;
            }
            for id in &n.evidence_ids {
                index.check(index.evidence.contains(id.as_str()), "evidence", id)?;
            }
        }
    }
    for o in &p.occurrences {
        index.entity(&o.entity_id)?;
        index.context(&o.context_id)?;
        if let Some(parent) = &o.parent_entity_id {
            index.entity(parent)?;
        }
    }
    Ok(())
}

/// A relation's homed endpoints and its `context_id` name one context; a homed
/// entity occurs only in its home; an occurrence parent occurs in the same context.
fn context_rules(p: &Publication, index: &Index) -> Result<()> {
    for r in &p.relations {
        let mut contexts = BTreeSet::new();
        contexts.extend(index.home(&r.source));
        contexts.extend(index.home(&r.target));
        contexts.extend(r.context_id.as_deref());
        if contexts.len() > 1 {
            return fail(
                Code::ContextMismatch,
                format!("relation {} joins different contexts", clip(&r.id)),
            );
        }
    }
    let placed: BTreeSet<(&str, &str)> = p
        .occurrences
        .iter()
        .map(|o| (o.entity_id.as_str(), o.context_id.as_str()))
        .collect();
    for o in &p.occurrences {
        if index
            .home(&o.entity_id)
            .is_some_and(|home| home != o.context_id)
        {
            return fail(
                Code::ContextMismatch,
                format!(
                    "entity {} occurs outside its home context",
                    clip(&o.entity_id)
                ),
            );
        }
        if let Some(parent) = &o.parent_entity_id {
            if !placed.contains(&(parent.as_str(), o.context_id.as_str())) {
                return fail(
                    Code::ContextMismatch,
                    format!(
                        "occurrence parent {} is not in the same context",
                        clip(parent)
                    ),
                );
            }
        }
    }
    Ok(())
}

/// Follows `parent` links from every key; any revisit of the current walk is a cycle.
fn acyclic<'a>(parents: &BTreeMap<&'a str, &'a str>, what: &str) -> Result<()> {
    let mut done: BTreeSet<&str> = BTreeSet::new();
    for &start in parents.keys() {
        let mut walk = BTreeSet::new();
        let mut node = start;
        while !done.contains(node) {
            if !walk.insert(node) {
                return fail(
                    Code::ContainmentCycle,
                    format!("{what} form a cycle at {}", clip(node)),
                );
            }
            match parents.get(node) {
                Some(&parent) => node = parent,
                None => break,
            }
        }
        done.extend(walk);
    }
    Ok(())
}

fn containment(p: &Publication, index: &Index) -> Result<()> {
    let mut container: BTreeMap<&str, &str> = BTreeMap::new();
    for r in p.relations.iter().filter(|r| r.family == Family::Contains) {
        if r.source == r.target {
            return fail(
                Code::ContainmentCycle,
                format!("entity {} contains itself", clip(&r.source)),
            );
        }
        if container
            .insert(r.target.as_str(), r.source.as_str())
            .is_some()
        {
            return fail(
                Code::MultipleContainers,
                format!("entity {} has more than one container", clip(&r.target)),
            );
        }
    }
    // Each container's paths are decoded once; coverage is a prefix lookup, so the
    // check stays linear in the total number of owned paths.
    let mut decoded: BTreeMap<&str, Prefixes> = BTreeMap::new();
    for (&member, &owner) in &container {
        let (member, owner) = (index.entities[member], index.entities[owner]);
        let allowed = match (owner.kind, member.kind) {
            (_, EntityKind::Repository) => false,
            (EntityKind::Repository, kind) => kind == EntityKind::SourceGroup,
            (_, EntityKind::SourceGroup) => {
                let owned = decoded.entry(owner.id.as_str()).or_insert_with(|| {
                    Prefixes::new(
                        owner
                            .owned_paths
                            .iter()
                            .map(|path| decode_path(path, true).unwrap_or_default()),
                    )
                });
                member
                    .owned_paths
                    .iter()
                    .all(|group| owned.covers(&decode_path(group, false).unwrap_or_default()))
            }
            _ => true,
        };
        if !allowed {
            return fail(
                Code::OwnershipContainment,
                format!(
                    "{} {} cannot contain {} {}",
                    owner.kind.as_str(),
                    clip(&owner.id),
                    member.kind.as_str(),
                    clip(&member.id)
                ),
            );
        }
    }
    acyclic(&container, "contains relations")?;

    let mut by_context: BTreeMap<&str, BTreeMap<&str, &str>> = BTreeMap::new();
    for o in &p.occurrences {
        if let Some(parent) = &o.parent_entity_id {
            by_context
                .entry(o.context_id.as_str())
                .or_default()
                .insert(o.entity_id.as_str(), parent.as_str());
        }
    }
    for parents in by_context.values() {
        acyclic(parents, "occurrence parents")?;
    }
    let context_parents: BTreeMap<&str, &str> = p
        .contexts
        .iter()
        .filter_map(|c| c.parent_id.as_deref().map(|parent| (c.id.as_str(), parent)))
        .collect();
    acyclic(&context_parents, "context parents")
}

/// Owned paths keyed by `(length, prefix hash)`, so asking whether some owned path
/// owns a file costs one pass over the file instead of one lookup per `/`.
struct Prefixes {
    root: bool,
    paths: HashMap<(usize, u64), Vec<Vec<u8>>>,
}

impl Prefixes {
    fn step(hash: u64, byte: u8) -> u64 {
        hash.wrapping_mul(0x0000_0100_0000_01b3)
            .wrapping_add(u64::from(byte) + 1)
    }

    fn new(owned: impl Iterator<Item = Vec<u8>>) -> Self {
        let mut prefixes = Prefixes {
            root: false,
            paths: HashMap::new(),
        };
        for path in owned {
            if path.is_empty() {
                prefixes.root = true;
                continue;
            }
            let hash = path.iter().fold(0, |h, b| Self::step(h, *b));
            prefixes
                .paths
                .entry((path.len(), hash))
                .or_default()
                .push(path);
        }
        prefixes
    }

    /// The root, `file` itself, or a prefix of `file` ending before a `/`.
    fn covers(&self, file: &[u8]) -> bool {
        if self.root {
            return true;
        }
        let found = |len: usize, hash: u64| {
            self.paths
                .get(&(len, hash))
                .is_some_and(|candidates| candidates.iter().any(|p| p[..] == file[..len]))
        };
        let mut hash = 0;
        for (i, byte) in file.iter().enumerate() {
            if *byte == b'/' && found(i, hash) {
                return true;
            }
            hash = Self::step(hash, *byte);
        }
        found(file.len(), hash)
    }
}

fn incompatible(conditions: &[Condition], relation: &str) -> Result<()> {
    for (i, a) in conditions.iter().enumerate() {
        for b in &conditions[i + 1..] {
            let negation = a.kind == b.kind
                && a.subject == b.subject
                && a.value == b.value
                && a.negated != b.negated;
            let conflict = a.kind == ConditionKind::EnvironmentEquals
                && b.kind == ConditionKind::EnvironmentEquals
                && !a.negated
                && !b.negated
                && a.subject == b.subject
                && a.value != b.value;
            if negation || conflict {
                return fail(
                    Code::IncompatibleConditions,
                    format!("relation {} has contradictory conditions", clip(relation)),
                );
            }
        }
    }
    Ok(())
}

// --- stages 8–9: derived identifiers and hashes -------------------------------------

fn derived_ids(p: &Publication) -> Result<()> {
    let mismatch = |what: &str, id: &str| {
        fail(
            Code::DerivedIdMismatch,
            format!("{what} {} does not match its fields", clip(id)),
        )
    };
    for r in &p.relations {
        if canonical::relation_id(r) != r.id {
            return mismatch("relation", &r.id);
        }
    }
    for e in &p.evidence {
        if canonical::evidence_id(e) != e.id {
            return mismatch("evidence", &e.id);
        }
    }
    for c in &p.coverage {
        if canonical::coverage_id(c) != c.id {
            return mismatch("coverage", &c.id);
        }
    }
    for o in &p.occurrences {
        if canonical::occurrence_id(o) != o.id {
            return mismatch("occurrence", &o.id);
        }
    }
    Ok(())
}

fn hashes(p: &Publication) -> Result<()> {
    if canonical::semantic_revision(p) != p.semantic_revision {
        return fail(
            Code::HashMismatch,
            "semantic_revision does not match the records",
        );
    }
    if canonical::publication_id(p) != p.publication_id {
        return fail(
            Code::HashMismatch,
            "publication_id does not match the publication",
        );
    }
    Ok(())
}

/// The owner of a repository file (raw path bytes): the longest matching owned path,
/// then declared kinds over `source_group` over `repository`, then the smallest ID.
pub fn owner<'a>(p: &'a Publication, file: &[u8]) -> Option<&'a Entity> {
    let rank = |kind: EntityKind| match kind {
        EntityKind::Repository => 0,
        EntityKind::SourceGroup => 1,
        _ => 2,
    };
    let mut best: Option<(usize, u8, &Entity)> = None;
    for e in &p.entities {
        for path in &e.owned_paths {
            let Ok(raw) = decode_path(path, true) else {
                continue;
            };
            if !owns(&raw, file) {
                continue;
            }
            let candidate = (raw.len(), rank(e.kind), e);
            let better = match &best {
                None => true,
                Some((len, r, current)) => {
                    (candidate.0, candidate.1) > (*len, *r)
                        || ((candidate.0, candidate.1) == (*len, *r)
                            && e.id.as_bytes() < current.id.as_bytes())
                }
            };
            if better {
                best = Some(candidate);
            }
        }
    }
    best.map(|(_, _, e)| e)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn vectors() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("fixtures/architecture/vectors")
    }

    #[test]
    fn shared_vectors_produce_their_expected_codes() {
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(vectors().join("manifest.json")).unwrap())
                .unwrap();
        let mut failures = Vec::new();
        let items = manifest["vectors"].as_array().unwrap();
        assert!(items.len() >= 80, "vector set looks truncated");
        for item in items {
            let file = item["file"].as_str().unwrap();
            let expected = item["expect"].as_str().unwrap();
            let bytes = std::fs::read(vectors().join(file)).unwrap();
            let actual = match decode_publication(&bytes) {
                Ok(publication) => {
                    // A valid vector is already canonical: re-encoding reproduces it.
                    if encode_publication(&publication) != bytes {
                        failures.push(format!("{file}: re-encoding differs"));
                    }
                    "valid".to_string()
                }
                Err(error) => error.code.as_str().to_string(),
            };
            if actual != expected {
                failures.push(format!("{file}: expected {expected}, got {actual}"));
            }
        }
        assert!(failures.is_empty(), "{}", failures.join("\n"));
    }

    /// Differential run against Swift: `ATLAS_ARCH_DIFF_DIR=<dir>` writes
    /// `<dir>/rust-codes.txt` with one `file code` line per `*.json` document.
    #[test]
    fn differential_codes_when_requested() {
        let Some(dir) = std::env::var_os("ATLAS_ARCH_DIFF_DIR").map(PathBuf::from) else {
            return;
        };
        let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|x| x == "json"))
            .collect();
        files.sort();
        let (mut out, mut messages) = (String::new(), String::new());
        for file in files {
            let name = file.file_name().unwrap().to_string_lossy().to_string();
            let code = match decode_publication(&std::fs::read(&file).unwrap()) {
                Ok(_) => "valid".to_string(),
                Err(error) => {
                    messages.push_str(&format!("{name} {error}\n"));
                    error.code.as_str().to_string()
                }
            };
            out.push_str(&format!("{name} {code}\n"));
        }
        std::fs::write(dir.join("rust-codes.txt"), out).unwrap();
        std::fs::write(dir.join("rust-messages.txt"), messages).unwrap();
    }

    /// EN2: a version 2 document's hashes come from its tree; on every valid
    /// version 1 vector, the tree's are the typed ones.
    #[test]
    fn tree_hashes_are_the_typed_ones_on_version_1_documents() {
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(vectors().join("manifest.json")).unwrap())
                .unwrap();
        let mut checked = 0;
        for item in manifest["vectors"].as_array().unwrap() {
            if item["expect"] != "valid" {
                continue;
            }
            let bytes = std::fs::read(vectors().join(item["file"].as_str().unwrap())).unwrap();
            let typed = decode_publication(&bytes).unwrap();
            if typed.extended.is_some() {
                continue;
            }
            let mut tree = typed.clone();
            tree.extended = Some(std::sync::Arc::new(serde_json::from_slice(&bytes).unwrap()));
            assert_eq!(
                canonical::publication_id(&tree),
                typed.publication_id,
                "{item}"
            );
            assert_eq!(
                canonical::semantic_revision(&tree),
                typed.semantic_revision,
                "{item}"
            );
            assert_eq!(encode_publication(&tree), bytes, "{item}");
            checked += 1;
        }
        assert!(checked >= 5, "{checked}");
    }

    /// EN2: what a version 2 document's tree is checked against: unknown
    /// fields count in its hashes, and unknown values are kept as written.
    #[test]
    fn a_version_2_document_keeps_what_this_reader_doesn_t_know() {
        let bytes = std::fs::read(vectors().join("valid-v2-extended.json")).unwrap();
        let publication = decode_publication(&bytes).unwrap();
        assert_eq!(encode_publication(&publication), bytes);
        assert!(publication
            .entities
            .iter()
            .any(|e| e.kind == EntityKind::Unknown("workflow")));
        assert!(publication
            .relations
            .iter()
            .any(|r| r.family.as_str() == "awaits_health"));
        // An unknown field's value is in both hashes.
        let mut tree: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let workflow = tree["entities"]
            .as_array()
            .unwrap()
            .iter()
            .position(|e| e["kind"] == "workflow")
            .unwrap();
        tree["entities"][workflow]["future_score"] = serde_json::json!(8);
        let mut changed = publication.clone();
        changed.extended = Some(std::sync::Arc::new(tree));
        assert_ne!(
            canonical::publication_id(&changed),
            publication.publication_id
        );
        assert_ne!(
            canonical::semantic_revision(&changed),
            publication.semantic_revision
        );
    }

    #[test]
    fn decoding_is_independent_of_whitespace_and_key_order() {
        let bytes = std::fs::read(vectors().join("valid-base.json")).unwrap();
        let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let pretty = serde_json::to_vec_pretty(&value).unwrap();
        let publication = decode_publication(&pretty).unwrap();
        assert_eq!(encode_publication(&publication), bytes);
    }

    #[test]
    fn envelope_fields_do_not_change_identity() {
        let base =
            decode_publication(&std::fs::read(vectors().join("valid-base.json")).unwrap()).unwrap();
        let other = decode_publication(
            &std::fs::read(vectors().join("valid-other-envelope.json")).unwrap(),
        )
        .unwrap();
        assert_ne!(
            (&base.project_id, base.generation, &base.input_fingerprint),
            (
                &other.project_id,
                other.generation,
                &other.input_fingerprint
            )
        );
        assert_eq!(
            (&base.semantic_revision, &base.publication_id),
            (&other.semantic_revision, &other.publication_id)
        );
        // The project UUID appears only in the envelope, never in records.
        let records = canonical::publication(&base).bytes();
        let text = String::from_utf8(records).unwrap();
        assert_eq!(text.matches(base.project_id.as_str()).count(), 1);
    }

    #[test]
    fn containment_coverage_is_linear_in_owned_paths() {
        // 390 source groups of 256 paths under a container with 256 paths: the
        // quadratic version took minutes in debug builds.
        let entity = |id: String, kind, owned_paths: Vec<String>| Entity {
            id,
            kind,
            name: "x".into(),
            adapter: "structure".into(),
            owned_paths,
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
        let mut owner_paths: Vec<String> = (0..255)
            .map(|i| encode_path(format!("long/{i:03}/{}", "z".repeat(600)).as_bytes()))
            .collect();
        owner_paths.push(encode_path(b"b"));
        let mut entities = vec![entity(
            "structure:owner".into(),
            EntityKind::Component,
            owner_paths,
        )];
        let mut relations = Vec::new();
        for g in 0..390 {
            let id = format!("structure:g{g}");
            let paths = (0..256)
                .map(|i| encode_path(format!("b/{g}/{i}").as_bytes()))
                .collect();
            entities.push(entity(id.clone(), EntityKind::SourceGroup, paths));
            relations.push(Relation {
                id: format!("relation:{g}"),
                family: Family::Contains,
                source: "structure:owner".into(),
                target: id,
                adapter: "structure".into(),
                proof: Vec::new(),
                evidence_count: 0,
                context_id: None,
                label: None,
                protocol: None,
                conditions: Vec::new(),
            });
        }
        let publication = Publication {
            extended: None,
            schema: SCHEMA.into(),
            schema_version: 1,
            project_id: String::new(),
            generation: 0,
            tier: Tier::Structure,
            profile: Versioned {
                id: "default".into(),
                version: 1,
            },
            input_fingerprint: String::new(),
            semantic_revision: String::new(),
            publication_id: String::new(),
            adapters: Vec::new(),
            entities,
            relations,
            evidence: Vec::new(),
            contexts: Vec::new(),
            coverage: Vec::new(),
            occurrences: Vec::new(),
        };
        let started = std::time::Instant::now();
        containment(&publication, &Index::new(&publication)).unwrap();
        // Deep paths: about 2,000 components each, matched by one hash pass.
        let deep = Prefixes::new(std::iter::once(b"b".to_vec()));
        let file = format!("b{}", "/x".repeat(2_000));
        for _ in 0..2_000 {
            assert!(deep.covers(file.as_bytes()));
        }
        assert!(!deep.covers(b"bb/x") && Prefixes::new(std::iter::once(Vec::new())).covers(b"z"));
        assert!(
            started.elapsed() < std::time::Duration::from_secs(5),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn struct_spelled_as_an_array_is_rejected() {
        let bytes = std::fs::read(vectors().join("valid-base.json")).unwrap();
        let text = String::from_utf8(bytes).unwrap().replacen(
            r#""profile":{"id":"default","version":1}"#,
            r#""profile":["default",1]"#,
            1,
        );
        assert_eq!(
            decode_publication(text.as_bytes()).unwrap_err().code,
            Code::InvalidValue
        );
    }

    #[test]
    fn ownership_prefers_longest_path_then_declared_kinds_then_id() {
        let bytes = std::fs::read(vectors().join("valid-base.json")).unwrap();
        let publication = decode_publication(&bytes).unwrap();
        let owner_name = |file: &[u8]| owner(&publication, file).map(|e| e.name.clone());
        assert_eq!(
            owner_name(b"README.md").as_deref(),
            Some("full-stack-fastapi-template")
        );
        assert_eq!(
            owner_name(b"backend/pyproject.toml").as_deref(),
            Some("backend")
        );
        assert_eq!(
            owner_name(b"backend/app/models.py").as_deref(),
            Some("backend")
        );
        assert_eq!(
            owner_name(b"backend/app/main.py").as_deref(),
            Some("app.main:app")
        );
        assert_eq!(
            owner(&publication, b"backend/app/models.py").unwrap().kind,
            EntityKind::Application
        );
    }

    #[test]
    fn sanitized_and_redacted_text_always_validates() {
        for raw in [
            &b"\xff\xfe"[..],
            b" \t ",
            b"a\x1bb",
            "x\u{2028}y\u{202e}".as_bytes(),
            b"postgresql://u:p@db/x?token=abc",
        ] {
            let text = redact(&sanitize_text(raw, 256));
            check_text(&text, 1, 256, "t")
                .unwrap_or_else(|error| panic!("{raw:?} -> {text:?}: {error}"));
        }
    }
}
