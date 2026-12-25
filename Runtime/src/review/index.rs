//! A private copy of a workspace's index, for the `git diff`s that read its files.
//!
//! `git diff` against the working tree refreshes the index by itself when a file was
//! written again as it was: it takes `index.lock` and rewrites the file, whatever
//! `GIT_OPTIONAL_LOCKS` says. In an agent's workspace that can meet the agent's own
//! `git add`, and a `git diff` stopped at its deadline leaves the lock behind. Turned
//! off (`diff.autoRefreshIndex`), Git lists those files as changed. So Git gets a copy:
//! its lock and its refresh land there, what it lists stays the same, and the later
//! diffs of one reading find the files already compared.

use super::{GitReader, Review};
use crate::private_tmp::Folder;
use anyhow::{bail, Context, Result};
use std::ffi::OsStr;
use std::fs::File;
use std::path::PathBuf;

/// The copy, deleted when dropped; none for a workspace that has no index yet.
pub(crate) struct PrivateIndex(Option<(Folder, PathBuf)>);

impl GitReader {
    pub(crate) fn private_index(&self) -> Result<PrivateIndex> {
        let index = self.text(&["rev-parse", "--path-format=absolute", "--git-path", "index"])?;
        // Git replaces the index by a rename, so what is open here is one whole index.
        let mut from = match File::open(index) {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(PrivateIndex(None))
            }
            Err(error) => return Err(error).context("read the workspace's Git index"),
        };
        let folder = Folder::in_temp("atlas-index-")?;
        let path = folder.path().join("index");
        let mut to = File::create(&path)?;
        std::io::copy(&mut from, &mut to).context("copy the workspace's Git index")?;
        // Its time too: Git compares the content of a file as new as the index, which
        // may have been written after it was staged (a "racy" entry).
        to.set_modified(from.metadata()?.modified()?)?;
        Ok(PrivateIndex(Some((folder, path))))
    }

    /// Git with `index` for the workspace's own (`args` begin with the command): at most
    /// `limit` bytes, and whether there were more.
    pub(crate) fn with_index<S: AsRef<OsStr>>(
        &self,
        index: &PrivateIndex,
        args: &[S],
        limit: usize,
    ) -> Result<(Vec<u8>, bool)> {
        // Off: a shared index would be written beside the repository's own.
        let args: Vec<&OsStr> = ["-c", "core.splitIndex=false"]
            .iter()
            .map(OsStr::new)
            .chain(args.iter().map(AsRef::as_ref))
            .collect();
        let env: Vec<(&str, &OsStr)> = index
            .0
            .iter()
            .map(|(_, path)| ("GIT_INDEX_FILE", path.as_os_str()))
            .collect();
        self.execute(&args, limit, false, self.preserve_config, None, &env)
            .map(|(_, output)| output)
    }

    /// `with_index`, whole: an error past a listing's limit.
    pub(crate) fn listed_with(&self, index: &PrivateIndex, args: &[&str]) -> Result<Vec<u8>> {
        let (bytes, truncated) = self.with_index(index, args, super::LIST_LIMIT)?;
        if truncated {
            bail!("Repository listing exceeds 4 MiB; narrow the project before reviewing it");
        }
        Ok(bytes)
    }
}

impl Review {
    /// This review's copy, made at its first diff.
    pub(super) fn index(&self) -> Result<&PrivateIndex> {
        if let Some(index) = self.index.get() {
            return Ok(index);
        }
        let index = self.git.private_index()?;
        Ok(self.index.get_or_init(|| index))
    }

    pub(super) fn listed(&self, args: &[&str]) -> Result<Vec<u8>> {
        self.git.listed_with(self.index()?, args)
    }
}

#[cfg(test)]
mod tests;
