//! Explicit host removal. Lock the helper's data, refuse projects/workspaces,
//! and move the old installation aside atomically before deleting it. A new
//! connection can create a new ~/.noon without racing the old deletion.
use anyhow::{bail, Context, Result};
use std::{
    ffi::CString,
    fs::{self, File, OpenOptions},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::AsRawFd,
    },
    path::PathBuf,
};

#[derive(Debug)]
pub struct Busy;
impl std::fmt::Display for Busy {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Noon's helper is still running; its data was kept")
    }
}
impl std::error::Error for Busy {}

pub fn run() -> Result<()> {
    let home = PathBuf::from(std::env::var("HOME").context("This computer has no home folder")?);
    if !home.is_absolute() {
        bail!("The home folder must be absolute");
    }
    let home = home.canonicalize()?;
    let root = home.join(".noon");
    let before = match fs::symlink_metadata(&root) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            println!("{{\"removed\":true,\"already_absent\":true}}");
            return Ok(());
        }
        other => other?,
    };
    if !before.is_dir()
        || before.file_type().is_symlink()
        || before.uid() != unsafe { libc::geteuid() }
    {
        bail!(
            "Noon's installation folder has unexpected ownership or is a link; nothing was removed"
        );
    }
    let data = root.join("data");
    fs::create_dir_all(&data)?;
    let data_before = fs::symlink_metadata(&data)?;
    if !data_before.is_dir() || data_before.file_type().is_symlink() {
        bail!("Noon's data folder is a link; nothing was removed");
    }
    let owner = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(data.join("runtime.lock"))?;
    if unsafe { libc::flock(owner.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err(Busy.into());
    }
    let database = data.join("atlas.sqlite3");
    if database.exists() {
        let db = crate::database::Database::open_read_only(&database)?;
        let projects: i64 =
            db.0.query_row("SELECT count(*) FROM projects", [], |row| row.get(0))?;
        if projects != 0 {
            bail!("Remove this computer's projects before removing Noon's data");
        }
        for session in db.sessions()? {
            if !matches!(
                session.state.as_str(),
                "stopped" | "exited" | "failed" | "interrupted"
            ) {
                bail!("Finish this computer's tasks before removing Noon's data");
            }
            if !session.workspace.is_empty() && fs::symlink_metadata(&session.workspace).is_ok() {
                bail!("Clean up this computer's retained workspaces before removing Noon's data");
            }
        }
    }
    let workspaces = data.join("workspaces");
    if fs::symlink_metadata(&workspaces).is_ok()
        && (workspaces.is_symlink() || fs::read_dir(&workspaces)?.next().is_some())
    {
        bail!("Clean up this computer's retained workspaces before removing Noon's data");
    }
    let current = fs::symlink_metadata(&root)?;
    let current_data = fs::symlink_metadata(&data)?;
    if (current.dev(), current.ino()) != (before.dev(), before.ino())
        || (current_data.dev(), current_data.ino()) != (data_before.dev(), data_before.ino())
    {
        bail!("Noon's installation changed during removal; its files were kept");
    }
    let name = format!(".noon-removing-{}", crate::ids::Uuid::new_v4());
    let parent = File::open(&home)?;
    crate::platform::rename_new(
        &parent,
        &CString::new(".noon")?,
        &CString::new(name.as_str())?,
    )?;
    parent.sync_all()?;
    let moved = home.join(&name);
    fs::remove_dir_all(&moved).with_context(|| {
        format!(
            "Removal stopped; the remaining old files are in {}",
            moved.display()
        )
    })?;
    parent.sync_all()?;
    println!("{{\"removed\":true}}");
    Ok(())
}
