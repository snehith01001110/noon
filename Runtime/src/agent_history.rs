//! Provider-owned history belongs to the task whose exact workspace it names.
//! Only look at session headers, never at prompts or replies.
use anyhow::{Context, Result};
use serde_json::Value;
use std::{
    ffi::OsString,
    fs::{self, File, OpenOptions},
    io::{self, BufRead, BufReader, Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    time::Duration,
};

mod codex;

const HEADER_LIMIT: usize = 256 * 1024;

pub fn remove(workspaces: &[PathBuf]) -> Result<bool> {
    if workspaces.is_empty() {
        return Ok(false);
    }
    // A recorded deletion can be replayed while startup is still loading the login shell.
    let _ = crate::login_env::environment();
    let variable = |name| {
        crate::login_env::variable_now(name)
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
    };
    let home = variable("HOME");
    let claude = variable("CLAUDE_CONFIG_DIR");
    if let Some(config) = claude.as_ref().or(home.as_ref()) {
        let projects = match claude.as_ref() {
            Some(root) => root.join("projects"),
            None => config.join(".claude/projects"),
        };
        let override_bucket = claude
            .as_ref()
            .and_then(|_| crate::login_env::variable_now("CLAUDE_CODE_PROJECT_DIR_NAME"));
        remove_claude_projects(&projects, workspaces, override_bucket.as_deref())
            .context("Removing Claude Code transcripts")?;
        remove_claude_settings(&config.join(".claude.json"), workspaces)
            .context("Removing this task's Claude Code project settings")?;
    }
    if let Some(codex) = crate::codex::home() {
        return codex::remove(&codex, workspaces).context("Removing Codex session files");
    }
    Ok(false)
}

// Do not follow a provider history symlink or open a special file.
fn regular(path: &Path) -> io::Result<Option<File>> {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.is_file() => {}
        Ok(_) => return Ok(None),
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error),
    }
    match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
    {
        Ok(file) if file.metadata()?.is_file() => Ok(Some(file)),
        Ok(_) => Ok(None),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

fn entries(path: &Path) -> io::Result<Option<fs::ReadDir>> {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.is_dir() => fs::read_dir(path).map(Some),
        Ok(_) => Ok(None),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

fn same_file(path: &Path, open: &File) -> io::Result<bool> {
    let expected = open.metadata()?;
    match fs::symlink_metadata(path) {
        Ok(found) => Ok(found.dev() == expected.dev() && found.ino() == expected.ino()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error),
    }
}

fn ignore_missing(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

fn header(reader: &mut impl BufRead) -> io::Result<Option<Value>> {
    let mut line = Vec::new();
    reader
        .take(HEADER_LIMIT as u64)
        .read_until(b'\n', &mut line)?;
    Ok((line.len() < HEADER_LIMIT)
        .then(|| serde_json::from_slice(&line).ok())
        .flatten())
}

fn names_workspace(cwd: &Value, workspaces: &[PathBuf]) -> bool {
    cwd.as_str().is_some_and(|cwd| {
        workspaces
            .iter()
            .any(|path| path.as_os_str().as_bytes() == cwd.as_bytes())
    })
}

fn remove_claude_projects(
    projects: &Path,
    workspaces: &[PathBuf],
    override_bucket: Option<&std::ffi::OsStr>,
) -> io::Result<()> {
    let encoded: Vec<_> = workspaces
        .iter()
        .map(|workspace| {
            (
                workspace,
                workspace
                    .to_string_lossy()
                    .chars()
                    .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
                    .collect::<String>(),
            )
        })
        .collect();
    for bucket in entries(projects)?.into_iter().flatten() {
        let bucket = bucket?;
        let name = bucket.file_name();
        let candidates: Vec<_> = encoded
            .iter()
            .filter(|(_, slug)| {
                if let Some(prefix) = slug.get(..200).filter(|_| slug.len() > 200) {
                    name.as_bytes().starts_with(prefix.as_bytes())
                } else {
                    name.as_bytes() == slug.as_bytes()
                }
            })
            .map(|(path, _)| (*path).clone())
            .collect();
        let overridden = Some(name.as_os_str()) == override_bucket;
        if candidates.is_empty() && !overridden {
            continue;
        }
        let root = bucket.path();
        let mut removed = false;
        for item in entries(&root)?.into_iter().flatten() {
            let path = item?.path();
            let Some(stem) = claude_session_id(&path) else {
                continue;
            };
            let Some(file) = regular(&path)? else {
                continue;
            };
            let mut reader = BufReader::new(&file).take(HEADER_LIMIT as u64);
            // A copied fork prefix can still name its source session. Require
            // the transcript's own ID as well as its bucket and exact cwd.
            while let Some(row) = header(&mut reader)? {
                if row["sessionId"] != stem
                    || !row["cwd"].is_string()
                    || !row["forkedFrom"].is_null()
                {
                    continue;
                }
                if (names_workspace(&row["cwd"], &candidates)
                    || overridden && names_workspace(&row["cwd"], workspaces))
                    && same_file(&path, &file)?
                {
                    if path
                        .file_name()
                        .is_some_and(|name| name == format!("{stem}.jsonl").as_str())
                    {
                        let sidecar = root.join(stem);
                        if entries(&sidecar)?.is_some() {
                            ignore_missing(fs::remove_dir_all(sidecar))?;
                        }
                    }
                    ignore_missing(fs::remove_file(&path))?;
                    removed = true;
                }
                break;
            }
        }
        if removed {
            match fs::remove_dir(&root) {
                Err(error) if error.kind() == io::ErrorKind::DirectoryNotEmpty => {}
                result => ignore_missing(result)?,
            }
        }
    }
    Ok(())
}

fn claude_session_id(path: &Path) -> Option<&str> {
    let name = path.file_name()?.to_str()?;
    let id = name.get(..36)?;
    crate::ids::Uuid::parse_str(id).ok()?;
    let ending = &name[36..];
    (ending == ".jsonl"
        || (ending.starts_with(".orphaned-") && ending.ends_with(".jsonl"))
        || ending.starts_with(".jsonl.superseded-"))
    .then_some(id)
}

fn remove_claude_settings(path: &Path, workspaces: &[PathBuf]) -> Result<()> {
    let Some(file) = regular(path)? else {
        return Ok(());
    };
    let state: Value = serde_json::from_reader(BufReader::new(file))?;
    if !workspaces.iter().any(|workspace| {
        workspace
            .to_str()
            .is_some_and(|workspace| state["projects"].get(workspace).is_some())
    }) {
        return Ok(());
    }
    let mut lock = OsString::from(path);
    lock.push(".lock");
    let lock = PathBuf::from(lock);
    let lease = ClaudeLease::take(lock)?;
    crate::workspace_discard::step("agent_history_locked");
    edit_claude_settings(path, workspaces, &lease)
}

struct ClaudeLease {
    path: PathBuf,
    directory: File,
}

impl ClaudeLease {
    fn take(path: PathBuf) -> Result<Self> {
        acquire_claude_lock(&path)?;
        let directory = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(&path)?;
        Ok(Self { path, directory })
    }

    fn check(&self) -> Result<()> {
        // Claude can reclaim its lease after ten seconds. Do not publish
        // if our short read/modify/write was suspended or the lease changed.
        anyhow::ensure!(
            self.directory.metadata()?.modified()?.elapsed()? < Duration::from_secs(8)
                && same_file(&self.path, &self.directory)?,
            "Claude Code's settings lease expired"
        );
        Ok(())
    }
}

impl Drop for ClaudeLease {
    fn drop(&mut self) {
        if self.check().is_ok() {
            let _ = fs::remove_dir(&self.path);
        }
    }
}

/// Claude Code uses an empty directory as a lease and updates its mtime while
/// held. Give a live holder room, and recover a lease left by a killed runtime.
fn acquire_claude_lock(lock: &Path) -> Result<()> {
    match fs::create_dir(lock) {
        Ok(()) => return Ok(()),
        Err(error) if error.kind() != io::ErrorKind::AlreadyExists => return Err(error.into()),
        Err(_) => {}
    }
    let held = fs::symlink_metadata(lock)?;
    let expired = held.is_dir()
        && held
            .modified()?
            .elapsed()
            .is_ok_and(|age| age >= Duration::from_secs(30));
    anyhow::ensure!(expired, "Claude Code's settings are locked");
    let current = fs::symlink_metadata(lock)?;
    anyhow::ensure!(
        current.ino() == held.ino()
            && current.dev() == held.dev()
            && current.modified()? == held.modified()?,
        "Claude Code's settings are locked"
    );
    fs::remove_dir(lock).context("Claude Code's stale settings lock couldn't be cleared")?;
    fs::create_dir(lock).context("Claude Code's settings are locked")?;
    Ok(())
}

fn edit_claude_settings(path: &Path, workspaces: &[PathBuf], lease: &ClaudeLease) -> Result<()> {
    let Some(file) = regular(path)? else {
        return Ok(());
    };
    let mut state: Value = serde_json::from_reader(BufReader::new(&file))?;
    let Some(projects) = state["projects"].as_object_mut() else {
        return Ok(());
    };
    let before = projects.len();
    for workspace in workspaces {
        if let Some(path) = workspace.to_str() {
            projects.remove(path);
        }
    }
    if before != projects.len() {
        let parent = path
            .parent()
            .context("Claude Code's settings have no parent folder")?;
        let mut replacement = crate::scratch::NamedFile::new_in(parent)?;
        serde_json::to_writer_pretty(replacement.file(), &state)?;
        replacement.file().write_all(b"\n")?;
        replacement.file().sync_all()?;
        anyhow::ensure!(
            same_file(path, &file)?,
            "Claude Code's settings changed during cleanup"
        );
        lease.check()?;
        replacement.persist(path)?;
    }
    Ok(())
}
