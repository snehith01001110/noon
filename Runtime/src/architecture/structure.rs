//! SM06.0: the source-structure fallback. Every repository publishes `source_group`
//! entities from the existing grouping discovery (`graph_config::discover`, with an
//! empty configuration, so only `dir:` and `module-family:` groups), each with its
//! legacy area key. Ownership reproduces that grouping's file membership exactly:
//! a directory group owns its directory as a prefix, while the root group, Python
//! module families and any group a prefix would misattribute own their files. The
//! publication's ownership rule is checked against the membership for every file.

use super::canonical;
use super::model::*;
use super::text::{check_text, decode_path, encode_path, owns, redact, sanitize_text, thousands};
use anyhow::Result;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use std::collections::{BTreeMap, BTreeSet, HashMap};

pub const ADAPTER: &str = "structure";
/// 2: source groups carry file counts (SM19). 3: the coverage names why files
/// weren't read, and minified, vendored and generated code doesn't count (SM21).
/// 4: Supabase migrations and `config.toml`, and `Containerfile`s, are
/// declaration files, so folders count them as source (SM25). 5: a package or
/// target owning several folders adopts each folder's group (AM3). 6: the
/// coverage names the languages whose connections aren't mapped
/// (`connections_unmapped`), and a declaration left out for size says why in
/// a status-line sentence (P0.4). 7: OS and editor clutter (`.DS_Store`,
/// swap files; `inventory::is_clutter`) is never listed, so folders don't
/// count it (P0.7). 8: files outside a sparse checkout are counted in the
/// coverage, not "vanished" (P0.14), and large files the map never uses are
/// digested by size, not read (P0.15). 9: past the file limit the map keeps
/// the files that rank first and says how many it left off, and folder groups
/// stop at the deepest level that fits instead of vanishing (P0.12).
pub const VERSION: u64 = 9;
/// Folder groups one publication may hold: half its entity limit, leaving room
/// for the repository and declarations.
const MAX_GROUPS: usize = MAX_ENTITIES / 2;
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
        file_count: None,
        source_file_count: None,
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

/// The programming language of a file by its extension (P0.4), and whether the
/// map draws connections between that language's files: imports for
/// JavaScript, TypeScript and Python, type references for Swift. For the
/// others it shows folders and packages only. Plain `.h` headers have none.
pub fn code_language(path: &[u8]) -> Option<(&'static str, bool)> {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    let extension = name
        .rsplit(|b| *b == b'.')
        .next()
        .filter(|e| e.len() < name.len())?;
    Some(match extension {
        b"js" | b"mjs" | b"cjs" | b"jsx" => ("JavaScript", true),
        b"ts" | b"mts" | b"cts" | b"tsx" => ("TypeScript", true),
        b"py" => ("Python", true),
        b"swift" => ("Swift", true),
        b"go" => ("Go", false),
        b"rs" => ("Rust", false),
        b"java" => ("Java", false),
        b"kt" | b"kts" => ("Kotlin", false),
        b"cs" => ("C#", false),
        // A `.h` header may be C, C++ or Objective-C (a Swift framework's umbrella
        // header too), so headers follow their sources and aren't counted.
        b"c" => ("C", false),
        b"cc" | b"cpp" | b"cxx" | b"hh" | b"hpp" | b"hxx" => ("C++", false),
        b"m" | b"mm" => ("Objective-C", false),
        b"rb" => ("Ruby", false),
        b"php" => ("PHP", false),
        b"dart" => ("Dart", false),
        b"ex" | b"exs" => ("Elixir", false),
        b"scala" => ("Scala", false),
        b"hs" => ("Haskell", false),
        b"lua" => ("Lua", false),
        b"zig" => ("Zig", false),
        _ => return None,
    })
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
    // P0.12: past the source-folder budget, past `MAX_GROUP_DEPTH` folders (or
    // prefixes too long to group in time), or with more groups than the map
    // admits, folder groups stop at the deepest level that fits and deeper
    // files fall to an enclosing group; never a failure for path bytes or depth.
    use crate::graph_config::{
        discover_with, folder_depth_cap, CapReason, Depth, MAX_GROUP_DEPTH, MAX_SOURCE_FOLDERS,
    };
    let discover = |cap: Option<usize>| {
        discover_with(
            project_id,
            paths,
            &configuration,
            std::time::Instant::now() + NO_DEADLINE,
            Depth::Within(cap),
        )
    };
    let folder_cap = folder_depth_cap(paths);
    let mut cap = folder_cap.map(|c| c.depth);
    let mut grouping = match discover(cap) {
        Ok(grouping) => grouping,
        Err(error) => return Ok(omitted(error.to_string())),
    };
    let mut too_many_groups = false;
    // Leave room in the publication's entity limit for the repository and declarations.
    if grouping.0.len() > MAX_GROUPS {
        too_many_groups = true;
        // The cap in effect: with none, every folder is at most `MAX_GROUP_DEPTH`
        // deep, and a cap one short of the deepest folder changes nothing.
        let top = cap.unwrap_or_else(|| {
            paths
                .iter()
                .map(|p| p.iter().filter(|b| **b == b'/').count())
                .max()
                .unwrap_or(0)
                .saturating_sub(1)
                .min(MAX_GROUP_DEPTH - 1)
        });
        // The deepest cap below `top` whose groups fit; a shallower cap never
        // makes more boundaries, so the search halves.
        let (mut low, mut high, mut best) = (0usize, top, None);
        while low < high {
            let mid = low + (high - low) / 2;
            let candidate = match discover(Some(mid)) {
                Ok(candidate) => candidate,
                Err(error) => return Ok(omitted(error.to_string())),
            };
            if candidate.0.len() <= MAX_GROUPS {
                best = Some((mid, candidate));
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        let Some((fitting, candidate)) = best else {
            return Ok(omitted(format!(
                "{} folder groups exceed the map's limit",
                thousands(grouping.0.len())
            )));
        };
        cap = Some(fitting);
        grouping = candidate;
    }
    let (groups, membership) = grouping;
    let depth_note = cap.map(|cap| {
        let deep = cap + 1;
        let why = match folder_cap.map(|c| c.reason) {
            _ if too_many_groups => format!(
                "deeper folders would make more than the map's {} folder groups",
                thousands(MAX_GROUPS)
            ),
            Some(CapReason::Folders) => format!(
                "the repository has more than {} source folders",
                thousands(MAX_SOURCE_FOLDERS)
            ),
            _ => "its folders nest deeper than the map can group".to_owned(),
        };
        Note {
            code: "analysis_budget".into(),
            message: format!(
                "Folder groups stop {deep} {} deep: {why}. Files in deeper folders are in the enclosing folder's group.",
                if deep == 1 { "folder" } else { "folders" }
            ),
            path: None,
            subject_id: None,
            evidence_ids: Vec::new(),
        }
    });
    debug_assert!(folder_cap.is_none_or(|c| cap.is_some_and(|cap| cap <= c.depth)));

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
    let mut notes: Vec<Note> = depth_note.into_iter().collect();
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
            message: "No file here is in a language Noon analyzes; the map shows its folders only."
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

/// The publication's ownership rule (PROTOCOL "Ownership") over a set of
/// entities and their `contains` parents (SM19, WB0). Indices are positions in
/// the entity sequence it was built from.
pub struct Ownership {
    /// Owned raw path → the best claimant of exactly that path.
    claims: HashMap<Vec<u8>, usize>,
    /// Entity → its `contains` container (the last relation naming it wins).
    parent: HashMap<usize, usize>,
    kinds: Vec<EntityKind>,
}

impl Ownership {
    /// Each file goes to the entity whose owned path matching it is longest,
    /// then declared kinds over `source_group` over `repository`, then the
    /// smallest ID. Only `contains` relations between two of `entities` count.
    pub fn new<'e>(
        entities: &[&'e Entity],
        relations: impl IntoIterator<Item = &'e Relation>,
    ) -> Self {
        let rank = |kind: EntityKind| match kind {
            EntityKind::Repository => 0u8,
            EntityKind::SourceGroup => 1,
            _ => 2,
        };
        let mut claims: HashMap<Vec<u8>, usize> = HashMap::new();
        for (index, entity) in entities.iter().enumerate() {
            for path in &entity.owned_paths {
                let Ok(raw) = decode_path(path, true) else {
                    continue;
                };
                let better = |current: usize| {
                    let (a, b) = (entities[index], entities[current]);
                    (rank(a.kind), std::cmp::Reverse(a.id.as_bytes()))
                        > (rank(b.kind), std::cmp::Reverse(b.id.as_bytes()))
                };
                match claims.get(&raw) {
                    Some(&current) if !better(current) => {}
                    _ => {
                        claims.insert(raw, index);
                    }
                }
            }
        }
        let by_id: HashMap<&str, usize> = entities
            .iter()
            .enumerate()
            .map(|(i, e)| (e.id.as_str(), i))
            .collect();
        let mut parent: HashMap<usize, usize> = HashMap::new();
        for r in relations
            .into_iter()
            .filter(|r| r.family == Family::Contains)
        {
            if let (Some(&source), Some(&target)) =
                (by_id.get(r.source.as_str()), by_id.get(r.target.as_str()))
            {
                parent.insert(target, source);
            }
        }
        Self {
            claims,
            parent,
            kinds: entities.iter().map(|e| e.kind).collect(),
        }
    }

    /// The file's owner: the longest claimed path that owns it (the file
    /// itself, then each parent directory, then the root); None when nothing
    /// claims it.
    pub fn owner_of(&self, file: &[u8]) -> Option<usize> {
        let mut owner = self.claims.get(file).copied();
        let mut cut = file.len();
        while owner.is_none() {
            match file[..cut].iter().rposition(|b| *b == b'/') {
                Some(slash) => {
                    cut = slash;
                    owner = self.claims.get(&file[..cut]).copied();
                }
                None => return self.claims.get(&b""[..]).copied(),
            }
        }
        owner
    }

    /// `owner` and its `contains` containers, innermost first (bounded
    /// against cycles).
    pub fn chain(&self, owner: usize) -> Vec<usize> {
        let (mut chain, mut current, mut steps) = (Vec::new(), Some(owner), 0);
        while let Some(index) = current {
            if steps > self.kinds.len() {
                break;
            }
            chain.push(index);
            current = self.parent.get(&index).copied();
            steps += 1;
        }
        chain
    }

    pub fn kind(&self, index: usize) -> EntityKind {
        self.kinds[index]
    }
}

/// Sets each source group's `file_count` and `source_file_count` (SM19): the
/// files a group stands for on the map. Each file goes to its owner among
/// `entities` by the publication rule ([`Ownership`]) and counts for every
/// group on that owner's `contains` chain, so a folder counts its nested
/// groups' files but not those of a package that claims a folder inside it.
/// Source files are those `analyzable` accepts. Call it once packages hold
/// their folders (`packages::reparent_groups`); `files` are the inventory's
/// regular files, raw repository-relative paths.
pub fn count_files(entities: &mut [Entity], relations: &[Relation], files: &[&[u8]]) {
    let counts = {
        let all: Vec<&Entity> = entities.iter().collect();
        let ownership = Ownership::new(&all, relations);
        // The groups on each owner's chain, once per owner.
        let mut chains: HashMap<usize, Vec<usize>> = HashMap::new();
        let mut counts = vec![(0u64, 0u64); all.len()];
        for file in files {
            let Some(owner) = ownership.owner_of(file) else {
                continue;
            };
            let chain = chains.entry(owner).or_insert_with(|| {
                ownership
                    .chain(owner)
                    .into_iter()
                    .filter(|&i| ownership.kind(i) == EntityKind::SourceGroup)
                    .collect()
            });
            let source = u64::from(analyzable(file));
            for &group in chain.iter() {
                counts[group].0 += 1;
                counts[group].1 += source;
            }
        }
        counts
    };
    for (entity, (total, source)) in entities.iter_mut().zip(counts) {
        if entity.kind == EntityKind::SourceGroup {
            entity.file_count = Some(total);
            entity.source_file_count = Some(source);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn paths(list: &[&str]) -> Vec<Vec<u8>> {
        list.iter().map(|p| p.as_bytes().to_vec()).collect()
    }

    /// Every file's owner under the publication rule equals its discovered group.
    fn assert_parity(project: &str, list: &[Vec<u8>], groups: &SourceGroups) {
        assert_parity_within(project, list, groups, None);
    }

    /// The same, for a discovery capped at `cap` (P0.12).
    fn assert_parity_within(
        project: &str,
        list: &[Vec<u8>],
        groups: &SourceGroups,
        cap: Option<usize>,
    ) {
        let configuration = crate::graph_config::Configuration::default();
        let (_, membership) = crate::graph_config::discover_with(
            project,
            list,
            &configuration,
            std::time::Instant::now() + NO_DEADLINE,
            crate::graph_config::Depth::Within(cap),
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
    fn a_path_deeper_than_the_legacy_limit_still_groups() {
        // P0.12: past the legacy graph's depth limit (where it failed, and the
        // map showed no folder groups) folder groups stop 128 folders deep.
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let deep = format!("{}x.rs", "a/".repeat(129));
        let list = paths(&["README.md", &deep]);
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        assert!(!groups.entities.is_empty());
        assert_eq!(
            budget_note(&groups),
            "Folder groups stop 128 folders deep: its folders nest deeper than the map can group. Files in deeper folders are in the enclosing folder's group."
        );
        assert_parity_within(project, &list, &groups, Some(127));
        // 128 folders deep is within the limit: no cap, no note.
        let within = paths(&["README.md", &format!("{}x.rs", "a/".repeat(128))]);
        assert_eq!(crate::graph_config::folder_depth_cap(&within), None);
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &within).unwrap();
        assert!(groups.notes.is_empty(), "{:?}", groups.notes);
        assert_parity(project, &within, &groups);
        assert!(crate::graph_config::discover(
            project,
            &list,
            &crate::graph_config::Configuration::default(),
            std::time::Instant::now() + NO_DEADLINE,
        )
        .is_err());
    }

    fn budget_note(groups: &SourceGroups) -> &str {
        let notes: Vec<_> = groups
            .notes
            .iter()
            .filter(|n| n.code == "analysis_budget")
            .collect();
        assert_eq!(notes.len(), 1, "{:?}", groups.notes);
        assert!(check_text(&notes[0].message, 1, 512, "message").is_ok());
        &notes[0].message
    }

    #[test]
    fn past_the_source_folder_budget_folder_groups_stop_at_the_depth_that_fits() {
        // P0.12: 16,400 source folders two deep (with the root and `pkg`, past
        // 16,384): groups stop two folders deep, every file still has a home in
        // the capped discovery's group, and the input order doesn't matter.
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let mut list: Vec<Vec<u8>> = Vec::new();
        for i in 0..16_400 {
            for k in 0..3 {
                list.push(format!("pkg/m{i:05}/n/f{k}.rs").into_bytes());
            }
        }
        list.push(b"README.md".to_vec());
        assert_eq!(
            crate::graph_config::folder_depth_cap(&list),
            Some(crate::graph_config::FolderCap {
                depth: 1,
                reason: crate::graph_config::CapReason::Folders
            })
        );
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        assert_eq!(
            budget_note(&groups),
            "Folder groups stop 2 folders deep: the repository has more than 16,384 source folders. Files in deeper folders are in the enclosing folder's group."
        );
        assert!(groups.entities.len() > 16_000);
        assert_parity_within(project, &list, &groups, Some(1));
        let mut reversed = list.clone();
        reversed.reverse();
        let again = source_groups(project, "structure:cmVwb3NpdG9yeQ", &reversed).unwrap();
        assert_eq!(again.entities, groups.entities);
        assert_eq!(again.relations, groups.relations);
        // Within the budget there is no cap.
        assert_eq!(crate::graph_config::folder_depth_cap(&list[..300]), None);
    }

    #[test]
    fn past_the_group_limit_folder_groups_stop_at_the_deepest_depth_that_fits() {
        // P0.12: 200 folders of 130 subfolders with 3 source files each make
        // 26,000 groups, past the map's 25,000; one folder deep fits.
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let mut list: Vec<Vec<u8>> = Vec::new();
        for t in 0..200 {
            for s in 0..130 {
                for k in 0..3 {
                    list.push(format!("t{t:03}/s{s:03}/f{k}.rs").into_bytes());
                }
            }
        }
        assert_eq!(crate::graph_config::folder_depth_cap(&list), None);
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        assert_eq!(
            budget_note(&groups),
            "Folder groups stop 1 folder deep: deeper folders would make more than the map's 25,000 folder groups. Files in deeper folders are in the enclosing folder's group."
        );
        assert_eq!(
            groups
                .entities
                .iter()
                .filter(|e| e.kind == EntityKind::SourceGroup)
                .count(),
            200
        );
        assert_parity_within(project, &list, &groups, Some(0));
    }

    /// `count` files `depth` folders deep in one chain of `width`-byte folder
    /// names, each in its own last folder (the P0.12 review's deep-path case:
    /// few source folders, long shared prefixes).
    fn deep_paths(count: usize, depth: usize, width: usize) -> Vec<Vec<u8>> {
        let name = "d".repeat(width);
        let chain = vec![name.as_str(); depth - 1].join("/");
        (0..count)
            .map(|n| format!("{chain}/leaf{n:05}/f.rs").into_bytes())
            .collect()
    }

    #[test]
    fn long_deep_paths_past_the_legacy_limits_stop_where_their_prefixes_fit() {
        // P0.12 review: prefixes are built and looked up per level, so their
        // bytes grow with the square of depth. Past the legacy limits (here
        // 2,000 paths of about 10 KiB) the cap keeps them within budget.
        let list = deep_paths(2_000, 120, 80);
        let cap = crate::graph_config::folder_depth_cap(&list).expect("a cap");
        assert_eq!(cap.reason, crate::graph_config::CapReason::Depth);
        assert!(cap.depth > 10 && cap.depth < 110, "{cap:?}");
        // Within the legacy limits the same shape isn't capped by work.
        assert_eq!(crate::graph_config::folder_depth_cap(&list[..100]), None);
    }

    #[test]
    #[ignore = "timing; run with --release -- --ignored"]
    fn deep_paths_group_in_bounded_time() {
        // P0.12 review's case: 20,000 files 480 folders deep took 12.5 s in
        // `source_groups` before the depth limit and prefix budget.
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let list = deep_paths(20_000, 480, 1);
        let started = std::time::Instant::now();
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        let elapsed = started.elapsed();
        eprintln!("deep paths: {elapsed:?}, {:?}", groups.notes);
        assert!(!groups.entities.is_empty());
        assert!(elapsed < std::time::Duration::from_secs(5), "{elapsed:?}");
    }

    #[test]
    fn too_many_groups_even_one_folder_deep_omits_folder_groups_instead_of_failing() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let list: Vec<Vec<u8>> = (0..25_001)
            .map(|t| format!("t{t:05}/f.rs").into_bytes())
            .collect();
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        assert!(groups.entities.is_empty() && groups.relations.is_empty());
        assert!(
            budget_note(&groups).starts_with("Folder groups are not shown: 25,001 folder groups")
        );
    }

    #[test]
    fn groups_count_their_files_and_source_files() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let list = paths(&[
            "README.md",
            "pyproject.toml",
            "assets/a.png",
            "assets/b.png",
            "src/pkg/__init__.py",
            "src/pkg/cli.py",
            "src/pkg/adapters/one.py",
            "src/pkg/adapters/two.py",
            "src/pkg/adapters/notes.md",
            "src/pkg0/other.py",
            "tests/test_cli.py",
        ]);
        let mut groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        let files: Vec<&[u8]> = list.iter().map(|p| p.as_slice()).collect();
        count_files(&mut groups.entities, &groups.relations, &files);
        let counts: BTreeMap<String, (u64, u64)> = groups
            .entities
            .iter()
            .map(|e| {
                (
                    e.name.clone(),
                    (e.file_count.unwrap(), e.source_file_count.unwrap()),
                )
            })
            .collect();
        assert_eq!(counts["assets"], (2, 0));
        // A folder counts every file below it; `src/pkg0` is not below `src/pkg`.
        assert_eq!(counts["src/pkg"], (5, 4));
        assert_eq!(counts["src/pkg0"], (1, 1));
        assert_eq!(counts["tests"], (1, 1));
        // The root group owns its files one by one; `pyproject.toml` is a declaration.
        assert_eq!(counts["Project files"], (2, 1));
        for e in &groups.entities {
            assert!(super::super::validate::entity_grammar(e).is_ok());
        }
    }

    #[test]
    fn a_package_inside_a_folder_takes_its_files_from_the_folder() {
        let entity = |id: &str, kind: EntityKind, path: &str| Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: ADAPTER.into(),
            owned_paths: vec![encode_path(path.as_bytes())],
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
        let mut entities = vec![
            entity("structure:repo", EntityKind::Repository, ""),
            entity("structure:outer", EntityKind::SourceGroup, "outer"),
            entity("structure:inner", EntityKind::SourceGroup, "outer/inner"),
            entity(
                "structure:deep",
                EntityKind::SourceGroup,
                "outer/inner/deep",
            ),
            entity("structure:app", EntityKind::Application, "outer/inner"),
        ];
        let relations = vec![
            contains("structure:repo", "structure:outer"),
            contains("structure:app", "structure:inner"),
            contains("structure:inner", "structure:deep"),
        ];
        let files: Vec<&[u8]> = vec![
            b"README.md",
            b"outer/a.py",
            b"outer/notes.txt",
            b"outer/inner/main.py",
            b"outer/inner/deep/c.py",
            b"outer/inner/deep/d.py",
        ];
        count_files(&mut entities, &relations, &files);
        let counts: Vec<_> = entities
            .iter()
            .map(|e| (e.id.as_str(), e.file_count, e.source_file_count))
            .collect();
        assert_eq!(
            counts,
            [
                ("structure:repo", None, None),
                // The package's folder isn't the outer folder's any more.
                ("structure:outer", Some(2), Some(1)),
                // Files directly in the package's folder belong to the package;
                // those of its nested groups count for each group above them.
                ("structure:inner", Some(2), Some(2)),
                ("structure:deep", Some(2), Some(2)),
                ("structure:app", None, None),
            ]
        );
    }

    /// `count_files` as it was before WB0 factored out [`Ownership`]: the
    /// oracle for the refactor.
    fn legacy_count_files(entities: &mut [Entity], relations: &[Relation], files: &[&[u8]]) {
        let rank = |kind: EntityKind| match kind {
            EntityKind::Repository => 0u8,
            EntityKind::SourceGroup => 1,
            _ => 2,
        };
        // Owned raw path → the best claimant of exactly that path.
        let mut claims: HashMap<Vec<u8>, usize> = HashMap::new();
        for (index, entity) in entities.iter().enumerate() {
            for path in &entity.owned_paths {
                let Ok(raw) = decode_path(path, true) else {
                    continue;
                };
                let better = |current: usize| {
                    let (a, b) = (&entities[index], &entities[current]);
                    (rank(a.kind), std::cmp::Reverse(a.id.as_bytes()))
                        > (rank(b.kind), std::cmp::Reverse(b.id.as_bytes()))
                };
                match claims.get(&raw) {
                    Some(&current) if !better(current) => {}
                    _ => {
                        claims.insert(raw, index);
                    }
                }
            }
        }
        let by_id: HashMap<&str, usize> = entities
            .iter()
            .enumerate()
            .map(|(i, e)| (e.id.as_str(), i))
            .collect();
        let mut parent: HashMap<usize, usize> = HashMap::new();
        for r in relations.iter().filter(|r| r.family == Family::Contains) {
            if let (Some(&source), Some(&target)) =
                (by_id.get(r.source.as_str()), by_id.get(r.target.as_str()))
            {
                parent.insert(target, source);
            }
        }
        // The groups on each owner's chain, once per owner (bounded against cycles).
        let mut chains: HashMap<usize, Vec<usize>> = HashMap::new();
        let mut counts = vec![(0u64, 0u64); entities.len()];
        for file in files {
            // The longest claimed path that owns the file: the file itself, then each
            // parent directory, then the root.
            let mut owner = claims.get(*file).copied();
            let mut cut = file.len();
            while owner.is_none() {
                match file[..cut].iter().rposition(|b| *b == b'/') {
                    Some(slash) => {
                        cut = slash;
                        owner = claims.get(&file[..cut]).copied();
                    }
                    None => {
                        owner = claims.get(&b""[..]).copied();
                        break;
                    }
                }
            }
            let Some(owner) = owner else {
                continue;
            };
            let chain = chains.entry(owner).or_insert_with(|| {
                let (mut chain, mut current, mut steps) = (Vec::new(), Some(owner), 0);
                while let Some(index) = current {
                    if steps > entities.len() {
                        break;
                    }
                    if entities[index].kind == EntityKind::SourceGroup {
                        chain.push(index);
                    }
                    current = parent.get(&index).copied();
                    steps += 1;
                }
                chain
            });
            let source = u64::from(analyzable(file));
            for &group in chain.iter() {
                counts[group].0 += 1;
                counts[group].1 += source;
            }
        }
        for (entity, (total, source)) in entities.iter_mut().zip(counts) {
            if entity.kind == EntityKind::SourceGroup {
                entity.file_count = Some(total);
                entity.source_file_count = Some(source);
            }
        }
    }

    /// A fixture with nested groups, a package inside a folder, a file claimed
    /// twice, an unclaimed file's root fallback and a group with no container.
    fn ownership_fixture() -> (Vec<Entity>, Vec<Relation>, Vec<&'static [u8]>) {
        let entity = |id: &str, kind: EntityKind, paths: &[&str]| Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: ADAPTER.into(),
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
            entity("structure:repo", EntityKind::Repository, &[""]),
            entity(
                "structure:root",
                EntityKind::SourceGroup,
                &["README.md", "setup.py"],
            ),
            entity("structure:a", EntityKind::SourceGroup, &["a"]),
            entity("structure:ab", EntityKind::SourceGroup, &["a/b"]),
            entity("structure:abc", EntityKind::SourceGroup, &["a/b/c"]),
            entity("structure:pkg", EntityKind::Library, &["a/b", "setup.py"]),
            entity("structure:x", EntityKind::SourceGroup, &["x"]),
            entity("structure:y", EntityKind::SourceGroup, &["x/y"]),
        ];
        let relations = vec![
            contains("structure:repo", "structure:root"),
            contains("structure:repo", "structure:a"),
            contains("structure:pkg", "structure:ab"),
            contains("structure:ab", "structure:abc"),
            contains("structure:a", "structure:pkg"),
            contains("structure:x", "structure:y"),
        ];
        let files: Vec<&[u8]> = vec![
            b"README.md",
            b"setup.py",
            b"Makefile",
            b"a/one.py",
            b"a/b",
            b"a/b/two.py",
            b"a/b/c/three.py",
            b"a/b/c/d/four.md",
            b"a/bb/five.py",
            b"x/y/z.py",
            b"x/w.txt",
        ];
        (entities, relations, files)
    }

    #[test]
    fn ownership_counts_as_count_files_did_and_lists_what_it_counts() {
        let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44";
        let mut fixtures = vec![ownership_fixture()];
        let list = paths(&[
            "README.md",
            "pyproject.toml",
            "assets/a.png",
            "src/pkg/__init__.py",
            "src/pkg/cli.py",
            "src/pkg/adapters/one.py",
            "src/pkg/adapters/notes.md",
            "src/pkg0/other.py",
            "tests/test_cli.py",
            "backend/app/main.py",
            "backend/app/models_user.py",
            "backend/app/models_item.py",
            "frontend/src/components/Button.tsx",
            "frontend/src/App.tsx",
        ]);
        let groups = source_groups(project, "structure:cmVwb3NpdG9yeQ", &list).unwrap();
        let leaked: Vec<&'static [u8]> = list
            .iter()
            .map(|p| &*Box::leak(p.clone().into_boxed_slice()))
            .collect();
        fixtures.push((groups.entities, groups.relations, leaked));
        for (entities, relations, files) in fixtures {
            let (mut now, mut before) = (entities.clone(), entities);
            count_files(&mut now, &relations, &files);
            legacy_count_files(&mut before, &relations, &files);
            assert_eq!(now, before);
            let all: Vec<&Entity> = now.iter().collect();
            let ownership = Ownership::new(&all, &relations);
            for (index, entity) in now.iter().enumerate() {
                let listed: Vec<&[u8]> = files
                    .iter()
                    .copied()
                    .filter(|f| {
                        ownership
                            .owner_of(f)
                            .is_some_and(|owner| ownership.chain(owner).contains(&index))
                    })
                    .collect();
                if entity.kind == EntityKind::SourceGroup {
                    assert_eq!(
                        Some(listed.len() as u64),
                        entity.file_count,
                        "{}",
                        entity.id
                    );
                    assert_eq!(
                        Some(listed.iter().filter(|f| analyzable(f)).count() as u64),
                        entity.source_file_count,
                        "{}",
                        entity.id
                    );
                }
            }
        }
        // The hand-made fixture's expectations, spelled out.
        let (mut entities, relations, files) = ownership_fixture();
        count_files(&mut entities, &relations, &files);
        let counts: BTreeMap<&str, u64> = entities
            .iter()
            .filter_map(|e| Some((e.id.as_str(), e.file_count?)))
            .collect();
        assert_eq!(counts["structure:root"], 1, "setup.py goes to the package");
        // a/one.py, a/bb/five.py, and the package's files through `a` → `pkg`.
        assert_eq!(counts["structure:a"], 7);
        assert_eq!(
            counts["structure:ab"], 2,
            "c's files; the package owns a/b's"
        );
        assert_eq!(counts["structure:abc"], 2);
        assert_eq!((counts["structure:x"], counts["structure:y"]), (2, 1));
        // A containment cycle (never valid in a publication) still ends.
        let all: Vec<&Entity> = entities.iter().collect();
        let cycle = [
            contains("structure:x", "structure:y"),
            contains("structure:y", "structure:x"),
        ];
        let ownership = Ownership::new(&all, &cycle);
        assert!(ownership.chain(6).len() <= entities.len() + 1);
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
