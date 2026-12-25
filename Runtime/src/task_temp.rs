//! NL11: temporary data owned by one task, on the same host as its workspace.
use anyhow::{ensure, Context, Result};
use std::{
    fs,
    io::ErrorKind,
    os::unix::{
        fs::{symlink, DirBuilderExt, MetadataExt},
        net::UnixDatagram,
    },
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

/// A short private alias for tools that put Unix sockets under TMPDIR.
pub struct Alias {
    alias: PathBuf,
    _directory: crate::private_tmp::Folder,
    _listener: UnixDatagram,
}

impl Alias {
    fn make(data: &Path, id: &str) -> Result<Self> {
        let folder = prepare(data, id).context("Creating the task's temporary folder")?;
        let directory = crate::private_tmp::Folder::create("atlas-task-")?;
        let listener = UnixDatagram::bind(directory.path().join("alive.sock"))?;
        let alias = directory.path().join("tmp");
        symlink(folder, &alias)?;
        Ok(Self {
            alias,
            _directory: directory,
            _listener: listener,
        })
    }

    pub fn path(&self) -> &Path {
        &self.alias
    }
}

pub struct Paths<'a> {
    pub data: Option<&'a Path>,
    id: &'a str,
    primary: Option<Alias>,
}

impl<'a> Paths<'a> {
    pub fn new(data: Option<&'a str>, id: &'a str) -> Result<Self> {
        let data = data.map(Path::new);
        Ok(Self {
            data,
            id,
            primary: data.map(|data| Alias::make(data, id)).transpose()?,
        })
    }

    pub fn for_copy(&self, id: &str) -> Result<Option<Alias>> {
        self.data
            .filter(|_| id != self.id)
            .map(|data| Alias::make(data, id))
            .transpose()
    }

    pub fn primary(&self) -> Option<&Path> {
        self.primary.as_ref().map(Alias::path)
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
    let aside = trash.join(format!("checking-temp-{id}"));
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
    Ok(())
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
        let alias = Alias::make(&data, &id)?;
        let socket = alias.path().join("agent.sock");
        let _listener = UnixDatagram::bind(&socket)?;
        assert!(data.join(FOLDER).join(id).join("agent.sock").exists());
        let short = alias.path().to_owned();
        drop(alias);
        assert!(!short.exists());
        Ok(())
    }
}
