//! NL8: what is in Noon's workspaces folder and is no task's: build output, logs and
//! folders that agents and their tools wrote beside their workspace (`../target`), or at
//! the place of one that was removed. It is Noon's own folder, so nobody else tidies it.
//!
//! A stray goes when nothing in it changed for a day, no program uses it and no task runs.
//! What may be work stays: one that holds a Git repository, and one named as a workspace
//! is, unless this Noon deleted that task (a workspace can have lost its record and its
//! link to the repository). As a workspace is (`workspace_discard`), it is renamed away,
//! looked at once more, and put back if somebody wrote to it meanwhile.
use crate::{
    auto_free::DAY_MS,
    workspace_discard::{put_back, trash, ASIDE},
    workspace_holders,
};
use anyhow::{bail, Context, Result};
use std::{
    collections::HashSet,
    fs,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

/// When anything in `root` last changed (Unix ms), or why it stays. `aside`: `root` was
/// just renamed, which changes its own change time.
fn changed(root: &Path, aside: bool, quiet: &dyn Fn() -> bool, deadline: Instant) -> Result<i64> {
    let top = fs::symlink_metadata(root)?;
    let mut newest = 0;
    let mut left: Vec<PathBuf> = vec![root.to_owned()];
    while let Some(path) = left.pop() {
        if Instant::now() > deadline {
            bail!("it is too large to look through in time");
        }
        if !quiet() {
            bail!("a task runs");
        }
        let meta = fs::symlink_metadata(&path)?;
        // An unpacked file keeps its old modification time, not its change time.
        let renamed = aside && path == root;
        let at = if renamed { 0 } else { meta.ctime() };
        newest = newest.max(meta.mtime().max(at) * 1000);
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
/// there was any. `removed`: the tasks this Noon deleted; `now` is in Unix ms; `quiet` says
/// whether still no task runs.
pub fn sweep(
    data: &Path,
    tasks: &HashSet<String>,
    removed: &HashSet<String>,
    now: i64,
    quiet: &dyn Fn() -> bool,
) -> Result<bool> {
    let mut any = false;
    for item in fs::read_dir(data.join("workspaces"))? {
        let item = item?;
        let (name, path) = (item.file_name(), item.path());
        // Finder writes its own again.
        if name == ".DS_Store" || name.to_str().is_some_and(|name| tasks.contains(name)) {
            continue;
        }
        // Each its own time: a huge one doesn't keep the others.
        let deadline = Instant::now() + Duration::from_secs(120);
        let settled = |path: &Path, aside| -> Result<bool> {
            if now - changed(path, aside, quiet, deadline)? < DAY_MS {
                return Ok(false);
            }
            if let Some((pid, name)) = workspace_holders::using(path, 1)?.first() {
                bail!("{name} ({pid}) uses it");
            }
            Ok(true)
        };
        let gone = (|| {
            let name = name.to_str().context("its name isn't text")?;
            if crate::ids::Uuid::parse_str(name).is_ok() && !removed.contains(name) {
                bail!("it is named as a task's workspace is, and Noon didn't delete that task");
            }
            if !settled(&path, false)? {
                return Ok(false);
            }
            fs::create_dir_all(trash(data))?;
            let aside = trash(data).join(format!("{ASIDE}{name}"));
            if fs::symlink_metadata(&aside).is_ok() {
                bail!("something is at {}", aside.display());
            }
            fs::rename(&path, &aside)?;
            let still = settled(&aside, true).map(|still| still && quiet());
            if !matches!(still, Ok(true)) {
                put_back(data, name)?;
                return still;
            }
            let to = trash(data).join(crate::ids::Uuid::new_v4().to_string());
            fs::rename(&aside, &to)?;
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

    #[test]
    fn only_old_strays_without_a_repository_go() {
        let root = tempfile::tempdir().unwrap();
        let data = root.path().canonicalize().unwrap();
        let at = data.join("workspaces");
        let task = crate::ids::Uuid::new_v4().to_string();
        let removed = crate::ids::Uuid::new_v4().to_string();
        let lost = crate::ids::Uuid::new_v4().to_string();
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
        // A workspace without its record and its link.
        fs::create_dir(at.join(&lost)).unwrap();
        fs::write(at.join(&lost).join("open.txt"), "work").unwrap();
        let outside = data.join("mine");
        fs::write(&outside, "mine").unwrap();
        std::os::unix::fs::symlink(&outside, at.join("link")).unwrap();
        let tasks = HashSet::from([task.clone()]);
        let now = crate::auto_free::now();
        let known = HashSet::from([removed]);
        let sweep_if =
            |now, quiet: &dyn Fn() -> bool| sweep(&data, &tasks, &known, now, quiet).unwrap();
        let sweep = |now| sweep_if(now, &|| true);
        assert!(!sweep(now + DAY_MS / 2));
        // From each sweep, not the start: what is put back or written again is as new as
        // that, and a busy Mac takes a while between them.
        let tomorrow = || crate::auto_free::now() + DAY_MS + 5000;
        // While it is judged a second time, a task starts, or somebody writes: it is back.
        let aside = trash(&data).join("checking-target");
        assert!(!sweep_if(tomorrow(), &|| {
            !trash(&data).exists() && at.join("target").exists()
        }));
        let write = || {
            if aside.exists() {
                fs::write(aside.join("debug/new"), "x").unwrap();
                let times = fs::FileTimes::new()
                    .set_modified(std::time::SystemTime::now() + Duration::from_secs(2 * 86400));
                let file = fs::File::options()
                    .write(true)
                    .open(aside.join("debug/new"));
                file.unwrap().set_times(times).unwrap();
            }
            true
        };
        sweep_if(tomorrow(), &write);
        assert!(at.join("target/debug/app").exists() && at.join("target/debug/new").exists());
        fs::remove_file(at.join("target/debug/new")).unwrap();
        // A runtime killed there: back at the next start.
        fs::create_dir_all(trash(&data)).unwrap();
        fs::rename(at.join("target"), &aside).unwrap();
        crate::workspace_discard::put_back_all(&data);
        assert!(at.join("target/debug/app").exists() && !aside.exists());
        crate::workspace_discard::empty_trash(&data);
        fs::write(at.join("suite.log"), "x").unwrap();
        assert!(sweep(tomorrow()));
        let mut left: Vec<String> = fs::read_dir(&at)
            .unwrap()
            .map(|item| item.unwrap().file_name().into_string().unwrap())
            .collect();
        left.sort();
        let mut kept = vec![
            ".DS_Store".into(),
            task,
            lost,
            "clone".into(),
            "deep".into(),
        ];
        kept.sort();
        assert_eq!(left, kept);
        assert_eq!(fs::read(&outside).unwrap(), b"mine");
        assert_eq!(fs::read_dir(trash(&data)).unwrap().count(), 2);
        crate::workspace_discard::empty_trash(&data);
        assert!(!trash(&data).exists() && outside.exists());
        assert!(!sweep(now + 9 * DAY_MS));
    }
}
