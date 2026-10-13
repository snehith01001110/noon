//! SM06.0: the source-structure fallback. Every repository publishes `source_group`
//! entities from the existing grouping discovery (`graph_config::discover`, with an
//! empty configuration, so only `dir:` and `module-family:` groups), each with its
//! legacy area key. Ownership reproduces that grouping's file membership exactly:
//! a directory group owns its directory as a prefix, while the root group, Python
//! module families and any group a prefix would misattribute own their files. The
//! publication's ownership rule is checked against the membership for every file.

use super::canonical;
use super::model::*;
use super::text::{check_text, decode_path, encode_path, owns, redact, sanitize_text};
use anyhow::Result;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use std::collections::{BTreeMap, BTreeSet};

pub const ADAPTER: &str = "structure";
/// Discovery is deterministic and bounded by input size; its wall-clock guard is
/// not a budget here.
const NO_DEADLINE: std::time::Duration = std::time::Duration::from_secs(24 * 3600);

pub struct SourceGroups {
    pub entities: Vec<Entity>,
    pub relations: Vec<Relation>,
    pub notes: Vec<Note>,
}

fn source_group(id: String, name: &str, owned_paths: Vec<String>, legacy: String) -> Entity {
    let name = redact(&sanitize_text(name.as_bytes(), 256));
    Entity {
        id,
        kind: EntityKind::SourceGroup,
        name: if check_text(&name, 1, 256, "name").is_ok() {
            name
        } else {
            "Source".into()
        },
        adapter: ADAPTER.into(),
        owned_paths,
        proof: Vec::new(),
        evidence_count: 0,
        context_id: None,
        detail: None,
        reference: None,
        technology: None,
        unresolved: None,
        legacy_area_key: Some(legacy),
    }
}

/// `dir:<project>:<suffix>` → (`dir`, `<suffix>`).
fn legacy_parts<'a>(id: &'a str, project_id: &str) -> Option<(&'a str, &'a str)> {
    let (kind, rest) = id.split_once(':')?;
    let suffix = rest.strip_prefix(project_id)?.strip_prefix(':')?;
    matches!(kind, "dir" | "module-family").then_some((kind, suffix))
}

fn contains(source: &str, target: &str) -> Relation {
    let mut relation = Relation {
        id: String::new(),
        family: Family::Contains,
        source: source.into(),
        target: target.into(),
        adapter: ADAPTER.into(),
        proof: Vec::new(),
        evidence_count: 0,
        context_id: None,
        label: None,
        protocol: None,
        conditions: Vec::new(),
    };
    relation.id = canonical::relation_id(&relation);
    relation
}

/// The raw-path owner of `file` among `(owned raw paths, entity index)`, by the
/// contract's rule restricted to source groups: longest owned path, then smallest ID.
fn owner_of<'a>(file: &[u8], owned: &'a BTreeMap<Vec<u8>, Vec<&'a str>>) -> Option<&'a str> {
    let mut best: Option<(usize, &str)> = None;
    let mut consider = |prefix: &[u8]| {
        if let Some(ids) = owned.get(prefix) {
            for id in ids {
                let candidate = (prefix.len(), *id);
                if best.is_none_or(|(len, current)| {
                    candidate.0 > len || (candidate.0 == len && id.as_bytes() < current.as_bytes())
                }) {
                    best = Some(candidate);
                }
            }
        }
    };
    for (i, byte) in file.iter().enumerate() {
        if *byte == b'/' {
            consider(&file[..i]);
        }
    }
    consider(file);
    best.map(|(_, id)| id)
}

/// Whether Atlas analyzes this file: a source file of an indexed language or a
/// declaration file an adapter reads.
pub fn analyzable(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    let extension = name
        .rsplit(|b| *b == b'.')
        .next()
        .filter(|e| e.len() < name.len());
    super::inventory::is_declaration(path)
        || extension.is_some_and(|e| {
            matches!(
                e,
                b"swift"
                    | b"js"
                    | b"mjs"
                    | b"cjs"
                    | b"jsx"
                    | b"ts"
                    | b"mts"
                    | b"cts"
                    | b"tsx"
                    | b"py"
                    | b"go"
                    | b"rs"
            )
        })
}

/// Builds the source groups for `paths` (repository-relative, raw bytes).
pub fn source_groups(
    project_id: &str,
    repository_id: &str,
    paths: &[Vec<u8>],
) -> Result<SourceGroups> {
    let configuration = crate::graph_config::Configuration::default();
    // Discovery refuses some inputs the inventory admits (path depth, ancestor or
    // byte limits). The structure tier then publishes without folder groups.
    let omitted = |reason: String| SourceGroups {
        entities: Vec::new(),
        relations: Vec::new(),
        notes: vec![Note {
            code: "analysis_budget".into(),
            message: redact(&sanitize_text(
                format!("Folder groups are not shown: {reason}").as_bytes(),
                512,
            )),
            path: None,
            subject_id: None,
            evidence_ids: Vec::new(),
        }],
    };
    let (groups, membership) = match crate::graph_config::discover(
        project_id,
        paths,
        &configuration,
        std::time::Instant::now() + NO_DEADLINE,
    ) {
        Ok(grouping) => grouping,
        Err(error) => return Ok(omitted(error.to_string())),
    };
    // Leave room in the publication's entity limit for the repository and declarations.
    if groups.len() > MAX_ENTITIES / 2 {
        return Ok(omitted(format!(
            "{} folder groups exceed the map's limit",
            groups.len()
        )));
    }

    // Group ID → (entity ID, legacy key, raw directory key if a dir group).
    let mut entity_ids: BTreeMap<&str, (String, String, Option<Vec<u8>>)> = BTreeMap::new();
    for id in groups.keys() {
        let Some((kind, suffix)) = legacy_parts(id, project_id) else {
            continue;
        };
        // The legacy key grammar allows 4,000 suffix bytes; a deeper folder key is
        // left out and its files fall to an enclosing group or the repository.
        if suffix.len() > 4000 {
            continue;
        }
        let raw = URL_SAFE_NO_PAD.decode(suffix).ok();
        let directory = (kind == "dir")
            .then_some(raw)
            .flatten()
            .filter(|key| key.as_slice() != b".");
        entity_ids.insert(
            id.as_str(),
            (
                format!("{ADAPTER}:{kind}:{suffix}"),
                format!("{kind}:{suffix}"),
                directory,
            ),
        );
    }
    let mut members: BTreeMap<&str, Vec<&[u8]>> = BTreeMap::new();
    for (path, group) in &membership {
        members
            .entry(group.as_str())
            .or_default()
            .push(path.as_slice());
    }

    // First choice: a directory group owns its directory; others own their files.
    let mut owned: BTreeMap<&str, Vec<Vec<u8>>> = BTreeMap::new();
    for (group, (_, _, directory)) in &entity_ids {
        let files = members.get(group).cloned().unwrap_or_default();
        let paths = match directory {
            Some(key) if files.iter().all(|file| owns(key, file)) => vec![key.clone()],
            _ => files.iter().map(|f| f.to_vec()).collect(),
        };
        owned.insert(group, paths);
    }
    // Groups whose prefix captures a file discovery placed elsewhere list their files.
    loop {
        let mut index: BTreeMap<Vec<u8>, Vec<&str>> = BTreeMap::new();
        for (group, paths) in &owned {
            for path in paths {
                index
                    .entry(path.clone())
                    .or_default()
                    .push(entity_ids[group].0.as_str());
            }
        }
        let by_entity: BTreeMap<&str, &str> = entity_ids
            .iter()
            .map(|(g, (e, _, _))| (e.as_str(), *g))
            .collect();
        let mut wrong: BTreeSet<&str> = BTreeSet::new();
        for (path, group) in &membership {
            let expected = entity_ids.get(group.as_str()).map(|(e, _, _)| e.as_str());
            let actual = owner_of(path, &index);
            if actual != expected {
                if let Some(actual) = actual {
                    wrong.insert(by_entity[actual]);
                }
            }
        }
        // Only prefix owners can capture other files; switching them to file lists converges.
        let wrong: Vec<&str> = wrong
            .into_iter()
            .filter(|g| owned[g].len() == 1 && entity_ids[g].2.as_ref() == owned[g].first())
            .collect();
        if wrong.is_empty() {
            break;
        }
        for group in wrong {
            owned.insert(
                group,
                members
                    .get(group)
                    .cloned()
                    .unwrap_or_default()
                    .iter()
                    .map(|f| f.to_vec())
                    .collect(),
            );
        }
    }

    let mut entities = Vec::new();
    let mut notes = Vec::new();
    for (group, (entity_id, legacy, _)) in &entity_ids {
        let mut paths = owned[group].clone();
        paths.sort();
        if paths.len() > MAX_OWNED_PATHS {
            notes.push(Note {
                code: "owned_paths_truncated".into(),
                message: format!(
                    "{} files of this group are owned by an enclosing group or the repository instead.",
                    paths.len() - MAX_OWNED_PATHS
                ),
                path: None,
                subject_id: Some(entity_id.clone()),
                evidence_ids: Vec::new(),
            });
            paths.truncate(MAX_OWNED_PATHS);
        }
        entities.push(source_group(
            entity_id.clone(),
            &groups[*group].name,
            paths.iter().map(|p| encode_path(p)).collect(),
            legacy.clone(),
        ));
    }

    // Containment: the nearest ancestor directory group whose paths cover the
    // group's, otherwise the repository.
    let by_directory: BTreeMap<Vec<u8>, &str> = entity_ids
        .iter()
        .filter_map(|(_, (entity, _, directory))| directory.clone().map(|d| (d, entity.as_str())))
        .collect();
    let entity_paths: BTreeMap<&str, Vec<Vec<u8>>> = entities
        .iter()
        .map(|e| {
            (
                e.id.as_str(),
                e.owned_paths
                    .iter()
                    .map(|p| decode_path(p, false).unwrap_or_default())
                    .collect(),
            )
        })
        .collect();
    let mut relations = Vec::new();
    for entity in &entities {
        let own = &entity_paths[entity.id.as_str()];
        let anchor = own.iter().min().cloned().unwrap_or_default();
        let mut container = repository_id.to_owned();
        let mut prefix = anchor.as_slice();
        while let Some(slash) = prefix.iter().rposition(|b| *b == b'/') {
            prefix = &prefix[..slash];
            if let Some(&candidate) = by_directory.get(prefix) {
                if candidate != entity.id
                    && entity_paths[candidate]
                        .iter()
                        .any(|p| own.iter().all(|o| owns(p, o)))
                {
                    container = candidate.to_owned();
                    break;
                }
            }
        }
        relations.push(contains(&container, &entity.id));
    }
    if !paths.iter().any(|p| analyzable(p)) {
        notes.push(Note {
            code: "unsupported_construct".into(),
            message:
                "No file here is in a language Atlas analyzes; the map shows its folders only."
                    .into(),
            path: None,
            subject_id: None,
            evidence_ids: Vec::new(),
        });
    }
    Ok(SourceGroups {
        entities,
        relations,
        notes,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn paths(list: &[&str]) -> Vec<Vec<u8>> {
        list.iter().map(|p| p.as_bytes().to_vec()).collect()
    }

    /// Every file's owner under the publication rule equals its discovered group.
    fn assert_parity(project: &str, list: &[Vec<u8>], groups: &SourceGroups) {
        let configuration = crate::graph_config::Configuration::default();
        let (_, membership) = crate::graph_config::discover(
            project,
            list,
            &configuration,
            std::time::Instant::now() + NO_DEADLINE,
        )
        .unwrap();
        let mut index: BTreeMap<Vec<u8>, Vec<&str>> = BTreeMap::new();
        for e in &groups.entities {
            for p in &e.owned_paths {
                index
                    .entry(decode_path(p, false).unwrap())
                    .or_default()
                    .push(e.id.as_str());
            }
        }
        for (path, group) in &membership {
            let (kind, suffix) = legacy_parts(group, project).unwrap();
            let expected = format!("{ADAPTER}:{kind}:{suffix}");
            assert_eq!(
                owner_of(path, &index),
                Some(expected.as_str()),
                "{}",
                String::from_utf8_lossy(path)
            );
        }
    }

    #[test]
    fn groups_reproduce_discovery_membership_and_nest_by_directory() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let list = paths(&[
            "README.md",
            "package.json",
            "backend/app/main.py",
            "backend/app/models_user.py",
            "backend/app/models_item.py",
            "backend/app/routes_api.py",
            "backend/app/routes_web.py",
            "backend/tests/test_main.py",
            "database/models.py",
            "database/db.go",
            "frontend/src/App.tsx",
            "frontend/src/components/Button.tsx",
            "frontend/package.json",
            "src/lib/util.rs",
        ]);
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        assert_parity(project, &list, &groups);
        let names: BTreeSet<&str> = groups.entities.iter().map(|e| e.name.as_str()).collect();
        assert!(
            names.contains("Project files") && names.contains("database"),
            "{names:?}"
        );
        assert!(groups
            .entities
            .iter()
            .all(|e| e.kind == EntityKind::SourceGroup && e.legacy_area_key.is_some()));
        assert!(groups.entities.iter().all(|e| !e
            .legacy_area_key
            .as_ref()
            .unwrap()
            .contains(project)));
        // The root group lists its files; it never owns the repository root.
        let root = groups
            .entities
            .iter()
            .find(|e| e.name == "Project files")
            .unwrap();
        assert_eq!(root.owned_paths.len(), 2);
        // Reversed input order gives identical groups.
        let mut reversed = list.clone();
        reversed.reverse();
        let again = source_groups(project, "structure:cmVwb3NpdG9yeQ", &reversed).unwrap();
        assert_eq!(again.entities, groups.entities);
        assert_eq!(again.relations, groups.relations);
        // A different project ID changes nothing in the publication's terms.
        let other = source_groups(
            "ffffffff-0000-4000-8000-000000000000",
            "structure:cmVwb3NpdG9yeQ",
            &list,
        )
        .unwrap();
        assert_eq!(other.entities, groups.entities);
    }

    #[test]
    fn repositories_without_an_analyzable_language_say_so() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let haskell = source_groups(
            project,
            "structure:cmVwb3NpdG9yeQ",
            &paths(&["hello/app/Main.hs", "hello/hello.cabal"]),
        )
        .unwrap();
        assert!(haskell
            .notes
            .iter()
            .any(|n| n.code == "unsupported_construct"));
        let python = source_groups(
            project,
            "structure:cmVwb3NpdG9yeQ",
            &paths(&["app/main.py"]),
        )
        .unwrap();
        assert!(python.notes.is_empty());
        let compose = source_groups(
            project,
            "structure:cmVwb3NpdG9yeQ",
            &paths(&["compose.yml"]),
        )
        .unwrap();
        assert!(compose.notes.is_empty());
    }

    #[test]
    fn grouping_limits_omit_folder_groups_instead_of_failing() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let deep = format!("{}x.rs", "a/".repeat(129));
        let groups = source_groups(
            project,
            "structure:cmVwb3NpdG9yeQ",
            &paths(&["README.md", &deep]),
        )
        .unwrap();
        assert!(groups.entities.is_empty() && groups.relations.is_empty());
        assert_eq!(groups.notes.len(), 1);
        assert_eq!(groups.notes[0].code, "analysis_budget");
        assert!(check_text(&groups.notes[0].message, 1, 512, "message").is_ok());
    }

    #[test]
    fn oversized_root_groups_are_truncated_with_a_note() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let list: Vec<Vec<u8>> = (0..300)
            .map(|i| format!("file{i:03}.rs").into_bytes())
            .collect();
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        let root = &groups.entities[0];
        assert_eq!(root.owned_paths.len(), MAX_OWNED_PATHS);
        assert_eq!(groups.notes.len(), 1);
        assert_eq!(groups.notes[0].code, "owned_paths_truncated");
    }
}
