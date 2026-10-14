//! SM25: a Dockerfile that no Compose service builds, and that isn't in a
//! Skaffold artifact's build context, is still an image. Each forms a
//! `dockerfile` context in which the image is an `application` homed there:
//! - named by the built stage's literal `LABEL org.opencontainers.image.title`,
//!   or else after its folder (the repository at the root);
//! - owning the Dockerfile, plus each path it copies that no package owns;
//! - with its `ENTRYPOINT` and `CMD` as the detail, and its external base image
//!   as the reference.
//!
//! The stages the build reaches (through `FROM` and `COPY --from`) are components
//! under it. `COPY --from` between them is `packages`, labelled with the image
//! path, as for Compose builds (SM10.2). A stage that copies a package's files
//! from the build context (the Dockerfile's folder) `packages` that package,
//! labelled with the image path; `.dockerignore` is honored. `RUN` is opaque and
//! noted. Nothing is built or run.
use super::compose::repo_path;
use super::dockerfile::{self, Dockerfile};
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{
    b64, join, parent_dir, record_id, text, Budget, Builder, Declarations, Placement,
};
use super::text::{decode_path, encode_path, owns, redact};
use std::collections::{BTreeMap, BTreeSet};

pub const ADAPTER: &str = "docker_image";
pub const VERSION: u64 = 1;
/// Standalone images per run; packages one image claims; paths it owns.
const MAX_IMAGES: usize = 256;
const MAX_PACKAGED: usize = 64;
const MAX_OWNED: usize = 64;
/// `.dockerignore` matching work per run (pattern bytes × path bytes × depth).
const MAX_IGNORE_WORK: u64 = 64 * 1024 * 1024;

fn file_name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

/// `Dockerfile`, `Dockerfile.<x>`, `<x>.Dockerfile` or `Containerfile`.
pub fn is_dockerfile(path: &[u8]) -> bool {
    let name = file_name(path).to_ascii_lowercase();
    name == b"dockerfile"
        || name == b"containerfile"
        || name.starts_with(b"dockerfile.")
        || name.ends_with(b".dockerfile")
}

/// The line holding byte `at`, for citations.
fn line_at(source: &[u8], at: usize) -> Option<(usize, usize)> {
    let at = at.min(source.len());
    let start = source[..at]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |i| i + 1);
    let end = source[at..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |i| at + i);
    let end = if source[..end].ends_with(b"\r") {
        end - 1
    } else {
        end
    };
    (end > start).then_some((start, end))
}

/// The stages the built stage reaches through `FROM` and `COPY --from`.
fn reachable(parsed: &Dockerfile, built: usize) -> BTreeSet<usize> {
    let mut seen = BTreeSet::new();
    let mut pending = vec![built];
    while let Some(index) = pending.pop() {
        if !seen.insert(index) {
            continue;
        }
        let stage = &parsed.stages[index];
        let references = std::iter::once(stage.base.as_str())
            .chain(stage.copies.iter().filter_map(|c| c.from.as_deref()));
        for reference in references {
            if let Some(earlier) = parsed.stage_before(reference, index) {
                pending.push(earlier);
            }
        }
    }
    seen
}

/// The built stage and the earlier stages it is built `FROM`, nearest first.
fn base_chain(parsed: &Dockerfile, built: usize) -> Vec<usize> {
    let mut chain = vec![built];
    while chain.len() <= 64 {
        let last = *chain.last().expect("non-empty");
        match parsed.stage_before(&parsed.stages[last].base, last) {
            Some(earlier) if !chain.contains(&earlier) => chain.push(earlier),
            _ => break,
        }
    }
    chain
}

/// Whether the inventory lists `path` as a file (false) or a folder (true), or
/// not at all (None). Entries are sorted by path.
fn listed(inventory: &Inventory, path: &[u8]) -> Option<bool> {
    let entries = &inventory.entries;
    if path.is_empty() {
        return (!entries.is_empty()).then_some(true);
    }
    if entries
        .binary_search_by(|e| e.path.as_slice().cmp(path))
        .is_ok()
    {
        return Some(false);
    }
    let prefix = [path, b"/"].concat();
    let at = entries.partition_point(|e| e.path.as_slice() < prefix.as_slice());
    entries
        .get(at)
        .is_some_and(|e| e.path.starts_with(&prefix))
        .then_some(true)
}

/// Application and library entities with their decoded owned paths.
struct Packages<'k> {
    owned: Vec<(Vec<u8>, &'k Entity)>,
}

impl<'k> Packages<'k> {
    fn new(known: &'k [Entity]) -> Self {
        let mut owned = Vec::new();
        for entity in known
            .iter()
            .filter(|e| matches!(e.kind, EntityKind::Application | EntityKind::Library))
        {
            for path in &entity.owned_paths {
                if let Ok(raw) = decode_path(path, true) {
                    owned.push((raw, entity));
                }
            }
        }
        // Longest first: the first owner found is the deepest.
        owned.sort_by(|a, b| b.0.len().cmp(&a.0.len()).then(a.1.id.cmp(&b.1.id)));
        Packages { owned }
    }

    /// The package that owns `path` (its deepest owned prefix), and those owning
    /// a path strictly inside it, in ID order.
    fn copied(&self, path: &[u8]) -> Vec<&'k Entity> {
        let mut found: BTreeMap<&str, &'k Entity> = BTreeMap::new();
        if let Some((_, owner)) = self.owned.iter().find(|(raw, _)| owns(raw, path)) {
            found.insert(owner.id.as_str(), owner);
        }
        for (raw, entity) in &self.owned {
            if raw.len() > path.len() && owns(path, raw) {
                found.insert(entity.id.as_str(), entity);
            }
        }
        found.into_values().collect()
    }
}

/// Builds the standalone images. `built` holds the Dockerfiles Compose services
/// build, `image_dirs` the Skaffold artifacts' build contexts, and `known` the
/// structure tier's entities (for the packages an image copies).
pub fn declarations(
    inventory: &Inventory,
    budget: Budget,
    built: &BTreeSet<Vec<u8>>,
    image_dirs: &BTreeSet<Vec<u8>>,
    known: &[Entity],
) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    let packages = Packages::new(known);
    let repository = known
        .iter()
        .find(|e| e.kind == EntityKind::Repository)
        .map_or_else(|| "image".to_owned(), |e| e.name.clone());
    let mut declared = 0u64;
    let mut related = 0u64;
    let mut images = 0usize;
    let mut ignore_work = 0u64;
    for entry in &inventory.entries {
        let path = &entry.path;
        if !matches!(entry.kind, Kind::Regular { .. })
            || !is_dockerfile(path)
            || built.contains(path)
            || image_dirs.contains(&parent_dir(path))
            // Dev environments (`.devcontainer`, `.codesandbox`, `.github`
            // actions, `.gitpod.Dockerfile`) aren't the project's images.
            || path.split(|b| *b == b'/').any(|p| {
                p.starts_with(b".") || matches!(p, b"node_modules" | b"vendor" | b"third_party")
            })
        {
            continue;
        }
        if images >= MAX_IMAGES {
            b.note(
                ADAPTER,
                "analysis_budget",
                format!("Only the first {MAX_IMAGES} standalone Dockerfiles are shown."),
                Some(path),
            );
            break;
        }
        let Some(source) = inventory.kept.get(path) else {
            b.note(
                ADAPTER,
                "excluded_input",
                "This Dockerfile wasn't read (it is over the analysis budget or too large), so its image isn't shown.".into(),
                Some(path),
            );
            continue;
        };
        let parsed = match dockerfile::parse(source) {
            Ok(parsed) => parsed,
            Err(failure) => {
                b.note(
                    ADAPTER,
                    "unsupported_construct",
                    format!(
                        "This Dockerfile isn't read: {} (line {}).",
                        failure.reason, failure.line
                    ),
                    Some(path),
                );
                continue;
            }
        };
        let Some(built_stage) = parsed.built(None) else {
            continue;
        };
        images += 1;
        let dir = parent_dir(path);
        let chain = base_chain(&parsed, built_stage);
        let title = chain.iter().find_map(|i| parsed.stages[*i].title.clone());
        let folder = dir
            .rsplit(|b| *b == b'/')
            .next()
            .filter(|n| !n.is_empty())
            .map(|n| String::from_utf8_lossy(n).into_owned());
        let name = title.or(folder).unwrap_or_else(|| repository.clone());
        let context = record_id(ADAPTER, format!("context:{}", b64(path)));
        if !b.context(
            ADAPTER,
            Context {
                id: context.clone(),
                kind: ContextKind::Dockerfile,
                name: text(&String::from_utf8_lossy(path), 256, "Dockerfile"),
                adapter: ADAPTER.into(),
                inputs: vec![encode_path(path)],
                is_default: false,
                profiles: Vec::new(),
                parent_id: None,
                instantiated_by: None,
            },
        ) {
            continue;
        }
        // What the stages copy from the build context: the packages it holds,
        // and the paths no package owns, which the image owns.
        let rules = [join(path, b".dockerignore"), join(&dir, b".dockerignore")]
            .iter()
            .find_map(|p| inventory.kept.get(p))
            .map(|s| dockerfile::ignore_rules(s))
            .unwrap_or_default();
        let stages = reachable(&parsed, built_stage);
        let mut owned: BTreeSet<Vec<u8>> = BTreeSet::from([path.clone()]);
        // package ID → (copying stage, image path, the COPY's offset, a folder)
        let mut claimed: BTreeMap<String, (usize, String, usize, bool)> = BTreeMap::new();
        let mut packaged_cut = false;
        let mut missing = 0usize;
        for &index in &stages {
            for copy in parsed.stages[index]
                .copies
                .iter()
                .filter(|c| c.from.is_none() && !c.add)
            {
                for source_path in &copy.sources {
                    if source_path.contains(['*', '?', '[']) {
                        continue;
                    }
                    let Some(repo) = repo_path(&dir, source_path) else {
                        continue;
                    };
                    // Not in the Dockerfile's folder: the build may use another
                    // context, so nothing is claimed through it.
                    let Some(folder) = listed(inventory, &repo) else {
                        missing += 1;
                        continue;
                    };
                    let inside = repo
                        .strip_prefix(dir.as_slice())
                        .map(|r| r.strip_prefix(b"/").unwrap_or(r).to_vec());
                    let excluded = match inside {
                        Some(inside) if !rules.is_empty() && !inside.is_empty() => {
                            dockerfile::ignored_within(&rules, &inside, &mut |work| {
                                ignore_work = ignore_work.saturating_add(work);
                                ignore_work <= MAX_IGNORE_WORK
                            })
                            // Matching work ran out: claim nothing through it.
                            .unwrap_or(true)
                        }
                        _ => false,
                    };
                    if excluded {
                        continue;
                    }
                    let holders = packages.copied(&repo);
                    if holders.is_empty() {
                        if !repo.is_empty() && owned.len() < MAX_OWNED {
                            owned.insert(repo);
                        }
                        continue;
                    }
                    for package in holders {
                        if claimed.len() >= MAX_PACKAGED && !claimed.contains_key(&package.id) {
                            packaged_cut = true;
                            continue;
                        }
                        let label = copy
                            .destination
                            .clone()
                            .unwrap_or_else(|| source_path.clone());
                        // A copied folder labels the link better than a single file.
                        let better = claimed
                            .get(&package.id)
                            .is_none_or(|(_, _, _, was_folder)| folder && !was_folder);
                        if better {
                            claimed.insert(package.id.clone(), (index, label, copy.at, folder));
                        }
                    }
                }
            }
        }
        let image = record_id(ADAPTER, format!("image:{}", b64(path)));
        let built_at = parsed.stages[built_stage].at;
        let owned: Vec<String> = owned.iter().map(|p| encode_path(p)).collect();
        if !b.entity(
            ADAPTER,
            image.clone(),
            EntityKind::Application,
            text(&name, 256, "image"),
            owned,
            (path, line_at(source, built_at)),
            Some(context.clone()),
            None,
        ) {
            continue;
        }
        declared += 1;
        b.occurrence(&image, &context);
        let entrypoint = chain
            .iter()
            .find_map(|i| parsed.stages[*i].entrypoint.clone())
            .unwrap_or_default();
        let command = chain
            .iter()
            .find_map(|i| parsed.stages[*i].command.clone())
            .unwrap_or_default();
        let runs = redact([entrypoint, command].concat().join(" ").trim());
        let detail = if runs.is_empty() {
            "Docker image".to_owned()
        } else {
            format!("Docker image · runs {runs}")
        };
        b.detail(&image, &detail);
        let base = &parsed.stages[*chain.last().expect("non-empty")].base;
        let reference = text(base, 256, "");
        if !reference.is_empty() && !base.contains('$') {
            b.update(&image, |e| e.reference = Some(reference));
        }
        // The earlier stages, as components under the image.
        let mut entity_of: BTreeMap<usize, String> = BTreeMap::from([(built_stage, image.clone())]);
        for &index in stages.iter().filter(|i| **i != built_stage) {
            let stage = &parsed.stages[index];
            let stage_name = stage
                .name
                .clone()
                .unwrap_or_else(|| format!("stage {index}"));
            let id = record_id(
                ADAPTER,
                format!("stage:{}:{}", b64(path), b64(stage_name.as_bytes())),
            );
            if !b.entity(
                ADAPTER,
                id.clone(),
                EntityKind::Component,
                text(&stage_name, 256, "stage"),
                Vec::new(),
                (path, line_at(source, stage.at)),
                Some(context.clone()),
                None,
            ) {
                continue;
            }
            declared += 1;
            b.detail(&id, "Dockerfile stage");
            if parsed.stage_before(&stage.base, index).is_none() && !stage.base.contains('$') {
                let reference = text(&stage.base, 256, "");
                if !reference.is_empty() {
                    b.update(&id, |e| e.reference = Some(reference));
                }
            }
            if b.relation(ADAPTER, Family::Contains, &image, &id, None, Vec::new()) {
                related += 1;
            }
            b.occurrence_under(&id, &context, Some(&image));
            entity_of.insert(index, id);
        }
        let display = String::from_utf8_lossy(path).into_owned();
        for (&index, entity) in &entity_of {
            let stage = &parsed.stages[index];
            if !stage.runs.is_empty() {
                let which = match &stage.name {
                    Some(name) => format!("stage {name}"),
                    None => format!("unnamed stage {index}"),
                };
                b.note_about(
                    ADAPTER,
                    "scripted_build_unresolved",
                    format!(
                        "RUN in {which} of {display} is opaque; what it writes is not inferred."
                    ),
                    Some(path),
                    entity,
                );
            }
            // `COPY --from` an earlier stage: the copying stage packages it.
            for copy in &stage.copies {
                let Some(earlier) = copy
                    .from
                    .as_deref()
                    .and_then(|from| parsed.stage_before(from, index))
                else {
                    continue;
                };
                let Some(target) = entity_of.get(&earlier) else {
                    continue;
                };
                let label = copy.destination.clone();
                if b.relation_with(
                    ADAPTER,
                    Family::Packages,
                    entity,
                    target,
                    vec![(
                        (path.as_slice(), line_at(source, copy.at)),
                        Some("copied from the stage".into()),
                    )],
                    Placement {
                        context: Some(context.clone()),
                        label: label.map(|l| text(&l, 256, "image path")),
                        protocol: None,
                    },
                    Vec::new(),
                ) {
                    related += 1;
                }
            }
        }
        if missing > 0 {
            b.note_about(
                ADAPTER,
                "unresolved_reference",
                format!(
                    "{missing} COPY source{} of {display} {} in the repository under its folder, the default build context (built output, or another context), so {} linked.",
                    if missing == 1 { "" } else { "s" },
                    if missing == 1 { "isn't" } else { "aren't" },
                    if missing == 1 { "it isn't" } else { "they aren't" },
                ),
                Some(path),
                &image,
            );
        }
        for (package, (index, label, at, _)) in claimed {
            let source_entity = entity_of.get(&index).unwrap_or(&image).clone();
            if b.relation_with(
                ADAPTER,
                Family::Packages,
                &source_entity,
                &package,
                vec![(
                    (path.as_slice(), line_at(source, at)),
                    Some("copied into the image".into()),
                )],
                Placement {
                    context: Some(context.clone()),
                    label: Some(text(&label, 256, "image path")),
                    protocol: None,
                },
                Vec::new(),
            ) {
                related += 1;
            }
        }
        if packaged_cut {
            b.note_about(
                ADAPTER,
                "analysis_budget",
                format!("This image copies more than {MAX_PACKAGED} packages; the first {MAX_PACKAGED} are linked."),
                Some(path),
                &image,
            );
        }
    }
    if declared > 0 || b.out.notes.contains_key(ADAPTER) {
        b.out.counts.insert(ADAPTER, (declared, related));
    }
    b.out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::inventory::{Entry, Stats};

    fn inventory(files: &[(&str, &str)]) -> Inventory {
        let mut files = files.to_vec();
        files.sort();
        Inventory {
            entries: files
                .iter()
                .map(|(path, text)| Entry {
                    path: path.as_bytes().to_vec(),
                    kind: Kind::Regular {
                        digest: [0; 32],
                        size: text.len() as u64,
                        executable: false,
                        oversized: false,
                    },
                })
                .collect(),
            kept: files
                .iter()
                .map(|(path, text)| (path.as_bytes().to_vec(), text.as_bytes().to_vec()))
                .collect(),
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
        bytes: 32 * 1024 * 1024,
    };

    fn entity(id: &str, kind: EntityKind, name: &str, owned: &[&str]) -> Entity {
        Entity {
            id: id.into(),
            kind,
            name: name.into(),
            adapter: id.split(':').next().unwrap().into(),
            owned_paths: owned.iter().map(|p| encode_path(p.as_bytes())).collect(),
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

    const PALOMA: &str = "FROM python:3.12-slim\nWORKDIR /app\nCOPY pyproject.toml README.md uv.lock ./\nCOPY src ./src\nRUN pip install .\nENTRYPOINT [\"solo-data\"]\nCMD [\"--help\"]\n";

    fn known() -> Vec<Entity> {
        vec![
            entity("structure:root", EntityKind::Repository, "solo-data", &[""]),
            entity("python:pkg", EntityKind::Application, "solo-data", &[""]),
        ]
    }

    #[test]
    fn a_standalone_dockerfile_is_an_image_that_packages_the_package_it_copies() {
        let files = [
            ("Dockerfile", PALOMA),
            ("pyproject.toml", "[project]\nname = \"solo-data\"\n"),
            ("README.md", "x"),
            ("uv.lock", "x"),
            ("src/solo/__init__.py", ""),
        ];
        let out = declarations(
            &inventory(&files),
            ROOMY,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &known(),
        );
        assert_eq!(out.contexts.len(), 1);
        assert_eq!(out.contexts[0].kind, ContextKind::Dockerfile);
        let image = &out.entities[0];
        assert_eq!(
            image.name, "solo-data",
            "named after the repository at the root"
        );
        assert_eq!(image.kind, EntityKind::Application);
        assert_eq!(
            image.owned_paths,
            [encode_path(b"Dockerfile")],
            "the package keeps its files"
        );
        assert_eq!(
            image.detail.as_deref(),
            Some("Docker image · runs solo-data --help")
        );
        assert_eq!(image.reference.as_deref(), Some("python:3.12-slim"));
        let packages: Vec<(&str, &str, Option<&str>)> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Packages)
            .map(|r| (r.source.as_str(), r.target.as_str(), r.label.as_deref()))
            .collect();
        assert_eq!(
            packages,
            [(image.id.as_str(), "python:pkg", Some("/app/src"))],
            "a copied folder labels it"
        );
        assert!(out.notes[ADAPTER]
            .iter()
            .any(|n| n.code == "scripted_build_unresolved"));
    }

    #[test]
    fn built_and_skaffold_dockerfiles_are_left_to_their_adapters() {
        let files = [
            ("api/Dockerfile", "FROM scratch\n"),
            ("web/Dockerfile", "FROM scratch\n"),
            ("job/Dockerfile", "FROM scratch\n"),
            (".devcontainer/Dockerfile", "FROM scratch\n"),
            ("examples/demo/.codesandbox/Dockerfile", "FROM scratch\n"),
        ];
        let built = BTreeSet::from([b"api/Dockerfile".to_vec()]);
        let dirs = BTreeSet::from([b"web".to_vec()]);
        let out = declarations(&inventory(&files), ROOMY, &built, &dirs, &known());
        let names: Vec<&str> = out.entities.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, ["job"], "named after its folder");
    }

    #[test]
    fn stages_titles_and_sources_outside_the_folder() {
        let dockerfile = "FROM node:22 AS build\nWORKDIR /src\nCOPY web ./web\nRUN npm run build\n\nFROM nginx:1.27\nLABEL org.opencontainers.image.title=\"Storefront\" version=\"1\"\nCOPY --from=build /src/web/dist /usr/share/nginx/html\nCOPY conf/nginx.conf /etc/nginx/conf.d/default.conf\nCOPY missing ./missing\n";
        let files = [
            ("deploy/Dockerfile", dockerfile),
            ("deploy/web/package.json", "{}"),
            ("deploy/web/index.js", ""),
            ("deploy/conf/nginx.conf", "x"),
        ];
        let known = vec![
            entity("structure:root", EntityKind::Repository, "shop", &[""]),
            entity("npm:web", EntityKind::Application, "web", &["deploy/web"]),
        ];
        let out = declarations(
            &inventory(&files),
            ROOMY,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &known,
        );
        let image = out
            .entities
            .iter()
            .find(|e| e.kind == EntityKind::Application)
            .unwrap();
        assert_eq!(image.name, "Storefront");
        assert_eq!(image.reference.as_deref(), Some("nginx:1.27"));
        // It owns its Dockerfile and the copied file no package owns.
        assert_eq!(
            image.owned_paths,
            [
                encode_path(b"deploy/Dockerfile"),
                encode_path(b"deploy/conf/nginx.conf")
            ]
        );
        let stage = out
            .entities
            .iter()
            .find(|e| e.kind == EntityKind::Component)
            .unwrap();
        assert_eq!(
            (stage.name.as_str(), stage.reference.as_deref()),
            ("build", Some("node:22"))
        );
        let mut links: Vec<(&str, &str, Option<&str>)> = out
            .relations
            .iter()
            .map(|r| (r.source.as_str(), r.target.as_str(), r.label.as_deref()))
            .collect();
        links.sort();
        let mut expected = vec![
            (image.id.as_str(), stage.id.as_str(), None),
            (
                image.id.as_str(),
                stage.id.as_str(),
                Some("/usr/share/nginx/html"),
            ),
            (stage.id.as_str(), "npm:web", Some("/src/web")),
        ];
        expected.sort();
        assert_eq!(links, expected);
        assert!(out.notes[ADAPTER]
            .iter()
            .any(|n| n.code == "unresolved_reference"
                && n.message
                    .starts_with("1 COPY source of deploy/Dockerfile isn't in the repository")));
    }
}
