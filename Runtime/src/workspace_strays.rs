//! NL8: what is in Noon's workspaces folder and is no task's: build output, logs and
//! folders that agents and their tools wrote beside their workspace (`../target`), or at
//! the place of one that was removed. It is Noon's own folder, so nobody else tidies it.
//!
//! A stray goes when nothing in it changed for a day and no program uses it; the caller
//! made sure that no task runs. One that holds a Git repository stays: that may be work.
use crate::{auto_free::DAY_MS, workspace_discard::trash, workspace_holders};
use anyhow::{bail, Result};
use std::{
    collections::HashSet,
    fs,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    time::Instant,
};

/// When anything in `root` last changed (Unix ms), or why it stays.
fn changed(root: &Path, deadline: Instant) -> Result<i64> {
    let top = fs::symlink_metadata(root)?;
    let mut newest = 0;
    let mut left: Vec<PathBuf> = vec![root.to_owned()];
    while let Some(path) = left.pop() {
        if Instant::now() > deadline {
            bail!("it is too large to look through in time");
        }
        let meta = fs::symlink_metadata(&path)?;
        // An unpacked file keeps its old modification time, not its change time.
        newest = newest.max(meta.mtime().max(meta.ctime()) * 1000);
        if !meta.is_dir() {
            continue;
        }
        if meta.dev() != top.dev() {
            bail!("another volume is mounted in it");
        }
        let mut names = HashSet::new();
        for item in fs::read_dir(&path)? {
            let item = item?;
            names.insert(item.file_name());
            left.push(item.path());
        }
        let has = |name: &str| names.contains(std::ffi::OsStr::new(name));
        if has(".git") || has("HEAD") && has("objects") && has("refs") {
            bail!("it holds a Git repository, {}", path.display());
        }
    }
    Ok(newest)
}

/// Renames what is no task's into `<data>/removing`, which is emptied afterwards; whether
/// there was any. `now` is in Unix ms.
pub fn sweep(data: &Path, tasks: &HashSet<String>, now: i64, deadline: Instant) -> Result<bool> {
    let mut any = false;
    for item in fs::read_dir(data.join("workspaces"))? {
        let item = item?;
        let (name, path) = (item.file_name(), item.path());
        // Finder writes its own again.
        if name == ".DS_Store" || name.to_str().is_some_and(|name| tasks.contains(name)) {
            continue;
        }
        let old = |path: &Path| Ok::<_, anyhow::Error>(now - changed(path, deadline)? >= DAY_MS);
        let gone = (|| {
            if !old(&path)? {
                return Ok(false);
            }
            if let Some((pid, name)) = workspace_holders::using(&path, 1)?.first() {
                bail!("{name} ({pid}) uses it");
            }
            fs::create_dir_all(trash(data))?;
            let to = trash(data).join(uuid::Uuid::new_v4().to_string());
            fs::rename(&path, &to)?;
            Ok(true)
        })();
        match gone {
            Ok(true) => {
                diag!("{} was no task's: deleted", path.display());
                any = true;
            }
            Ok(false) => {}
            Err(error) => diag!("{} is no task's and stays: {error:#}", path.display()),
        }
    }
    // The notes of removals whose tasks are gone (`workspace_discard`).
    for item in fs::read_dir(trash(data)).into_iter().flatten().flatten() {
        let name = item.file_name();
        let note = name.to_str().and_then(|name| name.strip_prefix("records-"));
        if note.is_some_and(|id| !tasks.contains(id)) {
            let _ = fs::remove_file(item.path());
        }
    }
    Ok(any)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn only_old_strays_without_a_repository_go() {
        let root = tempfile::tempdir().unwrap();
        let data = root.path().canonicalize().unwrap();
        let at = data.join("workspaces");
        let task = uuid::Uuid::new_v4().to_string();
        let removed = uuid::Uuid::new_v4().to_string();
        for folder in [
            "target/debug",
            "clone/.git",
            "deep/a/bare.git/objects",
            "deep/a/bare.git/refs",
        ] {
            fs::create_dir_all(at.join(folder)).unwrap();
        }
        for file in [
            "target/debug/app",
            "suite.log",
            "deep/a/bare.git/HEAD",
            ".DS_Store",
        ] {
            fs::write(at.join(file), "x").unwrap();
        }
        fs::create_dir(at.join(&task)).unwrap();
        fs::create_dir_all(at.join(&removed).join("target")).unwrap();
        let outside = data.join("mine");
        fs::write(&outside, "mine").unwrap();
        std::os::unix::fs::symlink(&outside, at.join("link")).unwrap();
        let tasks = HashSet::from([task.clone()]);
        let now = crate::auto_free::now();
        let sweep =
            |now| sweep(&data, &tasks, now, Instant::now() + Duration::from_secs(30)).unwrap();
        assert!(!sweep(now + DAY_MS / 2));
        assert!(sweep(now + DAY_MS + 5000));
        let mut left: Vec<String> = fs::read_dir(&at)
            .unwrap()
            .map(|item| item.unwrap().file_name().into_string().unwrap())
            .collect();
        left.sort();
        let mut kept = vec![".DS_Store".into(), task, "clone".into(), "deep".into()];
        kept.sort();
        assert_eq!(left, kept);
        assert_eq!(fs::read(&outside).unwrap(), b"mine");
        assert_eq!(fs::read_dir(trash(&data)).unwrap().count(), 4);
        crate::workspace_discard::empty_trash(&data);
        assert!(!trash(&data).exists() && outside.exists());
        assert!(!sweep(now + 9 * DAY_MS));
    }
}
