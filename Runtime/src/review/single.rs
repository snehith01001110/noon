//! MG8: one file's change in a task's workspace, without listing the rest: what
//! Changes shows of it (`Review::patch`), the uncommitted edits included.

use super::Review;
use crate::files::{is_dot_git, resolve};
use anyhow::{bail, Result};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

/// More of a patch than this isn't read.
const LIMIT: usize = 8 * 1024 * 1024;

/// How the content of a file Git doesn't track begins (`Review::untracked`).
pub const NEW_FILE: &str = "New file: ";

#[derive(Debug, PartialEq, Eq)]
pub enum Change {
    /// The patch, and whether it was cut at what is read.
    Patch { bytes: Vec<u8>, cut: bool },
    /// The workspace has what the task began with.
    None,
    /// Git ignores the file: it isn't read.
    Ignored,
    /// A Git filter (LFS, git-crypt) stands between the file and its content.
    Filtered,
}

impl Review {
    /// The change to the file `raw`; an error for a folder, a path behind a link and
    /// anything in `.git`.
    pub fn change(&self, raw: &[u8]) -> Result<Change> {
        if raw.is_empty() || raw.split(|b| *b == b'/').any(is_dot_git) {
            bail!("Not a file of the workspace");
        }
        match resolve(&self.git.root, raw) {
            Ok(path) if path.symlink_metadata().is_ok_and(|m| m.is_dir()) => {
                bail!("A folder, not a file")
            }
            Ok(_) => {}
            // Deleted, its folder maybe too.
            Err(error)
                if error
                    .downcast_ref::<std::io::Error>()
                    .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) => {}
            Err(error) => return Err(error),
        }
        let mut listed = raw.to_vec();
        listed.push(0);
        if self.git.paths_use_disabled_filter(listed, None)? {
            return Ok(Change::Filtered);
        }
        // Without the refresh `git diff` does by itself: it locks and rewrites that
        // task's index, runs the filters of files not asked for, and stopped at the
        // deadline leaves the lock behind.
        let mut args: Vec<OsString> = ["-c", "diff.autoRefreshIndex=false"]
            .iter()
            .chain(&self.diff_args("--patch"))
            .map(OsString::from)
            .collect();
        args.push(OsStr::from_bytes(raw).to_owned());
        let (mut bytes, mut cut) = self.git.command(&args, LIMIT, false)?;
        // Git's first line alone: written again as it was.
        if bytes.iter().filter(|b| **b == b'\n').count() < 2 && !cut {
            bytes.clear();
        }
        if self.others(raw, true)? {
            let (new, more) = self.untracked(raw)?;
            // The name is left out: its line breaks would pass for lines of the patch.
            let header = format!(
                "{NEW_FILE}{}\n",
                Path::new(OsStr::from_bytes(raw)).display()
            );
            match new.strip_prefix(header.as_bytes()) {
                Some(content) => {
                    bytes.extend_from_slice(NEW_FILE.as_bytes());
                    bytes.push(b'\n');
                    bytes.extend_from_slice(content);
                }
                None => bytes.extend(new),
            }
            cut |= more;
        } else if bytes.is_empty() {
            return Ok(if self.others(raw, false)? {
                Change::Ignored
            } else {
                Change::None
            });
        }
        Ok(Change::Patch { bytes, cut })
    }

    /// Whether Git doesn't track the file; `visible`: nor ignores it.
    fn others(&self, raw: &[u8], visible: bool) -> Result<bool> {
        let mut args: Vec<&OsStr> = ["ls-files", "--others", "-z"].map(OsStr::new).to_vec();
        args.extend(visible.then_some(OsStr::new("--exclude-standard")));
        args.extend([OsStr::new("--"), OsStr::from_bytes(raw)]);
        Ok(!self.git.os_bytes(&args)?.is_empty())
    }
}

#[cfg(test)]
pub(super) mod tests;
