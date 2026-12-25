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
};

const HEADER_LIMIT: usize = 256 * 1024;

pub fn remove(workspaces: &[PathBuf]) -> Result<()> {
    if workspaces.is_empty() {
        return Ok(());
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
        remove_claude_projects(&projects, workspaces)
            .context("Removing Claude Code transcripts")?;
        remove_claude_settings(&config.join(".claude.json"), workspaces)
            .context("Removing this task's Claude Code project settings")?;
    }
    if let Some(codex) = crate::codex::home() {
        for folder in ["sessions", "archived_sessions"] {
            remove_codex(&codex.join(folder), workspaces, 3)
                .context("Removing Codex session files")?;
        }
    }
    Ok(())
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

fn remove_codex(root: &Path, workspaces: &[PathBuf], levels: u8) -> io::Result<()> {
    for item in entries(root)?.into_iter().flatten() {
        let item = item?;
        let path = item.path();
        let name = item.file_name();
        let name = name.to_string_lossy();
        if levels != 0 && item.file_type()?.is_dir() && name.bytes().all(|n| n.is_ascii_digit()) {
            remove_codex(&path, workspaces, levels - 1)?;
        } else if name.starts_with("rollout-") && name.ends_with(".jsonl") {
            let Some(file) = regular(&path)? else {
                continue;
            };
            if header(&mut BufReader::new(&file))?.is_some_and(|row| {
                row["type"] == "session_meta" && names_workspace(&row["payload"]["cwd"], workspaces)
            }) && same_file(&path, &file)?
            {
                ignore_missing(fs::remove_file(&path))?;
            }
        }
    }
    Ok(())
}

fn remove_claude_projects(projects: &Path, workspaces: &[PathBuf]) -> io::Result<()> {
    if entries(projects)?.is_none() {
        return Ok(());
    }
    for workspace in workspaces {
        let bucket: String = workspace
            .to_string_lossy()
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
            .collect();
        // The long-name encoding includes a hash. Never guess a prefix match.
        if bucket.len() > 200 {
            continue;
        }
        let root = projects.join(bucket);
        for item in entries(&root)?.into_iter().flatten() {
            let path = item?.path();
            let Some(stem) = path.file_stem().and_then(|id| id.to_str()) else {
                continue;
            };
            if path.extension().is_none_or(|ext| ext != "jsonl")
                || uuid::Uuid::parse_str(stem).is_err()
            {
                continue;
            }
            let Some(file) = regular(&path)? else {
                continue;
            };
            let mut reader = BufReader::new(&file).take(HEADER_LIMIT as u64);
            // Initial queue events can lack cwd. The first recorded cwd is the
            // session's, even if later turns change directory.
            while let Some(row) = header(&mut reader)? {
                if row["cwd"].is_string() {
                    if names_workspace(&row["cwd"], std::slice::from_ref(workspace))
                        && same_file(&path, &file)?
                    {
                        let sidecar = root.join(stem);
                        if entries(&sidecar)?.is_some() {
                            ignore_missing(fs::remove_dir_all(sidecar))?;
                        }
                        ignore_missing(fs::remove_file(&path))?;
                    }
                    break;
                }
            }
        }
        match fs::remove_dir(&root) {
            Err(error) if error.kind() == io::ErrorKind::DirectoryNotEmpty => {}
            result => ignore_missing(result)?,
        }
    }
    Ok(())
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
    // Claude Code uses a directory lock beside the settings file. If it is
    // writing now, leave our removal recorded and retry on the next pass.
    fs::create_dir(&lock).context("Claude Code's settings are locked")?;
    let answer = edit_claude_settings(path, workspaces);
    let unlock = fs::remove_dir(lock);
    answer?;
    unlock?;
    Ok(())
}

fn edit_claude_settings(path: &Path, workspaces: &[PathBuf]) -> Result<()> {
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
        let mut replacement = tempfile::NamedTempFile::new_in(parent)?;
        serde_json::to_writer_pretty(&mut replacement, &state)?;
        replacement.write_all(b"\n")?;
        replacement.as_file().sync_all()?;
        anyhow::ensure!(
            same_file(path, &file)?,
            "Claude Code's settings changed during cleanup"
        );
        replacement.persist(path)?;
    }
    Ok(())
}
