//! Source groups under the packages that own their folders (moved from
//! `packages` by N7b, whose Gradle and Maven modules are packages too).

use super::canonical;
use super::model::*;
use super::text::owns;
use std::collections::BTreeMap;

/// Moves each source group under the deepest package whose owned path covers it,
/// whenever that package is deeper than the group's current container (the
/// repository, or a covering directory group). A package's own root folder nested
/// under a directory group therefore moves under the package, and every folder
/// inside the package then follows it. Packages are found by walking the group
/// path's prefixes against an index of package roots, so this stays linear in the
/// number of groups times path depth.
pub fn reparent_groups(entities: &[Entity], relations: &mut [Relation], repository_id: &str) {
    // Package root → the package (the smallest ID among packages sharing a root).
    // Every owned path is a root: an Xcode target may own several folders (AM3).
    let mut roots: BTreeMap<Vec<u8>, &Entity> = BTreeMap::new();
    for e in entities
        .iter()
        .filter(|e| matches!(e.kind, EntityKind::Application | EntityKind::Library))
    {
        for path in &e.owned_paths {
            let Ok(root) = super::text::decode_path(path, true) else {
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
    use crate::architecture::text::encode_path;

    #[test]
    fn a_package_with_several_folders_adopts_each_of_them() {
        let entity = |id: &str, kind: EntityKind, paths: &[&str]| Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: "test".into(),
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
        let contains = |source: &str, target: &str| Relation {
            id: format!("{source}>{target}"),
            family: Family::Contains,
            source: source.into(),
            target: target.into(),
            adapter: "structure".into(),
            proof: Vec::new(),
            evidence_count: 0,
            context_id: None,
            label: None,
            protocol: None,
            conditions: Vec::new(),
        };
        // An Xcode target owning two folders (AM3), and a third folder it doesn't own.
        let entities = vec![
            entity("repo", EntityKind::Repository, &[""]),
            entity("xcode:app", EntityKind::Application, &["App", "Widgets"]),
            entity("dir:app", EntityKind::SourceGroup, &["App"]),
            entity("dir:widgets", EntityKind::SourceGroup, &["Widgets"]),
            entity(
                "dir:widgets.views",
                EntityKind::SourceGroup,
                &["Widgets/Views"],
            ),
            entity("dir:tools", EntityKind::SourceGroup, &["Tools"]),
        ];
        let mut relations = vec![
            contains("repo", "dir:app"),
            contains("repo", "dir:widgets"),
            contains("dir:widgets", "dir:widgets.views"),
            contains("repo", "dir:tools"),
        ];
        reparent_groups(&entities, &mut relations, "repo");
        let parent = |target: &str| {
            relations
                .iter()
                .find(|r| r.target == target)
                .unwrap()
                .source
                .clone()
        };
        assert_eq!(parent("dir:app"), "xcode:app");
        assert_eq!(parent("dir:widgets"), "xcode:app");
        assert_eq!(
            parent("dir:widgets.views"),
            "dir:widgets",
            "a nested group keeps its folder"
        );
        assert_eq!(parent("dir:tools"), "repo");
    }
}
