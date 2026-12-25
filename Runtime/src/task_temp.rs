//! NL11: temporary data owned by one task, on the same host as its workspace.
use anyhow::{ensure, Context, Result};
use std::{
    fs,
    io::ErrorKind,
    os::unix::fs::{DirBuilderExt, MetadataExt},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const FOLDER: &str = "task-temp";

fn private_directory(path: &Path) -> Result<()> {
    match fs::DirBuilder::new().mode(0o700).create(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == ErrorKind::AlreadyExists => {
            let metadata = fs::symlink_metadata(path)?;
            ensure!(
                metadata.is_dir()
                    && metadata.uid() == unsafe { libc::geteuid() }
                    && metadata.mode() & 0o077 == 0,
                "The task temporary directory is not private"
            );
            Ok(())
        }
        Err(error) => Err(error.into()),
    }
}

pub fn apply(
    command: &mut portable_pty::CommandBuilder,
    session: &crate::database::Session,
    data: Option<&str>,
) -> Result<()> {
    command.env("ATLAS_SESSION_ID", &session.id);
    if let Some(data) = data {
        let temp = prepare(Path::new(data), &session.id)
            .context("Creating the task's temporary folder")?;
        command.env("TMPDIR", &temp);
        if session.integration.as_deref() == Some("claude_hooks") {
            command.env("CLAUDE_CODE_TMPDIR", &temp);
        }
    }
    Ok(())
}

fn prepare(data: &Path, id: &str) -> Result<PathBuf> {
    uuid::Uuid::parse_str(id)?;
    let parent = data.join(FOLDER);
    private_directory(&parent)?;
    let path = parent.join(id);
    private_directory(&path)?;
    Ok(path)
}

pub fn check_unused(data: &Path, id: &str) -> Result<()> {
    uuid::Uuid::parse_str(id)?;
    let folder = data.join(FOLDER).join(id);
    if crate::workspace_loss::folder_exists(&folder)? {
        ensure!(
            crate::workspace_holders::using(&folder, 1)?.is_empty(),
            "A program is using this task's temporary files"
        );
    }
    Ok(())
}

pub fn remove(data: &Path, id: &str) -> Result<()> {
    uuid::Uuid::parse_str(id)?;
    let parent = data.join(FOLDER);
    let deadline = Instant::now() + Duration::from_secs(120);
    match crate::workspace_cleanup_files::remove_discarded(&parent, id.as_ref(), deadline) {
        Err(error) if crate::workspace_cleanup_files::not_found(&error) => Ok(()),
        result => result,
    }
}
