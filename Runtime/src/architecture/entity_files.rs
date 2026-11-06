//! `project.architecture.files` (WB0): the files an entity of a retained
//! publication stands for, paged, from a fresh listing of the project's
//! checkout under the inventory's rules. Read-only, on the inspection lane.
//!
//! A file is listed for an entity when the entity is on the `contains` chain of
//! the file's owner ([`Ownership`]). For the structure tier's records (source
//! groups, the repository, packages and targets) ownership is computed over
//! exactly those records, as `count_files` did, so a source group lists as many
//! files as its `file_count` while the checkout is unchanged. For records only
//! the full tier adds (services, apps, routes) it is computed over every record
//! of the publication, the rule the map attributes files by.

use super::inventory;
use super::model::{Entity, Publication};
use super::store::MethodError;
use super::structure::{analyzable, Ownership};
use crate::repository_identity::Repository;
use anyhow::{bail, Result};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine,
};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::os::unix::fs::OpenOptionsExt;
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The most files one page holds, and the default.
pub const LIMIT: usize = 200;
/// Paths listed before the method refuses: the analysis's own ceiling.
const MAX_FILES: usize = 250_000;
const SECONDS: u64 = 10;
/// A reply's variable part as JSON (the app refuses lines over 8 MiB).
const REPLY_BUDGET: usize = 6 * 1024 * 1024;
/// Fixed fields of one file entry beyond its id and path, as JSON.
const ENTRY_OVERHEAD: usize = 96;
const CURSOR_TAG: &[u8] = b"files|";

/// A validated request, ready for the inspection job.
pub struct Query {
    publication: Arc<Publication>,
    entity: usize,
    after: Option<Vec<u8>>,
    limit: usize,
}

fn cursor_prefix(publication_id: &str, entity_id: &str) -> Vec<u8> {
    let mut prefix = CURSOR_TAG.to_vec();
    prefix.extend_from_slice(publication_id.as_bytes());
    prefix.push(b'|');
    prefix.extend_from_slice(entity_id.as_bytes());
    prefix.push(b'|');
    prefix
}

/// `files|<publication_id>|<entity_id>|<last raw path>`, base64url without
/// padding: bound to the publication and the entity it was issued for.
fn cursor(publication_id: &str, entity_id: &str, last: &[u8]) -> String {
    let mut bytes = cursor_prefix(publication_id, entity_id);
    bytes.extend_from_slice(last);
    URL_SAFE_NO_PAD.encode(bytes)
}

fn decode_cursor(
    text: &str,
    publication_id: &str,
    entity_id: &str,
) -> Result<Vec<u8>, MethodError> {
    let bytes = URL_SAFE_NO_PAD
        .decode(text)
        .map_err(|_| MethodError::InvalidCursor)?;
    let last = bytes
        .strip_prefix(cursor_prefix(publication_id, entity_id).as_slice())
        .ok_or(MethodError::InvalidCursor)?;
    if last.is_empty() || last.contains(&0) {
        return Err(MethodError::InvalidCursor);
    }
    Ok(last.to_vec())
}

impl Query {
    pub fn new(
        publication: Arc<Publication>,
        entity_id: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<Self, MethodError> {
        if limit == 0 || limit > LIMIT {
            return Err(MethodError::InvalidValue(format!(
                "limit must be 1-{LIMIT}"
            )));
        }
        let entity = publication
            .entities
            .iter()
            .position(|e| e.id == entity_id)
            .ok_or(MethodError::UnknownEntity)?;
        let after = cursor
            .map(|text| decode_cursor(text, &publication.publication_id, entity_id))
            .transpose()?;
        Ok(Self {
            publication,
            entity,
            after,
            limit,
        })
    }
}

/// Whether the structure tier publishes this record (see the module comment).
fn structure_tier(entity: &Entity) -> bool {
    entity.adapter == super::structure::ADAPTER
        || super::worker::DECLARATION_ADAPTERS.contains(&entity.adapter.as_str())
}

/// Decides, file by file, whether `entity` (an index into `p.entities`) is on
/// the owner's chain; chains are walked once per owner.
pub struct Members {
    ownership: Ownership,
    /// `p.entities` index of each entity the ownership was built over.
    indices: Vec<usize>,
    entity: usize,
    owners: HashMap<usize, bool>,
}

impl Members {
    pub fn new(p: &Publication, entity: usize) -> Self {
        let narrow = structure_tier(&p.entities[entity]);
        let indices: Vec<usize> = (0..p.entities.len())
            .filter(|&i| !narrow || structure_tier(&p.entities[i]))
            .collect();
        let entities: Vec<&Entity> = indices.iter().map(|&i| &p.entities[i]).collect();
        let relations = p.relations.iter().filter(|r| {
            !narrow
                || r.adapter == super::structure::ADAPTER
                || super::worker::DECLARATION_ADAPTERS.contains(&r.adapter.as_str())
        });
        let ownership = Ownership::new(&entities, relations);
        let entity = indices
            .iter()
            .position(|&i| i == entity)
            .expect("the entity is in its own set");
        Self {
            ownership,
            indices,
            entity,
            owners: HashMap::new(),
        }
    }

    pub fn contains(&mut self, file: &[u8]) -> bool {
        let Some(owner) = self.ownership.owner_of(file) else {
            return false;
        };
        let (ownership, entity) = (&self.ownership, self.entity);
        *self
            .owners
            .entry(owner)
            .or_insert_with(|| ownership.chain(owner).contains(&entity))
    }

    /// The publication index of the entity this decides for.
    pub fn entity(&self) -> usize {
        self.indices[self.entity]
    }
}

/// One page of the entity's files, in raw byte order after the cursor's path.
pub fn page(identity: &Repository, query: Query) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_secs(SECONDS);
    identity.validate_until(deadline)?;
    let git = inventory::reader(identity.root(), identity.common(), deadline)?;
    let paths = inventory::listed_paths(&git, MAX_FILES)?;
    crate::inspection::check_cancelled()?;
    let p = &query.publication;
    let entity_id = p.entities[query.entity].id.clone();
    let mut members = Members::new(p, query.entity);
    debug_assert_eq!(members.entity(), query.entity);
    let root = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(&git.root)?;
    let start = match &query.after {
        Some(after) => paths.partition_point(|path| path <= after),
        None => 0,
    };
    let mut files: Vec<Value> = Vec::new();
    let mut last: Option<&[u8]> = None;
    let (mut budget, mut more, mut cut) = (0usize, false, false);
    for (n, path) in paths[start..].iter().enumerate() {
        if n % 256 == 0 {
            crate::inspection::check_cancelled()?;
        }
        if Instant::now() >= deadline {
            if files.is_empty() {
                bail!("Git inspection timed out; refresh to try again");
            }
            // Stopped early: continue from the last listed file.
            (more, cut) = (true, true);
            break;
        }
        if !members.contains(path) {
            continue;
        }
        // Only regular files: what `file_count` counts.
        let Some(size) = inventory::regular_size(&root, path) else {
            continue;
        };
        if files.len() == query.limit {
            more = true;
            break;
        }
        let id = STANDARD.encode(path);
        let text = String::from_utf8_lossy(path).into_owned();
        budget += crate::files::json_len(&id) + crate::files::json_len(&text) + ENTRY_OVERHEAD;
        if budget > REPLY_BUDGET {
            (more, cut) = (true, true);
            break;
        }
        files.push(json!({
            "id": id,
            "path": text,
            "kind": "file",
            "size": size,
            "source": analyzable(path),
        }));
        last = Some(path);
    }
    let mut reply = json!({
        "publication_id": p.publication_id,
        "entity_id": entity_id,
        "files": files,
        "truncated": cut,
        "observed_at": crate::protocol::now(),
    });
    if more {
        if let Some(last) = last {
            reply["next_cursor"] = json!(cursor(&p.publication_id, &entity_id, last));
        }
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::model::*;
    use crate::architecture::text::encode_path;

    fn entity(id: &str, kind: EntityKind, adapter: &str, paths: &[&str]) -> Entity {
        Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: adapter.into(),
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
        }
    }

    fn contains(source: &str, target: &str, adapter: &str) -> Relation {
        Relation {
            id: format!("{source}>{target}"),
            family: Family::Contains,
            source: source.into(),
            target: target.into(),
            adapter: adapter.into(),
            proof: Vec::new(),
            evidence_count: 0,
            context_id: None,
            label: None,
            protocol: None,
            conditions: Vec::new(),
        }
    }

    fn publication(entities: Vec<Entity>, relations: Vec<Relation>) -> Publication {
        Publication {
            extended: None,
            schema: SCHEMA.into(),
            schema_version: SCHEMA_VERSION,
            project_id: "p".into(),
            generation: 1,
            tier: Tier::Full,
            profile: Versioned {
                id: "everything".into(),
                version: 1,
            },
            input_fingerprint: String::new(),
            semantic_revision: String::new(),
            publication_id: "sha256:1".into(),
            adapters: Vec::new(),
            entities,
            relations,
            evidence: Vec::new(),
            contexts: Vec::new(),
            coverage: Vec::new(),
            occurrences: Vec::new(),
        }
    }

    #[test]
    fn owner_names_name_each_entity_and_are_cut_under_their_bound() {
        // AC1: `owners.json`, for the agents' facts.
        use crate::architecture::jobs::{owner_names, OWNERS_BYTES};
        let few = (0..3)
            .map(|n| entity(&format!("e{n}"), EntityKind::SourceGroup, "structure", &[]))
            .collect();
        let names = owner_names(&publication(few, Vec::new()));
        assert_eq!(names["publication_id"], "sha256:1");
        assert_eq!(names["names"]["e1"], "e1");
        assert_eq!(names["truncated"], false);
        let many = (0..40_000)
            .map(|n| {
                entity(
                    &format!("structure:a-rather-long-entity-identity-{n:06}"),
                    EntityKind::SourceGroup,
                    "structure",
                    &[],
                )
            })
            .collect();
        let names = owner_names(&publication(many, Vec::new()));
        assert_eq!(names["truncated"], true);
        assert!(serde_json::to_vec(&names).unwrap().len() <= OWNERS_BYTES);
    }

    #[test]
    fn full_tier_records_do_not_change_a_groups_files() {
        let mut entities = vec![
            entity("structure:repo", EntityKind::Repository, "structure", &[""]),
            entity(
                "structure:app",
                EntityKind::SourceGroup,
                "structure",
                &["app"],
            ),
            // A full-tier record claiming a file inside the group.
            entity(
                "fastapi:main",
                EntityKind::Application,
                "fastapi",
                &["app/main.py"],
            ),
        ];
        let relations = vec![
            contains("structure:repo", "structure:app", "structure"),
            contains("structure:repo", "fastapi:main", "fastapi"),
        ];
        let files: Vec<&[u8]> = vec![b"README.md", b"app/main.py", b"app/util.py"];
        {
            let structure: Vec<Entity> = entities[..2].to_vec();
            let mut counted = structure;
            crate::architecture::structure::count_files(&mut counted, &relations[..1], &files);
            entities[1].file_count = counted[1].file_count;
        }
        let p = publication(entities, relations);
        let listed = |index: usize| -> Vec<&[u8]> {
            let mut members = Members::new(&p, index);
            files
                .iter()
                .copied()
                .filter(|f| members.contains(f))
                .collect()
        };
        // The group lists what it counted, the full-tier app what the map gives it.
        assert_eq!(listed(1), vec![&b"app/main.py"[..], b"app/util.py"]);
        assert_eq!(listed(1).len() as u64, p.entities[1].file_count.unwrap());
        assert_eq!(listed(2), vec![&b"app/main.py"[..]]);
        assert_eq!(listed(0).len(), 3);
    }

    #[test]
    fn cursors_are_bound_to_their_publication_and_entity() {
        let text = cursor("sha256:1", "structure:a", b"src/\xffx.py");
        assert_eq!(
            decode_cursor(&text, "sha256:1", "structure:a").unwrap(),
            b"src/\xffx.py"
        );
        for (publication, entity) in [
            ("sha256:2", "structure:a"),
            ("sha256:1", "structure:ab"),
            ("sha256:1", "structure:"),
        ] {
            assert_eq!(
                decode_cursor(&text, publication, entity).unwrap_err(),
                MethodError::InvalidCursor
            );
        }
        assert_eq!(
            decode_cursor("not base64!", "sha256:1", "structure:a").unwrap_err(),
            MethodError::InvalidCursor
        );
        assert_eq!(
            decode_cursor(
                &cursor("sha256:1", "structure:a", b""),
                "sha256:1",
                "structure:a"
            )
            .unwrap_err(),
            MethodError::InvalidCursor
        );
    }
}
