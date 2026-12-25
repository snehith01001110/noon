//! Authoritative user grouping; discovery and graph caches are reconstructible.
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    time::Instant,
};

pub const SETTINGS: &str =
    "source-groups-v3/python-packages-module-families/supabase-layout/sql/declared-roles-v1";
/// An annotation of a user-created source area, never inferred deployment evidence.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeclaredRole {
    Application,
    Service,
    Module,
    Storage,
    ExternalDependency,
}
#[derive(Serialize)]
pub struct RoleDeclaration {
    pub role: DeclaredRole,
    pub provenance: &'static str,
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Configuration {
    pub revision: String,
    pub areas: BTreeMap<String, String>,
    /// Keys are opaque graph file identities, never display paths.
    pub memberships: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub roles: BTreeMap<String, DeclaredRole>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub swift_semantic: Option<crate::swift_semantic::Snapshot>,
}
#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Edit {
    Create {
        name: String,
    },
    Rename {
        area_id: String,
        name: String,
    },
    Delete {
        area_id: String,
    },
    Assign {
        area_id: Option<String>,
        file_ids: Vec<String>,
    },
    Reset,
    SwiftSemantic {
        snapshot: Option<crate::swift_semantic::Snapshot>,
    },
    Role {
        area_id: String,
        #[serde(deserialize_with = "required_role")]
        role: Option<DeclaredRole>,
    },
}
fn required_role<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<Option<DeclaredRole>, D::Error> {
    Option::<DeclaredRole>::deserialize(deserializer)
}
impl Configuration {
    pub fn empty() -> Self {
        Self {
            revision: "0".into(),
            ..Self::default()
        }
    }
    pub fn read(db: &crate::database::Database, project: &str) -> Result<Self> {
        db.0.query_row("SELECT id FROM projects WHERE id=?1", [project], |r| {
            r.get::<_, String>(0)
        })
        .context("unknown project")?;
        let row: Option<(i64, String)> =
            db.0.query_row(
                "SELECT revision,data FROM graph_configuration WHERE project_id=?1",
                [project],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        match row {
            None => Ok(Self::empty()),
            Some((revision, data)) => {
                if data.len() > 512 * 1024 {
                    bail!("invalid graph configuration exceeds 512 KiB; preserved");
                }
                let mut value: Self = serde_json::from_str(&data)
                    .context("invalid graph configuration; preserved")?;
                value
                    .validate_roles(project)
                    .context("invalid graph role configuration; preserved")?;
                value.revision = revision.to_string();
                Ok(value)
            }
        }
    }
    pub fn edit(
        db: &crate::database::Database,
        project: &str,
        expected: &str,
        edit: Edit,
    ) -> Result<(Self, Option<String>)> {
        let tx = db.0.unchecked_transaction()?;
        let mut config = Self::read(db, project)?;
        if config.revision != expected {
            bail!("Graph configuration changed; reload before saving your edit");
        }
        let area_exists = |id: &str, config: &Self| -> Result<()> {
            if !config.areas.contains_key(id) {
                bail!("unknown logical area");
            }
            Ok(())
        };
        let mut created_area_id = None;
        match edit {
            Edit::Create { name } => {
                validate_name(&name)?;
                let id = format!("logical:{project}:{}", crate::ids::Uuid::new_v4());
                created_area_id = Some(id.clone());
                config.areas.insert(id, name.trim().into());
            }
            Edit::Rename { area_id, name } => {
                area_exists(&area_id, &config)?;
                validate_name(&name)?;
                config.areas.insert(area_id, name.trim().into());
            }
            Edit::Delete { area_id } => {
                area_exists(&area_id, &config)?;
                config.areas.remove(&area_id);
                config.roles.remove(&area_id);
                config.memberships.retain(|_, area| area != &area_id);
            }
            Edit::Assign { area_id, file_ids } => {
                if file_ids.is_empty() || file_ids.len() > 200 {
                    bail!("Select between 1 and 200 files per edit");
                }
                if let Some(id) = &area_id {
                    area_exists(id, &config)?;
                }
                for id in file_ids {
                    file_path(project, &id)?;
                    if let Some(area) = &area_id {
                        config.memberships.insert(id, area.clone());
                    } else {
                        config.memberships.remove(&id);
                    }
                }
            }
            Edit::SwiftSemantic { snapshot } => {
                if let Some(value) = &snapshot {
                    crate::swift_semantic::validate(value, project)?;
                }
                config.swift_semantic = snapshot;
            }
            Edit::Role { area_id, role } => {
                area_exists(&area_id, &config)?;
                validate_user_area(project, &area_id)?;
                if let Some(role) = role {
                    config.roles.insert(area_id, role);
                } else {
                    config.roles.remove(&area_id);
                }
            }
            Edit::Reset => {
                config.areas.clear();
                config.memberships.clear();
                config.roles.clear();
            }
        }
        if config.areas.len() > 500 || config.memberships.len() > 50_000 {
            bail!("Graph configuration limit reached");
        }
        config.validate_roles(project)?;
        let revision = config
            .revision
            .parse::<i64>()?
            .checked_add(1)
            .context("configuration revision exhausted")?;
        config.revision = revision.to_string();
        let data = serde_json::to_string(&config)?;
        if data.len() > 512 * 1024 {
            bail!("Graph configuration exceeds 512 KiB");
        }
        tx.execute("INSERT INTO graph_configuration(project_id,revision,data) VALUES(?1,?2,?3) ON CONFLICT(project_id) DO UPDATE SET revision=excluded.revision,data=excluded.data", params![project,revision,data])?;
        tx.commit()?;
        Ok((config, created_area_id))
    }
    fn validate_roles(&self, project: &str) -> Result<()> {
        if self.roles.len() > 500 {
            bail!("Graph role limit reached");
        }
        for id in self.roles.keys() {
            validate_user_area(project, id)?;
            if !self.areas.contains_key(id) {
                bail!("role references an absent logical area");
            }
        }
        Ok(())
    }
}
fn validate_user_area(project: &str, id: &str) -> Result<()> {
    let suffix = id
        .strip_prefix(&format!("logical:{project}:"))
        .context("role identity is not a user area in this project")?;
    let uuid = crate::ids::Uuid::parse_str(suffix).context("invalid user area identity")?;
    if uuid.to_string() != suffix {
        bail!("invalid user area identity");
    }
    Ok(())
}
fn validate_name(name: &str) -> Result<()> {
    if name.trim().is_empty() || name.len() > 160 || name.chars().any(char::is_control) {
        bail!("Area names must contain 1–160 bytes without control characters");
    }
    Ok(())
}
pub fn file_path(project: &str, id: &str) -> Result<Vec<u8>> {
    let encoded = id
        .strip_prefix(&format!("file:{project}:"))
        .context("file identity belongs to another project")?;
    let raw = URL_SAFE_NO_PAD
        .decode(encoded)
        .context("invalid file identity")?;
    if raw.is_empty()
        || raw.len() > 4096
        || raw.contains(&0)
        || raw
            .split(|b| *b == b'/')
            .any(|part| part.is_empty() || part == b"." || part == b"..")
        || URL_SAFE_NO_PAD.encode(&raw) != encoded
    {
        bail!("invalid relative file identity");
    }
    Ok(raw)
}
#[derive(Clone, Serialize)]
pub struct Group {
    pub id: String,
    pub name: String,
    pub kind: &'static str,
    pub parent_path: Option<String>,
    pub origin: &'static str,
}
/// Inventory evidence only: no builds, manifest evaluation or symlink traversal.
/// Source wrappers, package markers and conventional framework folders establish
/// folder boundaries. Python filename families are explicitly labeled heuristics,
/// not claims of runtime package membership or architectural responsibilities.
pub type Grouping = (BTreeMap<String, Group>, BTreeMap<Vec<u8>, String>);

/// Folders that hold source files in a subfolder, and their bytes, one
/// discovery may count.
pub const MAX_SOURCE_FOLDERS: usize = 16_384;
pub const MAX_SOURCE_FOLDER_BYTES: usize = 8 * 1024 * 1024;

/// How `discover_with` treats inputs past its limits.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Depth {
    /// Fail past 16 MiB of paths, a path 128 deep or the source-folder budget
    /// (the legacy graph).
    Strict,
    /// P0.12, the map: no path or depth limit; with `Some(d)`, only folders at
    /// most `d + 1` deep form boundaries and only those at most `d` deep are
    /// counted, so deeper files fall to an enclosing group.
    Within(Option<usize>),
}

pub fn discover(
    project: &str,
    paths: &[Vec<u8>],
    config: &Configuration,
    deadline: Instant,
) -> Result<Grouping> {
    discover_with(project, paths, config, deadline, Depth::Strict)
}

/// A file discovery counts toward folder hierarchy (by extension). Its own
/// set on purpose (`.sql`, not `.mts`): it shapes the map's folder groups, so
/// it doesn't follow `atlas_syntax::filetypes`.
fn is_grouping_source(path: &[u8]) -> bool {
    path.rsplit(|b| *b == b'.').next().is_some_and(|e| {
        matches!(
            e,
            b"swift"
                | b"js"
                | b"ts"
                | b"jsx"
                | b"tsx"
                | b"rs"
                | b"py"
                | b"go"
                | b"java"
                | b"kt"
                | b"cs"
                | b"c"
                | b"cpp"
                | b"rb"
                | b"php"
                | b"sql"
                | b"mjs"
                | b"cjs"
        )
    })
}

/// P0.12: folder groups are never deeper than this many folders (the legacy
/// graph's path depth limit).
pub const MAX_GROUP_DEPTH: usize = 128;
/// P0.12: the folder prefixes a capped discovery may build and look up, in
/// bytes (about two seconds), for inputs past the legacy graph's limits.
pub const MAX_PREFIX_BYTES: usize = 1024 * 1024 * 1024;

/// Why a discovery's folder groups stop at a depth.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CapReason {
    /// More than `MAX_SOURCE_FOLDERS` source folders (or their bytes).
    Folders,
    /// Folders nested past `MAX_GROUP_DEPTH`, or so deep and long that their
    /// prefixes pass `MAX_PREFIX_BYTES`.
    Depth,
}

/// The `d` of `Depth::Within(Some(d))` for a set of paths, and why.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FolderCap {
    pub depth: usize,
    pub reason: CapReason,
}

/// P0.12: the deepest `d` for `Depth::Within(Some(d))` whose counted source
/// folders fit the budget, whose groups are at most `MAX_GROUP_DEPTH` deep and,
/// past the legacy graph's limits (16 MiB of paths, 128 components), whose
/// prefixes fit `MAX_PREFIX_BYTES`; None when no cap changes anything.
/// Depends only on the set of paths, not their order.
pub fn folder_depth_cap(paths: &[Vec<u8>]) -> Option<FolderCap> {
    let positions = |path: &[u8]| -> Vec<usize> {
        path.iter()
            .enumerate()
            .filter_map(|(i, b)| (*b == b'/').then_some(i))
            .collect()
    };
    let grow = |v: &mut Vec<usize>, i: usize| {
        if v.len() <= i {
            v.resize(i + 1, 0);
        }
    };
    // Membership looks up the prefix at each of a path's first `d + 1` slashes:
    // `scan[k]` sums those prefixes' bytes at slash k + 1.
    let (mut scan, mut deepest, mut path_bytes) = (Vec::new(), 0usize, 0usize);
    for path in paths {
        path_bytes = path_bytes.saturating_add(path.len());
        let slashes = positions(path);
        deepest = deepest.max(slashes.len());
        for (k, end) in slashes.iter().enumerate() {
            grow(&mut scan, k);
            scan[k] += end;
        }
    }
    let legacy = path_bytes <= 16 * 1024 * 1024 && deepest < 128;
    let mut sources: Vec<&[u8]> = paths
        .iter()
        .map(Vec::as_slice)
        .filter(|path| is_grouping_source(path))
        .collect();
    sources.sort_unstable();
    sources.dedup();
    // Folders at depth i (`parts[..i]`, the root at 0) counted for a path: every
    // proper ancestor of its folder. Sorted, the paths under one folder are
    // contiguous, so a folder is new when it differs from the last one counted
    // at its depth. `built[i]`: the parent and child keys built at depth i.
    let (mut counts, mut bytes, mut built) = (Vec::new(), Vec::new(), Vec::new());
    let mut last: Vec<&[u8]> = Vec::new();
    for path in sources {
        let slashes = positions(path);
        for i in 0..slashes.len() {
            let key = if i == 0 {
                &path[..0]
            } else {
                &path[..slashes[i - 1]]
            };
            grow(&mut counts, i);
            grow(&mut bytes, i);
            grow(&mut built, i);
            built[i] += key.len() + slashes[i];
            if last.len() <= i {
                last.push(key);
                counts[i] += 1;
                bytes[i] += key.len();
            } else if last[i] != key {
                counts[i] += 1;
                bytes[i] += key.len();
                last[i] = key;
            }
        }
    }
    // The deepest cap the source-folder budget allows, if it binds.
    let (mut folders, mut folder_bytes, mut by_folders) = (0usize, 0usize, None);
    for (depth, (count, size)) in counts.iter().zip(&bytes).enumerate() {
        folders += count;
        folder_bytes += size;
        if folders > MAX_SOURCE_FOLDERS || folder_bytes > MAX_SOURCE_FOLDER_BYTES {
            // The root alone always fits, so depth is at least 1 here.
            by_folders = Some(depth - 1);
            break;
        }
    }
    // The deepest cap depth and, past the legacy limits, prefix work allow.
    let mut by_depth = MAX_GROUP_DEPTH - 1;
    if !legacy {
        let mut work = 0usize;
        for d in 0..=by_depth.min(deepest) {
            work = work
                .saturating_add(built.get(d).copied().unwrap_or(0))
                .saturating_add(scan.get(d).copied().unwrap_or(0));
            if work > MAX_PREFIX_BYTES {
                by_depth = d.saturating_sub(1);
                break;
            }
        }
    }
    let cap = match by_folders {
        Some(depth) if depth <= by_depth => FolderCap {
            depth,
            reason: CapReason::Folders,
        },
        _ => FolderCap {
            depth: by_depth,
            reason: CapReason::Depth,
        },
    };
    // A cap `d` changes nothing once every folder is at most `d + 1` deep.
    (cap.depth + 1 < deepest).then_some(cap)
}

pub fn discover_with(
    project: &str,
    paths: &[Vec<u8>],
    config: &Configuration,
    deadline: Instant,
    depth: Depth,
) -> Result<Grouping> {
    let strict = depth == Depth::Strict;
    // Within, folder groups are never deeper than `MAX_GROUP_DEPTH` (a no-op for
    // paths the strict mode admits).
    let cap = match depth {
        Depth::Within(cap) => Some(cap.unwrap_or(usize::MAX).min(MAX_GROUP_DEPTH - 1)),
        Depth::Strict => None,
    };
    // Under a cap, a folder deeper than `cap + 1` forms no boundary.
    let within =
        |key: &[u8]| cap.is_none_or(|cap| key.iter().filter(|b| **b == b'/').count() <= cap);
    let mut children = BTreeMap::<Vec<u8>, BTreeMap<Vec<u8>, usize>>::new();
    let mut source_count = BTreeMap::<Vec<u8>, usize>::new();
    let mut boundaries = BTreeSet::new();
    let mut boundary_origins = BTreeMap::new();
    let mut python_packages = BTreeSet::new();
    let mut python_modules = BTreeMap::<Vec<u8>, Vec<Vec<u8>>>::new();
    let mut path_bytes = 0usize;
    let mut directory_bytes = 0usize;
    for path in paths {
        if Instant::now() >= deadline {
            bail!("Graph grouping timed out; refresh to try again");
        }
        path_bytes = path_bytes.saturating_add(path.len());
        if strict && path_bytes > 16 * 1024 * 1024 {
            bail!("Graph limit reached: grouping paths exceed 16 MiB");
        }
        let parts: Vec<_> = path.split(|b| *b == b'/').collect();
        if strict && parts.len() > 128 {
            bail!("Graph limit reached: grouping path depth exceeds 128");
        }
        let source = is_grouping_source(path);
        if let Some(stem) = parts.last().and_then(|name| name.strip_suffix(b".py")) {
            let parent = parts[..parts.len() - 1].join(&b'/');
            if !parent.is_empty() && within(&parent) {
                if stem == b"__init__" {
                    python_packages.insert(parent.clone());
                    boundaries.insert(parent.clone());
                    boundary_origins.insert(parent, "python_package");
                } else {
                    python_modules
                        .entry(parent)
                        .or_default()
                        .push(stem.to_vec());
                }
            }
        }
        // These are conventional source locations, including shared code/tests.
        // No config evaluation or inference of deployed function identity occurs.
        for i in 0..parts.len().saturating_sub(2) {
            if parts[i] == b"supabase" {
                let end = match parts[i + 1] {
                    b"functions" if source && parts.len() >= i + 4 => Some(i + 3),
                    b"migrations" if path.ends_with(b".sql") => Some(i + 2),
                    _ => None,
                };
                if let Some(end) = end.filter(|end| cap.is_none_or(|cap| *end <= cap + 1)) {
                    let boundary = parts[..end].join(&b'/');
                    boundaries.insert(boundary.clone());
                    boundary_origins.insert(boundary, "supabase_layout");
                }
            }
        }
        if source {
            for i in 0..(parts.len() - 1).min(cap.map_or(usize::MAX, |cap| cap + 1)) {
                let parent = parts[..i].join(&b'/');
                let child = parts[..i + 1].join(&b'/');
                *children
                    .entry(parent.clone())
                    .or_default()
                    .entry(child)
                    .or_default() += 1;
                if !source_count.contains_key(&parent) {
                    directory_bytes += parent.len();
                }
                *source_count.entry(parent).or_default() += 1;
                if source_count.len() > MAX_SOURCE_FOLDERS
                    || directory_bytes > MAX_SOURCE_FOLDER_BYTES
                {
                    bail!("Graph limit reached: source folder hierarchy budget exceeded");
                }
            }
        }
        if matches!(
            parts.last().copied(),
            Some(
                b"package.json"
                    | b"Cargo.toml"
                    | b"Package.swift"
                    | b"go.mod"
                    | b"pyproject.toml"
                    | b"pom.xml"
                    | b"build.gradle"
                    | b"build.gradle.kts"
            )
        ) && parts.len() > 1
            && cap.is_none_or(|cap| parts.len() - 1 <= cap + 1)
        {
            boundaries.insert(parts[..parts.len() - 1].join(&b'/'));
        }
        // Conventional package/module source roots remain distinct even in small repos.
        for i in 0..parts.len().saturating_sub(2) {
            if matches!(
                parts[i],
                b"Sources" | b"sources" | b"src" | b"packages" | b"apps" | b"services" | b"crates"
            ) && cap.is_none_or(|cap| i < cap)
            {
                boundaries.insert(parts[..i + 2].join(&b'/'));
            }
        }
    }
    for (parent, branches) in children {
        if Instant::now() >= deadline {
            bail!("Graph grouping timed out; refresh to try again");
        }
        if !parent.is_empty()
            && source_count[&parent] >= 24
            && branches.values().filter(|count| **count >= 3).count() >= 2
        {
            boundaries.extend(branches.into_keys());
        }
    }
    let mut families = BTreeMap::<Vec<u8>, BTreeSet<Vec<u8>>>::new();
    for (parent, modules) in python_modules {
        if Instant::now() >= deadline {
            bail!("Graph grouping timed out; refresh to try again");
        }
        // Keep small packages compact. Large flat packages must contain several
        // repeated families; individual modules remain in their package's area.
        if modules.len() < 12 || !python_packages.contains(&parent) {
            continue;
        }
        let mut counts = BTreeMap::<Vec<u8>, usize>::new();
        for stem in &modules {
            if let Some(prefix) = module_family_prefix(stem) {
                *counts.entry(prefix.to_vec()).or_default() += 1;
            }
        }
        let repeated: BTreeSet<_> = counts
            .into_iter()
            .filter_map(|(prefix, count)| (count >= 2).then_some(prefix))
            .collect();
        if repeated.len() >= 2 {
            families.insert(parent, repeated);
        }
    }
    let mut groups = BTreeMap::new();
    for (id, name) in &config.areas {
        groups.insert(
            id.clone(),
            Group {
                id: id.clone(),
                name: name.clone(),
                kind: "logical",
                parent_path: None,
                origin: "user",
            },
        );
    }
    let mut membership = BTreeMap::new();
    for path in paths {
        if Instant::now() >= deadline {
            bail!("Graph grouping timed out; refresh to try again");
        }
        let file = crate::graph::identity("file", project, path);
        if let Some(area) = config
            .memberships
            .get(&file)
            .filter(|id| config.areas.contains_key(*id))
        {
            membership.insert(path.clone(), area.clone());
            continue;
        }
        let mut key = crate::code_map::area_key(path);
        // Prefix lookup is bounded by path depth, not files × areas. Under a cap
        // no boundary has more than `cap + 1` components, so the scan stops there.
        let mut scanned = 0usize;
        for (offset, byte) in path.iter().enumerate() {
            if *byte != b'/' {
                continue;
            }
            if cap.is_some_and(|cap| scanned > cap) {
                break;
            }
            scanned += 1;
            if boundaries.contains(&path[..offset]) {
                key = path[..offset].to_vec();
            }
        }
        if let Some(offset) = path.iter().rposition(|byte| *byte == b'/') {
            let (parent, filename) = (&path[..offset], &path[offset + 1..]);
            if let Some(prefix) = filename
                .strip_suffix(b".py")
                .and_then(module_family_prefix)
                .filter(|prefix| {
                    families
                        .get(parent)
                        .is_some_and(|set| set.contains(*prefix))
                })
            {
                let family = [parent, prefix].join(&b'/');
                let id = crate::graph::identity("module-family", project, &family);
                groups.entry(id.clone()).or_insert_with(|| Group {
                    id: id.clone(),
                    name: format!("{} modules", String::from_utf8_lossy(prefix)),
                    kind: "logical",
                    parent_path: Some(String::from_utf8_lossy(parent).into_owned()),
                    origin: "python_module_family",
                });
                membership.insert(path.clone(), id);
                continue;
            }
        }
        let id = crate::graph::identity("dir", project, &key);
        groups.entry(id.clone()).or_insert_with(|| {
            let mut parts = key.rsplitn(2, |b| *b == b'/');
            let name = parts.next().unwrap();
            Group {
                id: id.clone(),
                name: if key == b"." {
                    "Project files".into()
                } else {
                    String::from_utf8_lossy(if key.iter().filter(|b| **b == b'/').count() < 2 {
                        &key
                    } else {
                        name
                    })
                    .into_owned()
                },
                kind: "directory",
                parent_path: parts
                    .next()
                    .map(|p| String::from_utf8_lossy(p).into_owned()),
                origin: boundary_origins.get(&key).copied().unwrap_or_else(|| {
                    if boundaries.contains(&key) {
                        "source_layout"
                    } else {
                        "directory_fallback"
                    }
                }),
            }
        });
        membership.insert(path.clone(), id);
    }
    Ok((groups, membership))
}

fn module_family_prefix(stem: &[u8]) -> Option<&[u8]> {
    // ASCII identifiers only; non-ASCII/raw filenames still retain folder membership.
    if !stem.first().is_some_and(u8::is_ascii_alphabetic)
        || !stem
            .iter()
            .all(|byte| byte.is_ascii_alphanumeric() || *byte == b'_')
    {
        return None;
    }
    let prefix = stem.split(|byte| *byte == b'_').next()?;
    // Test naming conventions identify a file role, not a useful module family.
    (!matches!(prefix, b"test" | b"tests")).then_some(prefix)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    #[test]
    fn family_identity_preserves_raw_parent_bytes_and_inventory_order() {
        // macOS filesystems refuse invalid UTF-8 directory names. Exercise raw
        // inventories directly so Linux/raw Git names still cannot collide.
        let mut paths = Vec::new();
        for parent in [b"pkg-\xff", b"pkg-\xfe"] {
            for filename in ["__init__", "media_a", "media_b", "catalog", "catalog_a"]
                .into_iter()
                .map(String::from)
                .chain((0..8).map(|n| format!("single{n}")))
            {
                paths.push([parent.as_slice(), format!("{filename}.py").as_bytes()].join(&b'/'));
            }
        }
        let deadline = Instant::now() + Duration::from_secs(1);
        let config = Configuration::empty();
        let (groups, membership) = discover("p", &paths, &config, deadline).unwrap();
        let media: Vec<_> = groups
            .values()
            .filter(|group| group.name == "media modules")
            .collect();
        assert_eq!(media.len(), 2);
        assert_eq!(media[0].parent_path, media[1].parent_path);
        assert_ne!(media[0].id, media[1].id);
        paths.reverse();
        assert_eq!(
            membership,
            discover("p", &paths, &config, deadline).unwrap().1
        );
        assert_ne!(
            membership,
            discover("other", &paths, &config, deadline).unwrap().1
        );
    }
    #[test]
    fn grouping_depth_and_deadline_fail_explicitly_without_source_execution() {
        let config = Configuration::empty();
        let deep = vec![("x/".repeat(129) + "file.swift").into_bytes()];
        let error = discover("p", &deep, &config, Instant::now() + Duration::from_secs(1))
            .err()
            .unwrap();
        assert!(error.to_string().contains("depth"));
        let error = discover("p", &[b"source.swift".to_vec()], &config, Instant::now())
            .err()
            .unwrap();
        assert!(error.to_string().contains("timed out"));
    }
}
