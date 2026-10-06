//! Deterministic directory/package inventory; no inferred semantic dependencies.
use crate::review::GitReader;
use anyhow::{bail, Result};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
};

#[derive(Serialize)]
struct Area {
    id: String,
    name: String,
    files: Vec<String>,
}
pub fn index(id: &str, root: &Path, common: &Path) -> Result<Value> {
    let (_, paths) = inventory(root, common)?;
    let count = paths.len();
    let mut areas = BTreeMap::<String, Area>::new();
    for raw in paths {
        let path = String::from_utf8_lossy(&raw).into_owned();
        let key = String::from_utf8_lossy(&area_key(&raw)).into_owned();
        let area = areas.entry(key.clone()).or_insert_with(|| Area {
            name: if key == "." {
                "Project files".into()
            } else {
                key.clone()
            },
            id: key,
            files: vec![],
        });
        area.files.push(path);
    }
    Ok(
        json!({"project_id":id, "areas":areas.into_values().collect::<Vec<_>>(),
        "file_count":count, "observed_at":crate::protocol::now()}),
    )
}

/// Keep raw path bytes until a caller explicitly produces display text.
pub fn inventory(root: &Path, common: &Path) -> Result<(GitReader, Vec<Vec<u8>>)> {
    inventory_until(
        root,
        common,
        std::time::Instant::now() + std::time::Duration::from_secs(15),
    )
}
pub fn inventory_until(
    root: &Path,
    common: &Path,
    deadline: std::time::Instant,
) -> Result<(GitReader, Vec<Vec<u8>>)> {
    let git = repository_until(root, common, deadline)?;
    let paths = paths(&git)?;
    Ok((git, paths))
}

pub fn repository_until(
    root: &Path,
    common: &Path,
    deadline: std::time::Instant,
) -> Result<GitReader> {
    let git = GitReader::until(root, deadline)?;
    let top = PathBuf::from(git.text(&["rev-parse", "--show-toplevel"])?).canonicalize()?;
    let actual =
        PathBuf::from(git.text(&["rev-parse", "--path-format=absolute", "--git-common-dir"])?)
            .canonicalize()?;
    if top != git.root || actual != common.canonicalize()? {
        bail!("Project repository identity changed; indexing refused");
    }
    Ok(git)
}

pub fn paths(git: &GitReader) -> Result<Vec<Vec<u8>>> {
    let listing = git.bytes(&[
        "ls-files",
        "--cached",
        "--others",
        "--exclude-standard",
        "-z",
    ])?;
    let deleted = git.bytes(&["ls-files", "--deleted", "-z"])?;
    let deleted: BTreeSet<_> = deleted.split(|b| *b == 0).collect();
    let paths: BTreeSet<_> = listing
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty() && !deleted.contains(p))
        .collect();
    if paths.len() > 50_000 {
        bail!("Project contains more than 50,000 files; indexing limit reached");
    }
    Ok(paths.into_iter().map(<[u8]>::to_vec).collect())
}
pub fn area_key(path: &[u8]) -> Vec<u8> {
    let parts: Vec<_> = path.split(|b| *b == b'/').collect();
    if parts.len() < 2 {
        return b".".to_vec();
    }
    if parts.len() >= 3
        && matches!(
            parts[0],
            b"src" | b"sources" | b"Sources" | b"packages" | b"apps" | b"services" | b"crates"
        )
    {
        return [parts[0], parts[1]].join(&b'/');
    }
    parts[0].to_vec()
}
