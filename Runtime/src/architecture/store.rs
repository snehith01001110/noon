//! Read side of the publication store (SM05): headers, record pages and focus
//! children over immutable, already validated publications. Everything here is a
//! pure function of a publication, so replies are deterministic. Cursors are opaque
//! but bound to the publication and collection they were issued for.

use super::canonical::{self, Canon};
use super::model::*;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

/// Canonical bytes of one page of records.
pub const PAGE_BYTES: usize = 768 * 1024;
/// Budget for a whole `children` reply's records, keeping it under 1 MiB.
pub const CHILDREN_BYTES: usize = 896 * 1024;

/// Method failures, each with a stable wire code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MethodError {
    NoPublication,
    StalePublication,
    InvalidCursor,
    UnknownEntity,
    UnknownRelation,
    UnknownContext,
    InvalidValue(String),
}

impl MethodError {
    pub fn code(&self) -> &'static str {
        match self {
            MethodError::NoPublication => "no_publication",
            MethodError::StalePublication => "stale_publication",
            MethodError::InvalidCursor => "invalid_cursor",
            MethodError::UnknownEntity => "unknown_entity",
            MethodError::UnknownRelation => "unknown_relation",
            MethodError::UnknownContext => "unknown_context",
            MethodError::InvalidValue(_) => "invalid_value",
        }
    }
}

impl fmt::Display for MethodError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let message = match self {
            MethodError::NoPublication => {
                "No architecture publication exists yet; refresh the project."
            }
            MethodError::StalePublication => {
                "That architecture publication is no longer retained; read again."
            }
            MethodError::InvalidCursor => {
                "The cursor does not belong to this publication or collection."
            }
            MethodError::UnknownEntity => "The publication has no such entity.",
            MethodError::UnknownRelation => "The publication has no such relation.",
            MethodError::UnknownContext => "The publication has no such context.",
            MethodError::InvalidValue(message) => message,
        };
        f.write_str(message)
    }
}

impl std::error::Error for MethodError {}

/// The publication without its record arrays. EN2 review: a version 2
/// publication's is its tree's (fields this runtime doesn't know kept), with
/// the envelope as `p` has it.
pub fn header(p: &Publication) -> Value {
    if let Some(tree) = &p.extended {
        let mut header = tree.as_ref().clone();
        if let Value::Object(map) = &mut header {
            for collection in COLLECTIONS {
                map.remove(collection);
            }
            map.insert("project_id".into(), json!(p.project_id));
            map.insert("generation".into(), json!(p.generation));
            map.insert("input_fingerprint".into(), json!(p.input_fingerprint));
            map.insert("publication_id".into(), json!(p.publication_id));
        }
        return header;
    }
    let Canon::Object(fields) = canonical::publication(p) else {
        unreachable!("a publication is an object")
    };
    let kept: Vec<_> = fields
        .into_iter()
        .filter(|(key, _)| !COLLECTIONS.contains(key))
        .collect();
    serde_json::from_slice(&Canon::Object(kept).bytes()).expect("canonical bytes are JSON")
}

const COLLECTIONS: [&str; 6] = [
    "entities",
    "relations",
    "evidence",
    "contexts",
    "coverage",
    "occurrences",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Collection {
    Entities,
    Relations,
    Evidence,
    Contexts,
    Coverage,
    Occurrences,
}

impl Collection {
    pub fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "entities" => Self::Entities,
            "relations" => Self::Relations,
            "evidence" => Self::Evidence,
            "contexts" => Self::Contexts,
            "coverage" => Self::Coverage,
            "occurrences" => Self::Occurrences,
            _ => return None,
        })
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Entities => "entities",
            Self::Relations => "relations",
            Self::Evidence => "evidence",
            Self::Contexts => "contexts",
            Self::Coverage => "coverage",
            Self::Occurrences => "occurrences",
        }
    }

    fn len(self, p: &Publication) -> usize {
        match self {
            Self::Entities => p.entities.len(),
            Self::Relations => p.relations.len(),
            Self::Evidence => p.evidence.len(),
            Self::Contexts => p.contexts.len(),
            Self::Coverage => p.coverage.len(),
            Self::Occurrences => p.occurrences.len(),
        }
    }

    fn record(self, p: &Publication, index: usize) -> Vec<u8> {
        // EN2 review: a version 2 publication's record is its tree's element
        // (the walk keeps array order, so indexes are the typed ones).
        if let Some(element) = p
            .extended
            .as_ref()
            .and_then(|tree| tree.get(self.as_str()))
            .and_then(|items| items.get(index))
        {
            return canonical::tree_value_bytes(element);
        }
        match self {
            Self::Entities => canonical::entity(&p.entities[index], true),
            Self::Relations => canonical::relation(&p.relations[index], true),
            Self::Evidence => canonical::evidence(&p.evidence[index]),
            Self::Contexts => canonical::context(&p.contexts[index]),
            Self::Coverage => canonical::coverage(&p.coverage[index], true),
            Self::Occurrences => canonical::occurrence(&p.occurrences[index]),
        }
        .bytes()
    }
}

/// `<publication_id>|<scope>|<offset>`, base64url-encoded.
fn cursor(publication_id: &str, scope: &str, offset: usize) -> String {
    URL_SAFE_NO_PAD.encode(format!("{publication_id}|{scope}|{offset}"))
}

fn offset(
    cursor: Option<&str>,
    publication_id: &str,
    scope: &str,
    len: usize,
) -> Result<usize, MethodError> {
    let Some(cursor) = cursor else { return Ok(0) };
    let bytes = URL_SAFE_NO_PAD
        .decode(cursor)
        .map_err(|_| MethodError::InvalidCursor)?;
    let text = String::from_utf8(bytes).map_err(|_| MethodError::InvalidCursor)?;
    let mut parts = text.splitn(3, '|');
    let (Some(id), Some(issued_scope), Some(offset)) = (parts.next(), parts.next(), parts.next())
    else {
        return Err(MethodError::InvalidCursor);
    };
    let offset: usize = offset.parse().map_err(|_| MethodError::InvalidCursor)?;
    if id != publication_id || issued_scope != scope || offset == 0 || offset >= len {
        return Err(MethodError::InvalidCursor);
    }
    Ok(offset)
}

/// One page of canonical records, at most [`PAGE_BYTES`] and never empty.
pub fn records(
    p: &Publication,
    collection: Collection,
    cursor_text: Option<&str>,
) -> Result<Value, MethodError> {
    let len = collection.len(p);
    let start = offset(cursor_text, &p.publication_id, collection.as_str(), len)?;
    let mut page = Vec::new();
    let mut used = 0;
    let mut index = start;
    while index < len {
        // Each record plus its separator in the array.
        let bytes = collection.record(p, index);
        if !page.is_empty() && used + bytes.len() + 1 > PAGE_BYTES {
            break;
        }
        used += bytes.len() + 1;
        page.push(serde_json::from_slice::<Value>(&bytes).expect("canonical bytes are JSON"));
        index += 1;
    }
    let mut reply = json!({"records": page});
    if index < len {
        reply["next_cursor"] = json!(cursor(&p.publication_id, collection.as_str(), index));
    }
    Ok(reply)
}

/// The scene context: the given one, or the entity's home context, or none (the
/// whole repository).
fn scene_context<'a>(
    p: &'a Publication,
    entity: &'a Entity,
    context_id: Option<&'a str>,
) -> Result<Option<&'a str>, MethodError> {
    match context_id {
        Some(id) if p.contexts.iter().any(|c| c.id == id) => Ok(Some(id)),
        Some(_) => Err(MethodError::UnknownContext),
        None => Ok(entity.context_id.as_deref()),
    }
}

/// The entities whose scene parent is `entity_id` (PROTOCOL "Context scope"), every
/// relation touching them, and the far ends of those relations, paged by child ID.
pub fn children(
    p: &Publication,
    entity_id: &str,
    context_id: Option<&str>,
    cursor_text: Option<&str>,
    limit: usize,
) -> Result<Value, MethodError> {
    if !(1..=500).contains(&limit) {
        return Err(MethodError::InvalidValue("limit must be 1-500".into()));
    }
    let entities: BTreeMap<&str, &Entity> = p.entities.iter().map(|e| (e.id.as_str(), e)).collect();
    let entity = entities.get(entity_id).ok_or(MethodError::UnknownEntity)?;
    let scene = scene_context(p, entity, context_id)?;

    let mut occurrences: BTreeMap<&str, Vec<&Occurrence>> = BTreeMap::new();
    for o in &p.occurrences {
        occurrences.entry(o.entity_id.as_str()).or_default().push(o);
    }
    // In scope: entities with an occurrence in the scene context; otherwise
    // unhomed entities, or entities homed in the scene context. With no scene
    // context, the whole repository (PROTOCOL "Context scope").
    let in_scope = |id: &str| {
        scene.is_none()
            || match occurrences.get(id) {
                None => entities[id]
                    .context_id
                    .as_deref()
                    .is_none_or(|home| scene == Some(home)),
                Some(list) => scene.is_some_and(|scene| list.iter().any(|o| o.context_id == scene)),
            }
    };
    let container: BTreeMap<&str, &str> = p
        .relations
        .iter()
        .filter(|r| r.family == Family::Contains)
        .map(|r| (r.target.as_str(), r.source.as_str()))
        .collect();
    let scene_parent = |id: &str| -> Option<&str> {
        if let Some(parent) = container.get(id) {
            return Some(parent);
        }
        let scene = scene?;
        occurrences
            .get(id)?
            .iter()
            .find(|o| o.context_id == scene)?
            .parent_entity_id
            .as_deref()
    };
    let all: Vec<&str> = entities
        .keys()
        .copied()
        .filter(|id| in_scope(id) && scene_parent(id) == Some(entity_id))
        .collect();
    let mut touching: BTreeMap<&str, Vec<usize>> = BTreeMap::new();
    for (index, r) in p.relations.iter().enumerate() {
        touching.entry(r.source.as_str()).or_default().push(index);
        if r.target != r.source {
            touching.entry(r.target.as_str()).or_default().push(index);
        }
    }

    // One budget for the whole reply: page children, every relation touching them,
    // and the far-end entities, each charged with its array separator. A page ends
    // before a child whose relations do not fit, so returned children carry all of
    // their relations; only a single child too large on its own is truncated.
    let scope = format!("children:{entity_id}:{}", scene.unwrap_or(""));
    let start = offset(cursor_text, &p.publication_id, &scope, all.len())?;
    let entity_bytes = |id: &str| canonical::entity(entities[id], true).bytes().len() + 1;
    let mut page: Vec<&str> = Vec::new();
    let mut members: BTreeSet<&str> = BTreeSet::new();
    let mut included: BTreeSet<usize> = BTreeSet::new();
    let mut boundary: BTreeSet<&str> = BTreeSet::new();
    let mut used = 0usize;
    let mut truncated = false;
    for id in &all[start..] {
        if page.len() == limit {
            break;
        }
        // The cost of adding this child, given what the page already holds.
        let mut cost = entity_bytes(id);
        let mut refund = 0;
        if boundary.contains(id) {
            refund = entity_bytes(id);
        }
        let mut new_relations = Vec::new();
        let mut new_boundary: BTreeSet<&str> = BTreeSet::new();
        for &index in touching.get(id).map(Vec::as_slice).unwrap_or_default() {
            if included.contains(&index) {
                continue;
            }
            let r = &p.relations[index];
            let relation_cost = canonical::relation(r, true).bytes().len() + 1;
            let mut ends_cost = 0;
            for end in [r.source.as_str(), r.target.as_str()] {
                if end != *id
                    && !members.contains(end)
                    && !boundary.contains(end)
                    && !new_boundary.contains(end)
                {
                    ends_cost += entity_bytes(end);
                }
            }
            if page.is_empty() && used + cost + relation_cost + ends_cost > CHILDREN_BYTES {
                // A lone child whose relations exceed the reply: keep what fits.
                truncated = true;
                break;
            }
            cost += relation_cost + ends_cost;
            new_relations.push(index);
            for end in [r.source.as_str(), r.target.as_str()] {
                if end != *id && !members.contains(end) && !boundary.contains(end) {
                    new_boundary.insert(end);
                }
            }
        }
        if !page.is_empty() && used + cost - refund > CHILDREN_BYTES {
            break;
        }
        used = used + cost - refund;
        page.push(id);
        members.insert(id);
        boundary.remove(id);
        included.extend(new_relations);
        boundary.extend(new_boundary);
        if truncated {
            break;
        }
    }
    let encode = |id: &&str| {
        serde_json::from_slice::<Value>(&canonical::entity(entities[id], true).bytes())
            .expect("canonical bytes are JSON")
    };
    let relations: Vec<Value> = included
        .iter()
        .map(|&index| {
            serde_json::from_slice::<Value>(&canonical::relation(&p.relations[index], true).bytes())
                .expect("canonical bytes are JSON")
        })
        .collect();
    let mut reply = json!({
        "entities": page.iter().map(encode).collect::<Vec<_>>(),
        "relations": relations,
        "boundary": boundary.iter().map(encode).collect::<Vec<_>>(),
    });
    if truncated {
        reply["relations_truncated"] = json!(true);
    }
    let next = start + page.len();
    if next < all.len() {
        reply["next_cursor"] = json!(cursor(&p.publication_id, &scope, next));
    }
    Ok(reply)
}

/// Evidence with its claim, in proof order, and the next cursor.
pub type ProofPage<'a> = (Vec<(&'a Evidence, Option<&'a str>)>, Option<String>);

/// The proof steps of a relation or entity, in proof order, paged.
pub fn proof_page<'a>(
    p: &'a Publication,
    relation_id: Option<&str>,
    entity_id: Option<&str>,
    cursor_text: Option<&str>,
    limit: usize,
) -> Result<ProofPage<'a>, MethodError> {
    // 30 items of at most a 4 KiB excerpt (up to 6× when escaped) stay under 1 MiB.
    if !(1..=30).contains(&limit) {
        return Err(MethodError::InvalidValue("limit must be 1-30".into()));
    }
    let (proof, scope) = match (relation_id, entity_id) {
        (Some(id), None) => (
            &p.relations
                .iter()
                .find(|r| r.id == id)
                .ok_or(MethodError::UnknownRelation)?
                .proof,
            format!("evidence:{id}"),
        ),
        (None, Some(id)) => (
            &p.entities
                .iter()
                .find(|e| e.id == id)
                .ok_or(MethodError::UnknownEntity)?
                .proof,
            format!("evidence:{id}"),
        ),
        _ => {
            return Err(MethodError::InvalidValue(
                "give exactly one of relation_id and entity_id".into(),
            ))
        }
    };
    let start = offset(cursor_text, &p.publication_id, &scope, proof.len())?;
    let evidence: BTreeMap<&str, &Evidence> =
        p.evidence.iter().map(|e| (e.id.as_str(), e)).collect();
    let page: Vec<_> = proof[start..]
        .iter()
        .take(limit)
        .map(|step| (evidence[step.evidence_id.as_str()], step.claim.as_deref()))
        .collect();
    let next = start + page.len();
    Ok((
        page,
        (next < proof.len()).then(|| cursor(&p.publication_id, &scope, next)),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::validate::decode_publication;
    use std::path::PathBuf;

    fn base() -> Publication {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures/architecture/vectors/valid-base.json");
        decode_publication(&std::fs::read(path).unwrap()).unwrap()
    }

    fn all_pages(p: &Publication, collection: Collection) -> (Vec<Value>, usize) {
        let (mut out, mut pages, mut cursor) = (Vec::new(), 0, None::<String>);
        loop {
            let page = records(p, collection, cursor.as_deref()).unwrap();
            pages += 1;
            out.extend(page["records"].as_array().unwrap().iter().cloned());
            match page.get("next_cursor").and_then(Value::as_str) {
                Some(next) => cursor = Some(next.to_owned()),
                None => return (out, pages),
            }
        }
    }

    #[test]
    fn record_pages_reassemble_each_collection_and_cursors_are_bound() {
        let p = base();
        let header = header(&p);
        assert_eq!(header["publication_id"], json!(p.publication_id));
        assert!(header.get("entities").is_none() && header.get("evidence").is_none());
        let (entities, pages) = all_pages(&p, Collection::Entities);
        assert_eq!(pages, 1);
        let expected: Vec<Value> = p
            .entities
            .iter()
            .map(|e| serde_json::from_slice(&canonical::entity(e, true).bytes()).unwrap())
            .collect();
        assert_eq!(entities, expected);

        // Enough evidence for several pages.
        let mut big = p.clone();
        let template = big.evidence[0].clone();
        for i in 0..6000 {
            let mut e = template.clone();
            e.start = 10_000 + i * 10;
            e.end = e.start + 5;
            e.id = canonical::evidence_id(&e);
            big.evidence.push(e);
        }
        big.evidence.sort_by(|a, b| a.id.cmp(&b.id));
        let (evidence, pages) = all_pages(&big, Collection::Evidence);
        assert!(pages > 1, "{pages}");
        assert_eq!(evidence.len(), big.evidence.len());
        let first = records(&big, Collection::Evidence, None).unwrap();
        assert!(serde_json::to_vec(&first["records"]).unwrap().len() <= PAGE_BYTES + 2);

        let cursor = first["next_cursor"].as_str().unwrap().to_owned();
        assert_eq!(
            records(&big, Collection::Entities, Some(&cursor)).unwrap_err(),
            MethodError::InvalidCursor
        );
        assert_eq!(
            records(&p, Collection::Evidence, Some(&cursor)).unwrap_err(),
            MethodError::InvalidCursor
        );
        assert_eq!(
            records(&big, Collection::Evidence, Some("garbage")).unwrap_err(),
            MethodError::InvalidCursor
        );
    }

    fn ids(reply: &Value, key: &str) -> Vec<String> {
        reply[key]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["id"].as_str().unwrap().to_owned())
            .collect()
    }

    #[test]
    fn children_follow_the_scene_parent() {
        let p = base();
        let backend = "compose:c2VydmljZTpiYWNrZW5k";
        let reply = children(&p, backend, None, None, 500).unwrap();
        // The ingress is placed by its occurrence parent; the app component by `contains`.
        assert_eq!(
            ids(&reply, "entities"),
            [
                "compose:aW5ncmVzczpiYWNrZW5kOjgwMDA",
                "fastapi:YXBwLm1haW4uYXBw"
            ]
        );
        assert!(ids(&reply, "boundary").contains(&backend.to_owned()));
        assert!(!ids(&reply, "relations").is_empty());
        // In another context the occurrence parent does not apply.
        let deploy = children(
            &p,
            backend,
            Some("compose:Y29tcG9zZS5kZXBsb3kueW1s"),
            None,
            500,
        )
        .unwrap();
        assert_eq!(ids(&deploy, "entities"), ["fastapi:YXBwLm1haW4uYXBw"]);
        let repository = children(&p, "structure:cmVwb3NpdG9yeQ", None, None, 500).unwrap();
        assert_eq!(ids(&repository, "entities"), ["structure:ZGlyOmJhY2tlbmQ"]);
        let paged = children(&p, backend, None, None, 1).unwrap();
        let next = paged["next_cursor"].as_str().unwrap();
        assert_eq!(
            ids(
                &children(&p, backend, None, Some(next), 1).unwrap(),
                "entities"
            ),
            ["fastapi:YXBwLm1haW4uYXBw"]
        );
        assert_eq!(
            children(&p, "compose:bm9uZQ", None, None, 10).unwrap_err(),
            MethodError::UnknownEntity
        );
        assert_eq!(
            children(&p, backend, Some("compose:bm9uZQ"), None, 10).unwrap_err(),
            MethodError::UnknownContext
        );
        assert!(matches!(
            children(&p, backend, None, None, 0),
            Err(MethodError::InvalidValue(_))
        ));
    }

    #[test]
    fn children_replies_stay_within_budget_with_large_boundary_entities() {
        let mut p = base();
        let backend = "compose:c2VydmljZTpiYWNrZW5k".to_owned();
        let app = "fastapi:YXBwLm1haW4uYXBw".to_owned();
        let template = p.entities.iter().find(|e| e.id == app).unwrap().clone();
        let evidence = template.proof[0].evidence_id.clone();
        // 1,500 far ends of about 4 KiB each, all related to one child of `backend`.
        for i in 0..1500 {
            let mut far = template.clone();
            far.id = format!("fastapi:far{i:04}");
            far.owned_paths = (0..64)
                .map(|j| {
                    crate::architecture::text::encode_path(
                        format!("far/{i}/{j:03}/padding").as_bytes(),
                    )
                })
                .collect();
            p.entities.push(far);
            let mut r = p
                .relations
                .iter()
                .find(|r| r.family == Family::Registers)
                .unwrap()
                .clone();
            r.source = app.clone();
            r.target = format!("fastapi:far{i:04}");
            r.proof = vec![ProofStep {
                evidence_id: evidence.clone(),
                claim: None,
            }];
            r.id = canonical::relation_id(&r);
            p.relations.push(r);
        }
        // The page stops before the large child; the child then comes alone, with
        // as many of its relations as fit, and says so.
        let first = children(&p, &backend, None, None, 500).unwrap();
        assert_eq!(
            ids(&first, "entities"),
            ["compose:aW5ncmVzczpiYWNrZW5kOjgwMDA"]
        );
        assert!(first.get("relations_truncated").is_none());
        let next = first["next_cursor"].as_str().unwrap();
        let second = children(&p, &backend, None, Some(next), 500).unwrap();
        assert_eq!(ids(&second, "entities"), [app.as_str()]);
        assert_eq!(second["relations_truncated"], json!(true));
        for reply in [&first, &second] {
            let size = serde_json::to_vec(reply).unwrap().len();
            assert!(size <= 1024 * 1024, "{size}");
        }
    }

    #[test]
    fn homed_entities_without_occurrences_stay_in_their_home_scene() {
        let mut p = base();
        let backend = "compose:c2VydmljZTpiYWNrZW5k";
        let mut extra = p.entities.iter().find(|e| e.id == backend).unwrap().clone();
        extra.id = "compose:aG9tZWQ".into();
        extra.name = "homed".into();
        p.entities.push(extra);
        let mut contains = p
            .relations
            .iter()
            .find(|r| r.family == Family::Contains && r.source == backend)
            .unwrap()
            .clone();
        contains.target = "compose:aG9tZWQ".into();
        p.relations.push(contains);
        let home = children(&p, backend, None, None, 50).unwrap();
        assert!(ids(&home, "entities").contains(&"compose:aG9tZWQ".to_owned()));
        let deploy = children(
            &p,
            backend,
            Some("compose:Y29tcG9zZS5kZXBsb3kueW1s"),
            None,
            50,
        )
        .unwrap();
        assert!(!ids(&deploy, "entities").contains(&"compose:aG9tZWQ".to_owned()));
    }

    #[test]
    fn no_scene_context_is_the_whole_repository() {
        let mut p = base();
        let repository = "structure:cmVwb3NpdG9yeQ";
        let group = "structure:ZGlyOmJhY2tlbmQ";
        // A contained child that occurs in some context is still a child when no
        // context resolves (the repository is unhomed).
        p.occurrences.push(Occurrence {
            id: "occurrence:test".into(),
            entity_id: group.into(),
            context_id: "compose:ZGVmYXVsdA".into(),
            parent_entity_id: None,
        });
        let whole = children(&p, repository, None, None, 50).unwrap();
        assert!(ids(&whole, "entities").contains(&group.to_owned()));
    }

    #[test]
    fn proof_pages_keep_proof_order() {
        let p = base();
        let app = "fastapi:YXBwLm1haW4uYXBw";
        let (first, next) = proof_page(&p, None, Some(app), None, 1).unwrap();
        assert_eq!(first.len(), 1);
        let (second, last) = proof_page(&p, None, Some(app), next.as_deref(), 1).unwrap();
        assert_eq!((second.len(), last), (1, None));
        assert_eq!(second[0].1, Some("module file"));
        assert_eq!(
            proof_page(&p, Some("relation:x"), None, None, 5).unwrap_err(),
            MethodError::UnknownRelation
        );
        assert!(matches!(
            proof_page(&p, None, None, None, 5),
            Err(MethodError::InvalidValue(_))
        ));
    }

    /// EN2 review: a version 2 publication is served as its tree: its header
    /// and record pages, put back together, are the document.
    #[test]
    fn a_version_2_publication_is_served_as_its_tree() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures/architecture/vectors/valid-v2-extended.json");
        let bytes = std::fs::read(path).unwrap();
        let p = crate::architecture::validate::decode_publication(&bytes).unwrap();
        let mut document = header(&p);
        assert!(document.get("future_collection").is_some(), "{document}");
        for collection in COLLECTIONS {
            let collection = Collection::parse(collection).unwrap();
            let mut all = Vec::new();
            let mut cursor: Option<String> = None;
            loop {
                let page = records(&p, collection, cursor.as_deref()).unwrap();
                all.extend(page["records"].as_array().unwrap().iter().cloned());
                match page.get("next_cursor").and_then(Value::as_str) {
                    Some(next) => cursor = Some(next.to_owned()),
                    None => break,
                }
            }
            document[collection.as_str()] = Value::Array(all);
        }
        assert_eq!(canonical::tree_value_bytes(&document), bytes);
    }
}
