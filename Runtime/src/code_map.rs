//! Deterministic directory/package inventory; no inferred semantic dependencies.
use crate::review::GitReader;
use anyhow::{bail, Result};
use std::{
    collections::BTreeSet,
    path::{Path, PathBuf},
};
/// Keep raw path bytes until a caller explicitly produces display text.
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
/// EN1: in `atlas-syntax`, shared with the parsers.
pub use atlas_syntax::paths::area_key;
