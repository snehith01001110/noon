//! NL11: temporary data owned by one task, on the same host as its workspace.
use anyhow::{ensure, Result};
use std::{
    fs,
    io::ErrorKind,
    os::unix::fs::{symlink, DirBuilderExt, MetadataExt},
    path::{Path, PathBuf},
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

/// A stable short name for tools that put Unix sockets under TMPDIR. The
/// data stays under Noon's own folder across stops and resumes.
fn aliases() -> PathBuf {
    PathBuf::from(format!("/tmp/noon-tmp-{}", unsafe { libc::geteuid() }))
}

fn short_path(data: &Path, id: &str) -> Result<PathBuf> {
    let folder = prepare(data, id)?;
    let root = aliases();
    private_directory(&root)?;
    let alias = root.join(id);
    let linked = symlink(&folder, &alias).or_else(|error| {
        if error.kind() != ErrorKind::NotFound {
            return Err(error);
        }
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&root)
            .or_else(|error| {
                if error.kind() == ErrorKind::AlreadyExists && owned_aliases(&root) {
                    Ok(())
                } else {
                    Err(error)
                }
            })?;
        symlink(&folder, &alias)
    });
    match linked {
        Ok(()) => {}
        Err(error) if error.kind() == ErrorKind::AlreadyExists => {
            ensure!(
                fs::read_link(&alias)? == folder,
                "A different task owns this temporary path"
            );
        }
        Err(error) => return Err(error.into()),
    }
    Ok(alias)
}

fn owned_aliases(root: &Path) -> bool {
    fs::symlink_metadata(root).is_ok_and(|metadata| {
        metadata.is_dir()
            && metadata.uid() == unsafe { libc::geteuid() }
            && metadata.mode() & 0o077 == 0
    })
}

/// Recover dangling links after data belonging to this installation was
/// deleted by hand. A different Noon data directory has its own targets.
pub fn sweep(data: &Path) {
    let root = aliases();
    if !owned_aliases(&root) {
        return;
    }
    let Ok(entries) = fs::read_dir(&root) else {
        return;
    };
    for item in entries.flatten() {
        let name = item.file_name();
        let Some(id) = name.to_str().filter(|id| uuid::Uuid::parse_str(id).is_ok()) else {
            continue;
        };
        let folder = data.join(FOLDER).join(id);
        if fs::symlink_metadata(&folder).is_err_and(|error| error.kind() == ErrorKind::NotFound) {
            let _ = remove_alias(&folder, id);
        }
    }
}

fn remove_alias(folder: &Path, id: &str) -> Result<()> {
    let root = aliases();
    if !owned_aliases(&root) {
        return Ok(());
    }
    let alias = root.join(id);
    match fs::read_link(&alias) {
        Ok(target) if target == folder => {
            fs::remove_file(alias)?;
            let _ = fs::remove_dir(root);
        }
        Ok(_) => {}
        Err(error) if error.kind() == ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(())
}

pub struct Paths<'a> {
    pub data: Option<&'a Path>,
    id: &'a str,
    primary: Option<PathBuf>,
}

impl<'a> Paths<'a> {
    pub fn new(data: Option<&'a str>, id: &'a str) -> Result<Self> {
        let data = data.map(Path::new);
        Ok(Self {
            data,
            id,
            primary: data.map(|data| short_path(data, id)).transpose()?,
        })
    }

    pub fn for_copy(&self, id: &str) -> Result<Option<PathBuf>> {
        self.data
            .filter(|_| id != self.id)
            .map(|data| short_path(data, id))
            .transpose()
    }

    pub fn primary(&self) -> Option<&Path> {
        self.primary.as_deref()
    }

    pub fn apply(&self, command: &mut portable_pty::CommandBuilder, integration: Option<&str>) {
        command.env("ATLAS_SESSION_ID", self.id);
        if let Some(temp) = self.primary() {
            command.env("TMPDIR", temp);
            if integration == Some("claude_hooks") {
                command.env("CLAUDE_CODE_TMPDIR", temp);
            }
        }
    }
}

fn prepare(data: &Path, id: &str) -> Result<PathBuf> {
    uuid::Uuid::parse_str(id)?;
    let parent = data.join(FOLDER);
    private_directory(&parent)?;
    let path = parent.join(id);
    private_directory(&path)?;
    Ok(path)
}

fn refuse_holder(folder: &Path) -> Result<()> {
    ensure!(
        crate::workspace_holders::using(folder, 1)?.is_empty(),
        "A program is using this task's temporary files"
    );
    Ok(())
}

pub fn check_unused(data: &Path, id: &str) -> Result<()> {
    uuid::Uuid::parse_str(id)?;
    let parent = data.join(FOLDER);
    if crate::workspace_loss::folder_exists(&parent)? {
        let folder = parent.join(id);
        if crate::workspace_loss::folder_exists(&folder)? {
            refuse_holder(&folder)?;
        }
    }
    Ok(())
}

pub fn remove(data: &Path, id: &str) -> Result<()> {
    uuid::Uuid::parse_str(id)?;
    let parent = data.join(FOLDER);
    let folder = parent.join(id);
    let trash = crate::workspace_discard::trash(data);
    let aside = trash.join(format!("temp-checking-{id}"));
    if crate::workspace_loss::folder_exists(&parent)?
        && crate::workspace_loss::folder_exists(&folder)?
    {
        refuse_holder(&folder)?;
        fs::create_dir_all(&trash)?;
        ensure!(
            !crate::workspace_loss::folder_exists(&aside)?,
            "Two temporary folders for the task require attention"
        );
        fs::rename(&folder, &aside)?;
        crate::workspace_discard::step("task_temp_aside");
    }
    if crate::workspace_loss::folder_exists(&aside)? {
        // A process that opened the folder just before the rename keeps it.
        if let Err(error) = refuse_holder(&aside) {
            fs::rename(&aside, &folder)?;
            return Err(error);
        }
        let removed = trash.join(format!("{id}.temp.{}", uuid::Uuid::new_v4()));
        fs::rename(&aside, removed)?;
    }
    remove_alias(&folder, id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_unix_socket_fits_even_when_the_data_directory_is_long() -> Result<()> {
        let fixture = tempfile::tempdir()?;
        let data = fixture.path().join("long".repeat(35));
        fs::create_dir(&data)?;
        let id = uuid::Uuid::new_v4().to_string();
        let alias = short_path(&data, &id)?;
        let socket = alias.join("agent.sock");
        let _listener = std::os::unix::net::UnixDatagram::bind(&socket)?;
        assert!(data.join(FOLDER).join(&id).join("agent.sock").exists());
        assert_eq!(short_path(&data, &id)?, alias);
        remove(&data, &id)?;
        assert!(fs::symlink_metadata(alias).is_err());
        Ok(())
    }
}
