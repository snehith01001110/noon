//! The map's folder groups: which folder, package or filename family each file
//! of a repository belongs to, from its paths alone.
use anyhow::{bail, Result};
use atlas_syntax::{common::identity, paths::area_key};
use std::collections::{BTreeMap, BTreeSet};

/// Inventory evidence only: no builds, manifest evaluation or symlink traversal.
/// Source wrappers, package markers and conventional framework folders establish
/// folder boundaries. Python filename families are explicitly labeled heuristics,
/// not claims of runtime package membership or architectural responsibilities.
/// Each group's name by its ID, and each path's group ID.
pub type Grouping = (BTreeMap<String, String>, BTreeMap<Vec<u8>, String>);

/// Folders that hold source files in a subfolder, and their bytes, one
/// discovery may count.
pub const MAX_SOURCE_FOLDERS: usize = 16_384;
pub const MAX_SOURCE_FOLDER_BYTES: usize = 8 * 1024 * 1024;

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

/// P0.12: folder groups are never deeper than this many folders (what
/// `folder_depth_cap` keeps to).
pub const MAX_GROUP_DEPTH: usize = 128;
/// P0.12: the folder prefixes a capped discovery may build and look up, in
/// bytes (about two seconds), for unusually long or deep inputs.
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

/// The cap for a set of paths, and why.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FolderCap {
    pub depth: usize,
    pub reason: CapReason,
}

/// P0.12: the deepest cap `d` for `discover` whose counted source
/// folders fit the budget, whose groups are at most `MAX_GROUP_DEPTH` deep and,
/// past 16 MiB of paths or 128 components, whose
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
    let ordinary = path_bytes <= 16 * 1024 * 1024 && deepest < 128;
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
    // The deepest cap depth and, past the ordinary sizes, prefix work allow.
    let mut by_depth = MAX_GROUP_DEPTH - 1;
    if !ordinary {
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

/// Groups `paths` (repository-relative, raw bytes) by folder. With a cap `d`
/// only folders at most `d + 1` deep form boundaries and only those at most `d`
/// deep are counted, so deeper files fall to an enclosing group; folder groups
/// are never deeper than `MAX_GROUP_DEPTH`.
pub fn discover(project: &str, paths: &[Vec<u8>], cap: Option<usize>) -> Result<Grouping> {
    let cap = cap.unwrap_or(usize::MAX).min(MAX_GROUP_DEPTH - 1);
    // Under a cap, a folder deeper than `cap + 1` forms no boundary.
    let within = |key: &[u8]| key.iter().filter(|b| **b == b'/').count() <= cap;
    let mut children = BTreeMap::<Vec<u8>, BTreeMap<Vec<u8>, usize>>::new();
    let mut source_count = BTreeMap::<Vec<u8>, usize>::new();
    let mut boundaries = BTreeSet::new();
    let mut python_packages = BTreeSet::new();
    let mut python_modules = BTreeMap::<Vec<u8>, Vec<Vec<u8>>>::new();
    let mut directory_bytes = 0usize;
    for path in paths {
        let parts: Vec<_> = path.split(|b| *b == b'/').collect();
        let source = is_grouping_source(path);
        if let Some(stem) = parts.last().and_then(|name| name.strip_suffix(b".py")) {
            let parent = parts[..parts.len() - 1].join(&b'/');
            if !parent.is_empty() && within(&parent) {
                if stem == b"__init__" {
                    python_packages.insert(parent.clone());
                    boundaries.insert(parent);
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
                if let Some(end) = end.filter(|end| *end <= cap + 1) {
                    let boundary = parts[..end].join(&b'/');
                    boundaries.insert(boundary);
                }
            }
        }
        if source {
            for i in 0..(parts.len() - 1).min(cap + 1) {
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
                    bail!("source folder hierarchy budget exceeded");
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
            && parts.len() - 1 <= cap + 1
        {
            boundaries.insert(parts[..parts.len() - 1].join(&b'/'));
        }
        // Conventional package/module source roots remain distinct even in small repos.
        for i in 0..parts.len().saturating_sub(2) {
            if matches!(
                parts[i],
                b"Sources" | b"sources" | b"src" | b"packages" | b"apps" | b"services" | b"crates"
            ) && i < cap
            {
                boundaries.insert(parts[..i + 2].join(&b'/'));
            }
        }
    }
    for (parent, branches) in children {
        if !parent.is_empty()
            && source_count[&parent] >= 24
            && branches.values().filter(|count| **count >= 3).count() >= 2
        {
            boundaries.extend(branches.into_keys());
        }
    }
    let mut families = BTreeMap::<Vec<u8>, BTreeSet<Vec<u8>>>::new();
    for (parent, modules) in python_modules {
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
    let mut membership = BTreeMap::new();
    for path in paths {
        let mut key = area_key(path);
        // Prefix lookup is bounded by path depth, not files × areas. Under a cap
        // no boundary has more than `cap + 1` components, so the scan stops there.
        let mut scanned = 0usize;
        for (offset, byte) in path.iter().enumerate() {
            if *byte != b'/' {
                continue;
            }
            if scanned > cap {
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
                let id = identity("module-family", project, &family);
                groups
                    .entry(id.clone())
                    .or_insert_with(|| format!("{} modules", String::from_utf8_lossy(prefix)));
                membership.insert(path.clone(), id);
                continue;
            }
        }
        let id = identity("dir", project, &key);
        groups.entry(id.clone()).or_insert_with(|| {
            if key == b"." {
                return "Project files".into();
            }
            let short = key.iter().filter(|b| **b == b'/').count() < 2;
            let name = key.rsplit(|b| *b == b'/').next().unwrap_or(&key);
            String::from_utf8_lossy(if short { &key } else { name }).into_owned()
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

    fn raw(paths: &[&str]) -> Vec<Vec<u8>> {
        paths.iter().map(|p| p.as_bytes().to_vec()).collect()
    }
    /// The ID of the group a path is in.
    fn id<'a>(grouping: &'a Grouping, path: &str) -> &'a str {
        &grouping.1[path.as_bytes()]
    }
    /// The name of the group a path is in.
    fn group<'a>(grouping: &'a Grouping, path: &str) -> &'a str {
        &grouping.0[&grouping.1[path.as_bytes()]]
    }
    /// A package of `modules` Python modules with two filename families.
    fn python_package(modules: usize) -> Vec<Vec<u8>> {
        let mut paths = raw(&[
            "pyproject.toml",
            "src/app/__init__.py",
            "src/app/catalog.py",
            "src/app/catalog_pipeline.py",
            "src/app/media_discovery.py",
            "src/app/media_storage.py",
        ]);
        paths.extend((0..modules - 4).map(|n| format!("src/app/utility{n}.py").into_bytes()));
        paths
    }
    fn families(grouping: &Grouping) -> usize {
        grouping
            .0
            .keys()
            .filter(|id| id.starts_with("module-family:"))
            .count()
    }

    #[test]
    fn a_nested_source_wrapper_groups_by_its_subfolders() {
        let mut paths = raw(&["PixelPane/PixelPane.xcodeproj/project.pbxproj"]);
        for area in ["Panel", "AgentRuntime", "API", "Actions"] {
            paths.extend(
                (0..9).map(|n| format!("PixelPane/PixelPane/{area}/{n}.swift").into_bytes()),
            );
            paths.push(format!("PixelPane/PixelPane/{area}/README.md").into_bytes());
        }
        let grouping = discover("p", &paths, None).unwrap();
        for area in ["Panel", "AgentRuntime", "API", "Actions"] {
            let found = group(&grouping, &format!("PixelPane/PixelPane/{area}/README.md"));
            assert_eq!(found, area);
        }
        assert_eq!(grouping.1.len(), paths.len());
    }

    #[test]
    fn package_roots_and_conventional_source_folders_are_groups() {
        let paths = raw(&[
            "vendor/tiny/package.json",
            "vendor/tiny/index.js",
            "Modules/Utility/Package.swift",
            "Modules/Utility/Sources/HTTP/a.swift",
            "Modules/Utility/Sources/Store/a.swift",
        ]);
        let grouping = discover("p", &paths, None).unwrap();
        for (path, name) in [
            ("vendor/tiny/index.js", "vendor/tiny"),
            ("Modules/Utility/Package.swift", "Modules/Utility"),
            ("Modules/Utility/Sources/HTTP/a.swift", "HTTP"),
            ("Modules/Utility/Sources/Store/a.swift", "Store"),
        ] {
            assert_eq!(group(&grouping, path), name);
        }
    }

    #[test]
    fn a_large_flat_python_package_splits_by_repeated_filename_families() {
        let mut paths = python_package(12);
        paths.extend(raw(&[
            "src/app/adapters/__init__.py",
            "src/app/adapters/provider.py",
            "src/app/media/__init__.py",
            "src/app/media/notes.md",
            "src/app/media_notes.md",
        ]));
        let grouping = discover("p", &paths, None).unwrap();
        assert_eq!(families(&grouping), 2);
        for (a, b, name) in [
            ("catalog", "catalog_pipeline", "catalog modules"),
            ("media_discovery", "media_storage", "media modules"),
        ] {
            let found = group(&grouping, &format!("src/app/{a}.py"));
            assert_eq!(found, name);
            assert_eq!(
                id(&grouping, &format!("src/app/{a}.py")),
                id(&grouping, &format!("src/app/{b}.py"))
            );
        }
        // A folder of the family's name is its own group, and only modules join a family.
        assert_eq!(group(&grouping, "src/app/media/notes.md"), "media");
        assert_eq!(group(&grouping, "src/app/media_notes.md"), "src/app");
        assert_eq!(group(&grouping, "src/app/adapters/provider.py"), "adapters");
    }

    #[test]
    fn small_unmarked_and_test_packages_stay_one_group() {
        let mut paths = python_package(11);
        for parent in ["scripts", "tests"] {
            paths.extend((0..12).map(|n| format!("{parent}/test_case{n}.py").into_bytes()));
        }
        paths.extend(raw(&[
            "tests/__init__.py",
            "scripts/media_load.py",
            "scripts/media_store.py",
            "scripts/catalog.py",
            "scripts/catalog_pipeline.py",
        ]));
        assert_eq!(families(&discover("p", &paths, None).unwrap()), 0);
        paths.push(b"src/app/utility11.py".to_vec());
        assert_eq!(families(&discover("p", &paths, None).unwrap()), 2);
    }

    #[test]
    fn supabase_functions_and_migrations_are_groups_in_nested_projects() {
        let mut paths = Vec::new();
        for prefix in ["", "apps/service/"] {
            for path in [
                "supabase/functions/lookup/index.ts",
                "supabase/functions/_shared/client.ts",
                "supabase/functions/tests/lookup-test.ts",
                "supabase/functions/lookup/README.md",
                "supabase/functions/import_map.json",
                "supabase/migrations/20261003120000_init.sql",
                "supabase/migrations/README.md",
                "supabase/seed.sql",
            ] {
                paths.push(format!("{prefix}{path}").into_bytes());
            }
        }
        let grouping = discover("p", &paths, None).unwrap();
        for prefix in ["", "apps/service/"] {
            let of = |path: &str| id(&grouping, &format!("{prefix}supabase/{path}")).to_owned();
            let index = "functions/lookup/index.ts";
            let lookup = group(&grouping, &format!("{prefix}supabase/{index}"));
            assert_eq!(lookup, "lookup");
            assert_eq!(of(index), of("functions/lookup/README.md"));
            for other in [
                "functions/_shared/client.ts",
                "functions/tests/lookup-test.ts",
                "functions/import_map.json",
            ] {
                assert_ne!(of(index), of(other));
            }
            let migrations = of("migrations/20261003120000_init.sql");
            assert_eq!(migrations, of("migrations/README.md"));
            assert_ne!(migrations, of("seed.sql"));
        }
    }

    #[test]
    fn sql_folders_count_as_source() {
        let mut paths = Vec::new();
        for branch in ["queries", "schema"] {
            paths.extend((0..12).map(|n| format!("database/{branch}/{n}.sql").into_bytes()));
        }
        let grouping = discover("p", &paths, None).unwrap();
        assert_eq!(
            group(&grouping, "database/queries/0.sql"),
            "database/queries"
        );
        assert_eq!(group(&grouping, "database/schema/0.sql"), "database/schema");
    }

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
        let (groups, membership) = discover("p", &paths, None).unwrap();
        let media: Vec<_> = groups
            .values()
            .filter(|group| *group == "media modules")
            .collect();
        assert_eq!(media.len(), 2);
        paths.reverse();
        assert_eq!(membership, discover("p", &paths, None).unwrap().1);
        assert_ne!(membership, discover("other", &paths, None).unwrap().1);
    }
}
