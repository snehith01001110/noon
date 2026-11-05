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
use super::text::{decode_path, encode_path, redact};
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

/// `Dockerfile`, `Dockerfile.<variant>`, `<x>.Dockerfile` or `Containerfile`. A
/// `Dockerfile.<variant>` whose variant is a source or text extension is that
/// kind of file (`dockerfile.rs` is Rust, `Dockerfile.md` is a document), not a
/// Dockerfile (MR2).
pub fn is_dockerfile(path: &[u8]) -> bool {
    let name = file_name(path).to_ascii_lowercase();
    name == b"dockerfile"
        || name == b"containerfile"
        || name.ends_with(b".dockerfile")
        || name
            .strip_prefix(b"dockerfile.")
            .is_some_and(|variant| !is_source_or_text_extension(variant))
}

/// Extensions of source code, scripts, documents and data files (lowercase):
/// text a Dockerfile copies, a wider set than `atlas_syntax::filetypes`.
fn is_source_or_text_extension(extension: &[u8]) -> bool {
    matches!(
        extension,
        b"rs"
            | b"py"
            | b"pyi"
            | b"swift"
            | b"go"
            | b"js"
            | b"mjs"
            | b"cjs"
            | b"jsx"
            | b"ts"
            | b"mts"
            | b"cts"
            | b"tsx"
            | b"java"
            | b"kt"
            | b"kts"
            | b"rb"
            | b"php"
            | b"c"
            | b"h"
            | b"cc"
            | b"cpp"
            | b"hpp"
            | b"cs"
            | b"sh"
            | b"bash"
            | b"zsh"
            | b"md"
            | b"txt"
            | b"rst"
            | b"json"
            | b"jsonc"
            | b"yaml"
            | b"yml"
            | b"toml"
            | b"xml"
            | b"html"
            | b"css"
            | b"lock"
            | b"log"
    )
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

/// Application and library entities by owned path (the byte-smallest ID when
/// two own the same path), for lookups that cost a path's depth, not the number
/// of packages.
struct Packages<'k> {
    by_path: BTreeMap<Vec<u8>, &'k Entity>,
}

impl<'k> Packages<'k> {
    fn new(known: &'k [Entity]) -> Self {
        let mut by_path: BTreeMap<Vec<u8>, &'k Entity> = BTreeMap::new();
        for entity in known
            .iter()
            .filter(|e| matches!(e.kind, EntityKind::Application | EntityKind::Library))
        {
            for path in &entity.owned_paths {
                if let Ok(raw) = decode_path(path, true) {
                    let slot = by_path.entry(raw).or_insert(entity);
                    if entity.id < slot.id {
                        *slot = entity;
                    }
                }
            }
        }
        Packages { by_path }
    }

    /// The package owning `path`: its deepest owned prefix.
    fn owner(&self, path: &[u8]) -> Option<&'k Entity> {
        let mut at = path;
        loop {
            if let Some(entity) = self.by_path.get(at) {
                return Some(entity);
            }
            if at.is_empty() {
                return None;
            }
            at = match at.iter().rposition(|b| *b == b'/') {
                Some(i) => &at[..i],
                None => b"",
            };
        }
    }

    /// Packages owning a path strictly inside `path`, at most `limit`.
    fn inside(&self, path: &[u8], limit: usize) -> Vec<(&[u8], &'k Entity)> {
        let prefix = if path.is_empty() {
            Vec::new()
        } else {
            [path, b"/"].concat()
        };
        self.by_path
            .range(prefix.clone()..)
            .take_while(|(owned, _)| owned.starts_with(&prefix))
            .filter(|(owned, _)| !owned.is_empty())
            .take(limit)
            .map(|(owned, entity)| (owned.as_slice(), *entity))
            .collect()
    }
}

/// Files `.dockerignore` checks per package, and distinct copy sources per image.
const MAX_CHECKED_FILES: usize = 64;
/// Entries walked looking for those files (others' included).
const MAX_VISITED_FILES: usize = 4_096;
const MAX_SOURCES: usize = 4_096;

/// The leading words of a command that name what runs: the program, and a
/// script or path right after it (`node server.js`). Options, values and
/// anything else are never published (they may be secrets).
fn program(words: &[String]) -> String {
    let plain = |w: &str| {
        !w.is_empty()
            && w.len() <= 64
            && !w.starts_with('-')
            && w.chars()
                .all(|c| c.is_ascii_alphanumeric() || "._/+-".contains(c))
    };
    let mut out: Vec<&str> = Vec::new();
    if let Some(first) = words.first().filter(|w| plain(w)) {
        out.push(first);
        // A path, or a script by its extension: never another value.
        let script = |w: &str| {
            w.contains('/')
                || [
                    ".js", ".mjs", ".cjs", ".ts", ".py", ".rb", ".sh", ".jar", ".php", ".pl",
                ]
                .iter()
                .any(|e| w.ends_with(e))
        };
        if let Some(second) = words.get(1).filter(|w| plain(w) && script(w)) {
            out.push(second);
        }
    }
    out.join(" ")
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
            // actions, `.gitpod.Dockerfile`) and test images aren't the
            // project's images.
            || path.split(|b| *b == b'/').any(|p| {
                p.starts_with(b".")
                    || matches!(
                        p,
                        b"node_modules" | b"vendor" | b"third_party" | b"test" | b"tests" | b"testdata" | b"e2e"
                    )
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
        // and the paths no package owns, which the image owns. `.dockerignore`
        // is `<Dockerfile>.dockerignore`, or else the context's.
        let ignore_files = [
            [path.as_slice(), b".dockerignore"].concat(),
            join(&dir, b".dockerignore"),
        ];
        let ignore_file = ignore_files
            .iter()
            .find(|p| listed(inventory, p) == Some(false));
        let rules = ignore_file
            .and_then(|p| inventory.kept.get(p))
            .map(|s| dockerfile::ignore_rules(s))
            .unwrap_or_default();
        // An ignore file that wasn't read could exclude anything: link nothing.
        let rules_known = ignore_file.is_none_or(|p| inventory.kept.contains_key(p));
        let relative = |repo: &[u8]| -> Vec<u8> {
            if dir.is_empty() {
                repo.to_vec()
            } else {
                repo.strip_prefix(dir.as_slice())
                    .map(|r| r.strip_prefix(b"/").unwrap_or(r).to_vec())
                    .unwrap_or_default()
            }
        };
        // Whether a file under `under` that `belongs` survives the ignore rules
        // (checking at most 64 such files).
        let survives =
            |under: &[u8], belongs: &dyn Fn(&[u8]) -> bool, ignore_work: &mut u64| -> bool {
                if rules.is_empty() {
                    return true;
                }
                let prefix = if under.is_empty() {
                    Vec::new()
                } else {
                    [under, b"/"].concat()
                };
                let start = inventory
                    .entries
                    .partition_point(|e| e.path.as_slice() < under);
                // Every entry visited counts, a nested package's too.
                let mut visited = 0;
                let mut checked = 0;
                for entry in inventory.entries[start..]
                    .iter()
                    .take_while(|e| e.path.as_slice() == under || e.path.starts_with(&prefix))
                {
                    visited += 1;
                    if visited > MAX_VISITED_FILES {
                        return false;
                    }
                    if !belongs(&entry.path) {
                        continue;
                    }
                    checked += 1;
                    if checked > MAX_CHECKED_FILES {
                        return false;
                    }
                    let kept =
                        dockerfile::ignored_within(&rules, &relative(&entry.path), &mut |work| {
                            *ignore_work = ignore_work.saturating_add(work);
                            *ignore_work <= MAX_IGNORE_WORK
                        });
                    // Matching work ran out: claim nothing through it.
                    if kept == Some(false) {
                        return true;
                    }
                    if kept.is_none() {
                        return false;
                    }
                }
                false
            };
        let stages = reachable(&parsed, built_stage);
        let mut owned: BTreeSet<Vec<u8>> = BTreeSet::from([path.clone()]);
        // package ID → (copying stage, image path, the COPY's offset, a folder)
        let mut claimed: BTreeMap<String, (usize, Option<String>, usize, bool)> = BTreeMap::new();
        let mut packaged_cut = false;
        let mut missing = 0usize;
        let mut seen: BTreeSet<Vec<u8>> = BTreeSet::new();
        let mut sources_cut = false;
        'stages: for &index in &stages {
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
                    // Each distinct source once.
                    if !seen.insert(repo.clone()) {
                        continue;
                    }
                    if seen.len() > MAX_SOURCES {
                        sources_cut = true;
                        break 'stages;
                    }
                    // Outside the Dockerfile's folder, or not in the repository
                    // there: the build may use another context, so nothing is
                    // claimed through it.
                    let within = dir.is_empty()
                        || repo == dir
                        || (repo.len() > dir.len()
                            && repo.starts_with(&dir)
                            && repo[dir.len()] == b'/');
                    let Some(folder) = listed(inventory, &repo).filter(|_| within) else {
                        missing += 1;
                        continue;
                    };
                    let inside = relative(&repo);
                    let excluded = !rules_known
                        || (!rules.is_empty()
                            && !inside.is_empty()
                            && dockerfile::ignored_within(&rules, &inside, &mut |work| {
                                ignore_work = ignore_work.saturating_add(work);
                                ignore_work <= MAX_IGNORE_WORK
                            })
                            .unwrap_or(true));
                    if excluded {
                        continue;
                    }
                    // The package owning the copied path, and those inside it,
                    // each when one of its own files is copied.
                    let mut holders: Vec<&Entity> = Vec::new();
                    let inner = packages.inside(&repo, MAX_PACKAGED + 1);
                    if let Some(owner) = packages.owner(&repo) {
                        let belongs =
                            |file: &[u8]| packages.owner(file).is_some_and(|o| o.id == owner.id);
                        if survives(&repo, &belongs, &mut ignore_work) {
                            holders.push(owner);
                        }
                    }
                    for (owned_path, package) in &inner {
                        let belongs =
                            |file: &[u8]| packages.owner(file).is_some_and(|o| o.id == package.id);
                        if survives(owned_path, &belongs, &mut ignore_work) {
                            holders.push(package);
                        }
                    }
                    if inner.len() > MAX_PACKAGED {
                        packaged_cut = true;
                    }
                    if holders.is_empty() {
                        if !repo.is_empty()
                            && owned.len() < MAX_OWNED
                            && inner.is_empty()
                            && packages.owner(&repo).is_none()
                        {
                            owned.insert(repo);
                        }
                        continue;
                    }
                    for package in holders {
                        if claimed.len() >= MAX_PACKAGED && !claimed.contains_key(&package.id) {
                            packaged_cut = true;
                            continue;
                        }
                        // A copied folder labels the link better than a single file;
                        // an unresolved WORKDIR leaves it unlabelled.
                        let better = claimed
                            .get(&package.id)
                            .is_none_or(|(_, _, _, was_folder)| folder && !was_folder);
                        if better {
                            claimed.insert(
                                package.id.clone(),
                                (index, copy.destination.clone(), copy.at, folder),
                            );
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
            // A budget cut leaves no empty context behind.
            b.out.contexts.retain(|c| c.id != context);
            continue;
        }
        declared += 1;
        b.occurrence(&image, &context);
        // Docker's rule: an ENTRYPOINT resets a CMD inherited from a base.
        let entrypoint_at = chain
            .iter()
            .position(|i| parsed.stages[*i].entrypoint.is_some());
        let command_at = chain
            .iter()
            .position(|i| parsed.stages[*i].command.is_some());
        let entrypoint = entrypoint_at
            .and_then(|at| parsed.stages[chain[at]].entrypoint.clone())
            .unwrap_or_default();
        let command = command_at
            .filter(|at| entrypoint_at.is_none_or(|e| *at <= e))
            .and_then(|at| parsed.stages[chain[at]].command.clone())
            .unwrap_or_default();
        let runs = redact(&program(&[entrypoint, command].concat()));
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
        if sources_cut {
            b.note_about(
                ADAPTER,
                "analysis_budget",
                format!("This image copies more than {MAX_SOURCES} distinct sources; the rest aren't linked."),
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
                    label: label.map(|l| text(&l, 256, "image path")),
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
            stamps_sha256: String::new(),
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
            Some("Docker image · runs solo-data"),
            "options are never published"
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
    fn a_dockerfile_name_is_the_docker_convention_not_a_source_file() {
        for path in [
            "Dockerfile",
            "deploy/Dockerfile.prod",
            "DOCKERFILE.dev",
            "images/app.Dockerfile",
            "Containerfile",
        ] {
            assert!(is_dockerfile(path.as_bytes()), "{path}");
        }
        // MR2: Atlas's own `Runtime/src/architecture/dockerfile.rs` was read as a
        // Dockerfile, and its `from = …` statement as a FROM.
        for path in [
            "Runtime/src/architecture/dockerfile.rs",
            "docs/Dockerfile.md",
            "tools/dockerfile.py",
            "Dockerfile.json",
            "Dockerfile.txt",
            "dockerfiles.txt",
            "src/dockerfile_test.go",
        ] {
            assert!(!is_dockerfile(path.as_bytes()), "{path}");
        }
    }

    #[test]
    fn a_source_file_named_like_a_dockerfile_is_no_image() {
        // The parser module of the Dockerfile adapter itself, and a document.
        let files = [
            (
                "src/dockerfile.rs",
                "pub fn parse() {\n    let mut from = None;\n    from = Some(value.to_owned());\n    COPY_LIMIT;\n}\n",
            ),
            ("docs/Dockerfile.md", "FROM here on, the build.\n"),
            ("src/lib.rs", ""),
        ];
        let out = declarations(
            &inventory(&files),
            ROOMY,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &known(),
        );
        assert!(out.contexts.is_empty(), "{:?}", out.contexts);
        assert!(out.entities.is_empty(), "{:?}", out.entities);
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

    #[test]
    fn command_arguments_never_reach_the_detail() {
        let cases = [
            (
                "CMD [\"redis-server\", \"--requirepass\", \"s3cr3tvalue\"]",
                "Docker image · runs redis-server",
            ),
            (
                "ENTRYPOINT [\"app\", \"--token\", \"tok_abcdef123\", \"-p\", \"hunter2\"]",
                "Docker image · runs app",
            ),
            (
                "CMD curl -H 'Authorization: Bearer abcXYZ123' http://x",
                "Docker image · runs curl",
            ),
            (
                "CMD [\"node\", \"server.js\", \"--key=abc\"]",
                "Docker image · runs node server.js",
            ),
            (
                "CMD [\"mysqld\", \"p4ss.w0rd\"]",
                "Docker image · runs mysqld",
            ),
            // An ENTRYPOINT resets the CMD inherited from a base stage.
            (
                "CMD [\"inherited\"]\nFROM base AS final\nENTRYPOINT [\"own\"]",
                "Docker image · runs own",
            ),
        ];
        for (tail, detail) in cases {
            let dockerfile = format!("FROM alpine AS base\n{tail}\n");
            let out = declarations(
                &inventory(&[("Dockerfile", &dockerfile)]),
                ROOMY,
                &BTreeSet::new(),
                &BTreeSet::new(),
                &known(),
            );
            let image = out
                .entities
                .iter()
                .find(|e| e.kind == EntityKind::Application)
                .unwrap();
            assert_eq!(image.detail.as_deref(), Some(detail), "{tail}");
        }
    }

    #[test]
    fn copies_respect_the_build_context_and_its_ignore_files() {
        let known = vec![
            entity("structure:root", EntityKind::Repository, "shop", &[""]),
            entity("npm:api", EntityKind::Application, "api", &["svc/api"]),
            entity("npm:web", EntityKind::Application, "web", &["svc/web"]),
            entity("npm:shared", EntityKind::Library, "shared", &["shared"]),
        ];
        let links = |files: &[(&str, &str)]| -> Vec<String> {
            let out = declarations(
                &inventory(files),
                ROOMY,
                &BTreeSet::new(),
                &BTreeSet::new(),
                &known,
            );
            let mut targets: Vec<String> = out
                .relations
                .iter()
                .filter(|r| r.family == Family::Packages)
                .map(|r| r.target.clone())
                .collect();
            targets.sort();
            targets
        };
        let tree = [
            ("svc/api/index.js", "x"),
            ("svc/web/index.js", "x"),
            ("shared/index.js", "x"),
        ];
        // `.dockerignore` of `*` then `!api`: only api is in the context.
        let mut files = tree.to_vec();
        files.extend([
            ("svc/Dockerfile", "FROM node\nCOPY . .\n"),
            ("svc/.dockerignore", "*\n!api\n"),
        ]);
        assert_eq!(links(&files), ["npm:api"]);
        // `../shared` is outside the Dockerfile's folder.
        let mut files = tree.to_vec();
        files.push((
            "svc/Dockerfile",
            "FROM node\nCOPY ../shared /shared\nCOPY web /web\n",
        ));
        assert_eq!(links(&files), ["npm:web"]);
        // A per-Dockerfile ignore file is `<Dockerfile>.dockerignore`.
        let mut files = tree.to_vec();
        files.extend([
            ("svc/Dockerfile", "FROM node\nCOPY . .\n"),
            ("svc/Dockerfile.dockerignore", "web\n"),
        ]);
        assert_eq!(links(&files), ["npm:api"]);
    }

    #[test]
    fn many_packages_and_sources_stay_fast() {
        // The review's shape: 2,000 packages and a 1 MiB Dockerfile of copies.
        let mut known = vec![entity(
            "structure:root",
            EntityKind::Repository,
            "big",
            &[""],
        )];
        let mut files: Vec<(String, String)> = Vec::new();
        for i in 0..2_000 {
            known.push(entity(
                &format!("npm:p{i}"),
                EntityKind::Library,
                &format!("p{i}"),
                &[&format!("p/{i}")],
            ));
            files.push((format!("p/{i}/index.js"), "x".into()));
        }
        // 2,000 instructions of 250 sources each (under the reader's 10,000
        // instructions), cycling through every package, plus the whole context.
        let mut dockerfile = String::from("FROM node\nCOPY . . /all/\n");
        for line in 0..2_000 {
            dockerfile.push_str("COPY ");
            for j in 0..250 {
                dockerfile.push_str(&format!("p/{} ", (line * 250 + j) % 2_000));
            }
            dockerfile.push_str("/x/\n");
        }
        files.push(("Dockerfile".into(), dockerfile.clone()));
        files.push(("Dockerfile.other".into(), dockerfile));
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(a, b)| (a.as_str(), b.as_str()))
            .collect();
        let started = std::time::Instant::now();
        let out = declarations(
            &inventory(&refs),
            ROOMY,
            &BTreeSet::new(),
            &BTreeSet::new(),
            &known,
        );
        assert!(
            started.elapsed() < std::time::Duration::from_secs(20),
            "{:?}",
            started.elapsed()
        );
        let links = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Packages)
            .count();
        assert_eq!(links, 2 * MAX_PACKAGED);
        assert!(out.notes[ADAPTER]
            .iter()
            .any(|n| n.code == "analysis_budget"));
    }
}
