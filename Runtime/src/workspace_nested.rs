//! NL4: the worktrees somebody made inside a task's workspace (an agent's
//! `git worktree add build/base`). Such a folder is part of the workspace: what
//! only it holds counts as the workspace's work, and its record in the
//! repository it belongs to goes with it. Reads only, following no link.
use crate::workspace_cleanup_files as files;
use anyhow::{Context, Result};
use std::{
    fs,
    io::Read,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    time::Instant,
};

/// A worktree inside a workspace.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Nested {
    /// Its place in the workspace.
    pub folder: PathBuf,
    /// Its record (`<repository>/.git/worktrees/<name>`) and that repository's Git
    /// folder; None when it names a Git folder that doesn't name it back.
    pub record: Option<(PathBuf, PathBuf)>,
}

#[derive(Debug, Default)]
pub struct Found {
    pub nested: Vec<Nested>,
    /// Every folder in it with a `.git` of its own, whosever.
    pub checkouts: Vec<PathBuf>,
    /// Another volume is mounted here: nothing on it is Noon's to delete.
    pub mounted: Option<PathBuf>,
}

/// The longest link read (PATH_MAX is 1,024 on macOS, 4,096 on Linux).
const LINK_LIMIT: u64 = 8192;

/// Every worktree in the folder `at`, the workspace `named`, of a repository
/// outside it. One of a repository inside it goes with that repository. However
/// many files there are: only folders are opened.
pub fn find(at: &Path, named: &Path, deadline: Instant) -> Result<Found> {
    let root = files::directory(at)?;
    let device = files::device(&root)?;
    let mut found = Found::default();
    let mut left = vec![PathBuf::new()];
    while let Some(folder) = left.pop() {
        let dir = if folder.as_os_str().is_empty() {
            root.try_clone()?
        } else {
            match files::open_below(&root, &folder) {
                Ok(dir) => dir,
                Err(error) if files::not_found(&error) => continue,
                Err(error) => {
                    return Err(error.context(format!("{} couldn't be read", files::short(&folder))))
                }
            }
        };
        if files::device(&dir)? != device {
            found.mounted.get_or_insert(folder);
            continue;
        }
        for (leaf, is_folder) in files::entries(&dir, deadline)? {
            let git = leaf == ".git";
            if git && !folder.as_os_str().is_empty() {
                found.checkouts.push(folder.clone());
            }
            if is_folder {
                // A repository of its own, or its insides.
                if !git {
                    left.push(folder.join(&leaf));
                }
            } else if git && !folder.as_os_str().is_empty() {
                found.nested.extend(worktree(&dir, named, &folder)?);
            }
        }
    }
    found.nested.sort_by(|a, b| a.folder.cmp(&b.folder));
    Ok(found)
}

/// What the `.git` file of `folder` in the workspace `named` says.
fn worktree(dir: &fs::File, named: &Path, folder: &Path) -> Result<Option<Nested>> {
    let mut text = Vec::new();
    match files::open_at(dir, ".git".as_ref(), false) {
        Ok(file) => file.take(LINK_LIMIT).read_to_end(&mut text)?,
        // A link, or gone meanwhile.
        Err(error) if files::not_found(&error) || files::is_link(&error) => return Ok(None),
        Err(error) => {
            return Err(error.context(format!("{}/.git couldn't be read", files::short(folder))))
        }
    };
    let Some(link) = text.strip_prefix(b"gitdir: ") else {
        return Ok(None);
    };
    let checkout = named.join(folder);
    let record = path_in(&checkout, link);
    if record.starts_with(named) || own_submodule(&record, named) {
        return Ok(None);
    }
    let owned = record.parent().and_then(Path::file_name) == Some("worktrees".as_ref())
        && fs::read(record.join("gitdir"))
            .is_ok_and(|back| path_in(&record, &back) == checkout.join(".git"));
    let common = fs::read(record.join("commondir")).ok().filter(|_| owned);
    Ok(Some(Nested {
        folder: folder.to_owned(),
        record: common.map(|common| (record.clone(), path_in(&record, &common))),
    }))
}

/// The path a Git file holds, as written, read from `base`.
fn path_in(base: &Path, text: &[u8]) -> PathBuf {
    let text = text.strip_suffix(b"\n").unwrap_or(text);
    files::resolve(
        base,
        Path::new(<std::ffi::OsStr as OsStrExt>::from_bytes(text)),
    )
}

/// A submodule of the workspace itself: its repository is in the workspace's own
/// record (`…/worktrees/<task>/modules/…`; the task's id names no other), which is
/// judged there.
fn own_submodule(record: &Path, workspace: &Path) -> bool {
    let Some(task) = workspace.file_name().map(OsStrExt::as_bytes) else {
        return false;
    };
    let parts: Vec<&[u8]> = record.iter().map(OsStrExt::as_bytes).collect();
    parts
        .windows(3)
        .any(|w| w[0] == b"worktrees" && w[1].starts_with(task) && w[2] == b"modules")
}

/// The worktree records in the Git folder `common` whose checkout `wanted` accepts,
/// each with that checkout. Git writes the path relative to the record with
/// `worktree.useRelativePaths`.
pub fn records(common: &Path, wanted: impl Fn(&Path) -> bool) -> Result<Vec<(PathBuf, PathBuf)>> {
    let listed = match fs::read_dir(common.join("worktrees")) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        other => other?,
    };
    let mut found = Vec::new();
    for item in listed {
        let record = item?.path();
        let Ok(link) = fs::read(record.join("gitdir")) else {
            continue;
        };
        let link = path_in(&record, &link);
        let Some(checkout) = link.parent().filter(|_| link.ends_with(".git")) else {
            continue;
        };
        if wanted(checkout) {
            found.push((record, checkout.to_owned()));
        }
    }
    Ok(found)
}

/// Whether this record is of a worktree at or in `workspace`.
pub fn is_inside(record: &Path, workspace: &Path) -> bool {
    record.parent().and_then(Path::file_name) == Some("worktrees".as_ref())
        && fs::read(record.join("gitdir"))
            .is_ok_and(|back| path_in(record, &back).starts_with(workspace))
}

/// Deletes one worktree record; nobody else's is touched. Git's own housekeeping, run by
/// anybody's commit or fetch, may be deleting the same one: what is gone is gone.
pub fn forget(record: &Path, deadline: Instant) -> Result<bool> {
    let mut tries = 0;
    loop {
        match forget_once(record, deadline) {
            Err(_) if fs::symlink_metadata(record).is_err() => return Ok(true),
            Err(_) if tries < 5 && Instant::now() < deadline => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            done => return done,
        }
    }
}

fn forget_once(record: &Path, deadline: Instant) -> Result<bool> {
    let worktrees = record.parent().context("A record without a folder")?;
    // First, so that an interruption never leaves staged files that can't be compared
    // with anything (`workspace_loss::staged`).
    match fs::remove_file(record.join("index")) {
        Err(error) if fs::symlink_metadata(record.join("index")).is_ok() => {
            return Err(error.into())
        }
        _ => {}
    }
    crate::workspace_discard::step("index");
    // And `gitdir` last: it says whose the record is, so the rest is found again. Before
    // it `locked`, which keeps Git from pruning the record meanwhile.
    if let Ok(identity) = iso_code::restricted::DirectoryIdentity::capture(record) {
        for item in fs::read_dir(record)? {
            let item = item?;
            if item.file_name() == "gitdir" || item.file_name() == "locked" {
                continue;
            }
            if item.file_type()?.is_dir() {
                files::remove_folder(&identity, &item.file_name(), deadline)?;
            } else {
                fs::remove_file(item.path())?;
            }
        }
        crate::workspace_discard::step("record");
        let _ = fs::remove_file(record.join("locked"));
    }
    let removed = match iso_code::restricted::DirectoryIdentity::capture(worktrees) {
        Ok(identity) => files::remove_folder(
            &identity,
            record.file_name().context("An unnamed record")?,
            deadline,
        )?,
        Err(_) if fs::symlink_metadata(worktrees).is_err() => false,
        Err(error) => return Err(error.into()),
    };
    // As `git worktree prune` does: an empty records folder goes too.
    let _ = fs::remove_dir(worktrees);
    Ok(removed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn worktrees_of_repositories_outside_are_found_and_those_inside_arent() {
        let root = tempfile::tempdir().unwrap();
        let root = root.path().canonicalize().unwrap();
        let workspace = root.join("w");
        let record = root.join("repo/.git/worktrees/base");
        fs::create_dir_all(&record).unwrap();
        fs::write(record.join("commondir"), "../..\n").unwrap();
        let link = workspace.join("target/wip/base/.git");
        fs::write(record.join("gitdir"), format!("{}\n", link.display())).unwrap();
        for (folder, names) in [
            ("target/wip/base", record.display().to_string()),
            // Names a record that names another folder.
            ("copy", record.display().to_string()),
            // Relative, of a repository in the workspace.
            ("vendor/near", "../lib/.git/worktrees/near".into()),
        ] {
            fs::create_dir_all(workspace.join(folder)).unwrap();
            fs::write(
                workspace.join(folder).join(".git"),
                format!("gitdir: {names}\n"),
            )
            .unwrap();
        }
        fs::create_dir_all(workspace.join("vendor/lib/.git/objects")).unwrap();
        fs::write(workspace.join(".git"), "gitdir: /elsewhere\n").unwrap();
        std::os::unix::fs::symlink(&root, workspace.join("up")).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let expected = vec![
            Nested {
                folder: "copy".into(),
                record: None,
            },
            Nested {
                folder: "target/wip/base".into(),
                record: Some((record.clone(), root.join("repo/.git"))),
            },
        ];
        assert_eq!(
            find(&workspace, &workspace, deadline).unwrap().nested,
            expected
        );
        // The same after the workspace is renamed away.
        let aside = root.join("aside");
        fs::rename(&workspace, &aside).unwrap();
        assert_eq!(find(&aside, &workspace, deadline).unwrap().nested, expected);
        let common = root.join("repo/.git");
        assert_eq!(
            records(&common, |checkout| checkout.starts_with(&workspace)).unwrap(),
            [(record.clone(), workspace.join("target/wip/base"))]
        );
        assert!(forget(&record, deadline).unwrap());
        assert!(!common.join("worktrees").exists());
        assert!(!forget(&record, deadline).unwrap());
    }
}
