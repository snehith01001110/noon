//! Deleting folders descriptor-relative: never through a symbolic link or across
//! a mount, and whatever their size or depth. `workspace_discard` decides what
//! goes, renames it away first and holds the locks.
use crate::inspection::check_cancelled;
use anyhow::{bail, Result};
use iso_code::restricted::DirectoryIdentity;
use std::{
    collections::BTreeSet,
    ffi::{CStr, CString, OsStr, OsString},
    fs::File,
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::MetadataExt,
        io::{AsRawFd, FromRawFd},
    },
    path::{Component, Path, PathBuf},
    time::Instant,
};
/// Folders deeper than this are moved up before they are emptied: each level
/// holds a file descriptor.
const DEPTH: usize = 100;

fn live(deadline: Instant) -> Result<()> {
    check_cancelled()?;
    if Instant::now() >= deadline {
        bail!("Cleanup file deadline elapsed; remaining files retained");
    }
    Ok(())
}
fn name(value: &OsStr) -> Result<CString> {
    Ok(CString::new(value.as_bytes())?)
}
pub(crate) fn open_at(parent: &File, leaf: &OsStr, directory: bool) -> Result<File> {
    let mut flags = libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK;
    if directory {
        flags |= libc::O_DIRECTORY;
    }
    let fd = unsafe { libc::openat(parent.as_raw_fd(), name(leaf)?.as_ptr(), flags) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(unsafe { File::from_raw_fd(fd) })
}
/// A folder below `root`, however long its path is: one call takes at most PATH_MAX
/// (1,024 bytes on macOS).
pub(crate) fn open_below(root: &File, folder: &Path) -> Result<File> {
    let mut at = None;
    let mut part = PathBuf::new();
    for leaf in folder {
        if part.as_os_str().len() + leaf.len() > 900 {
            at = Some(open_at(
                at.as_ref().unwrap_or(root),
                part.as_os_str(),
                true,
            )?);
            part.clear();
        }
        part.push(leaf);
    }
    open_at(at.as_ref().unwrap_or(root), part.as_os_str(), true)
}
/// A path for a sentence: the middle of a very long one is left out.
pub(crate) fn short(path: &Path) -> String {
    let all: Vec<char> = path.to_string_lossy().chars().collect();
    if all.len() <= 120 {
        return all.into_iter().collect();
    }
    let part = |some: &[char]| some.iter().collect::<String>();
    format!("{}…{}", part(&all[..60]), part(&all[all.len() - 50..]))
}
pub(crate) fn directory(path: &Path) -> Result<File> {
    if !path.is_absolute() {
        bail!("Cleanup directory must be absolute");
    }
    let fd = unsafe {
        libc::open(
            c"/".as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    for component in path.components() {
        match component {
            Component::RootDir => {}
            Component::Normal(n) => file = open_at(&file, n, true)?,
            _ => bail!("Cleanup directory has noncanonical components"),
        }
    }
    Ok(file)
}
struct DirectoryStream(*mut libc::DIR);
impl Drop for DirectoryStream {
    fn drop(&mut self) {
        unsafe {
            libc::closedir(self.0);
        }
    }
}
use crate::platform::errno;
/// What a folder holds, by name, and whether each is a folder itself.
pub(crate) fn entries(file: &File, deadline: Instant) -> Result<Vec<(OsString, bool)>> {
    live(deadline)?;
    let fd = unsafe { libc::fcntl(file.as_raw_fd(), libc::F_DUPFD_CLOEXEC, 0) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let dir = unsafe { libc::fdopendir(fd) };
    if dir.is_null() {
        unsafe {
            libc::close(fd);
        }
        return Err(std::io::Error::last_os_error().into());
    }
    let stream = DirectoryStream(dir);
    unsafe {
        libc::rewinddir(stream.0);
    }
    let mut names = Vec::new();
    loop {
        live(deadline)?;
        unsafe {
            *errno() = 0;
        }
        let item = unsafe { libc::readdir(stream.0) };
        if item.is_null() {
            if unsafe { *errno() } != 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            break;
        }
        let bytes = unsafe { CStr::from_ptr((*item).d_name.as_ptr()) }.to_bytes();
        if bytes == b"." || bytes == b".." {
            continue;
        }
        if bytes.is_empty() || bytes.contains(&b'/') {
            bail!("Invalid cleanup directory entry");
        }
        let name = OsString::from_vec(bytes.to_vec());
        let folder = match unsafe { (*item).d_type } {
            libc::DT_DIR => true,
            // Some filesystems don't say.
            libc::DT_UNKNOWN => lstat_at(file, &name).is_ok_and(|s| is_directory_mode(&s)),
            _ => false,
        };
        names.push((name, folder));
    }
    names.sort();
    Ok(names)
}
fn lstat_at(parent: &File, leaf: &OsStr) -> Result<libc::stat> {
    let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
    if unsafe {
        libc::fstatat(
            parent.as_raw_fd(),
            name(leaf)?.as_ptr(),
            stat.as_mut_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(unsafe { stat.assume_init() })
}
fn is_directory_mode(st: &libc::stat) -> bool {
    st.st_mode & libc::S_IFMT == libc::S_IFDIR
}
fn allocated(st: &libc::stat) -> u64 {
    (st.st_blocks as u64).saturating_mul(512)
}
pub(crate) fn device(file: &File) -> Result<u64> {
    Ok(file.metadata()?.dev())
}
/// `named` as written from `base`, without following a link.
pub(crate) fn resolve(base: &Path, named: &Path) -> PathBuf {
    let mut resolved = if named.is_absolute() {
        PathBuf::new()
    } else {
        base.to_owned()
    };
    for component in named.components() {
        match component {
            Component::RootDir | Component::Prefix(_) => resolved = PathBuf::from("/"),
            Component::CurDir => {}
            Component::ParentDir => {
                resolved.pop();
            }
            Component::Normal(leaf) => resolved.push(leaf),
        }
    }
    resolved
}

/// Space and entries under a folder, read without following links or leaving
/// its filesystem.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Usage {
    pub bytes: u64,
    pub entries: u64,
}

/// Measure a folder, for display. What is on another volume isn't counted.
pub(crate) fn measure(path: &Path, deadline: Instant) -> Result<Usage> {
    let root = directory(path)?;
    let device = device(&root)?;
    let mut usage = Usage::default();
    let mut linked = BTreeSet::new();
    let mut left = vec![PathBuf::new()];
    while let Some(folder) = left.pop() {
        let dir = if folder.as_os_str().is_empty() {
            root.try_clone()?
        } else {
            open_below(&root, &folder)?
        };
        for (leaf, _) in entries(&dir, deadline)? {
            live(deadline)?;
            let stat = lstat_at(&dir, &leaf)?;
            usage.entries += 1;
            if stat.st_dev as u64 != device {
                continue;
            }
            if is_directory_mode(&stat) {
                left.push(folder.join(&leaf));
            } else if stat.st_nlink <= 1 || linked.insert((stat.st_dev as u64, stat.st_ino)) {
                usage.bytes = usage.bytes.saturating_add(allocated(&stat));
            }
        }
    }
    Ok(usage)
}

/// Remove everything inside `dir`, whose device is `device` (descriptor-relative,
/// without following links or crossing mounts). What is nested deeper than `DEPTH`
/// is moved to `top`, where the caller finds it.
fn empty_folder(
    dir: &File,
    top: &File,
    device: u64,
    deadline: Instant,
    depth: usize,
) -> Result<()> {
    // Some build tools leave read-only folders; entries can only be removed
    // from a writable one. Only folders this user owns are changed.
    let metadata = dir.metadata()?;
    let writable = (metadata.mode() & 0o7777 | 0o700) as libc::mode_t;
    if metadata.uid() == unsafe { libc::getuid() }
        && metadata.mode() & 0o300 != 0o300
        && unsafe { libc::fchmod(dir.as_raw_fd(), writable) } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    for (leaf, _) in entries(dir, deadline)? {
        live(deadline)?;
        let stat = lstat_at(dir, &leaf)?;
        if stat.st_dev as u64 != device {
            bail!("Cleanup refuses filesystem mount boundaries; remaining files retained");
        }
        let folder = is_directory_mode(&stat);
        // One nobody may read, enter or move is still this user's to delete.
        if folder && stat.st_mode & 0o700 != 0o700 && stat.st_uid == unsafe { libc::getuid() } {
            unsafe { libc::fchmodat(dir.as_raw_fd(), name(&leaf)?.as_ptr(), 0o700, 0) };
        }
        if folder && depth >= DEPTH {
            let up = OsString::from(format!("deep-{}", crate::ids::Uuid::new_v4()));
            let moved = unsafe {
                libc::renameat(
                    dir.as_raw_fd(),
                    name(&leaf)?.as_ptr(),
                    top.as_raw_fd(),
                    name(&up)?.as_ptr(),
                )
            };
            if moved != 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            continue;
        }
        if folder {
            let child = open_at(dir, &leaf, true)?;
            let opened = child.metadata()?;
            if opened.dev() != stat.st_dev as u64 || opened.ino() != stat.st_ino {
                bail!("A folder changed during cleanup; remaining files retained");
            }
            empty_folder(&child, top, device, deadline, depth + 1)?;
        }
        let flags = if folder { libc::AT_REMOVEDIR } else { 0 };
        if unsafe { libc::unlinkat(dir.as_raw_fd(), name(&leaf)?.as_ptr(), flags) } != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
    }
    Ok(())
}
fn empty(dir: &File, device: u64, deadline: Instant) -> Result<()> {
    while !entries(dir, deadline)?.is_empty() {
        empty_folder(dir, dir, device, deadline, 0)?;
    }
    Ok(())
}

/// Remove an Atlas-owned administrative folder (a task's worktree
/// registration) and everything in it, descriptor-relative. Its parent must
/// still be the identity the caller proved. Returns false if already absent.
pub(crate) fn remove_folder(
    parent: &DirectoryIdentity,
    leaf: &OsStr,
    deadline: Instant,
) -> Result<bool> {
    parent.validate()?;
    let directory_file = directory(&parent.path)?;
    let opened = directory_file.metadata()?;
    if opened.dev() != parent.device || opened.ino() != parent.inode {
        bail!("Registration parent changed; retained");
    }
    let stat = match lstat_at(&directory_file, leaf) {
        Ok(stat) => stat,
        Err(error)
            if error
                .downcast_ref::<std::io::Error>()
                .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) =>
        {
            return Ok(false)
        }
        Err(error) => return Err(error),
    };
    if !is_directory_mode(&stat) || stat.st_dev as u64 != parent.device {
        bail!("Registration is not an original folder; retained");
    }
    let child = open_at(&directory_file, leaf, true)?;
    empty(&child, parent.device, deadline)?;
    if unsafe {
        libc::unlinkat(
            directory_file.as_raw_fd(),
            name(leaf)?.as_ptr(),
            libc::AT_REMOVEDIR,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    directory_file.sync_all()?;
    Ok(true)
}

/// Opened with O_NOFOLLOW, it was a symbolic link.
pub(crate) fn is_link(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<std::io::Error>()
        .is_some_and(|e| e.raw_os_error() == Some(libc::ELOOP))
}
pub(crate) fn not_found(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<std::io::Error>()
        .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound)
}

/// WL4: deletes a workspace already renamed to `trash/leaf`, with whatever it
/// holds: that was judged before and after the rename.
pub(crate) fn remove_discarded(trash: &Path, leaf: &OsStr, deadline: Instant) -> Result<()> {
    let parent = directory(trash)?;
    let device = parent.metadata()?.dev();
    let stat = lstat_at(&parent, leaf)?;
    if !is_directory_mode(&stat) || stat.st_dev as u64 != device {
        bail!("Not a workspace folder; kept");
    }
    empty(&open_at(&parent, leaf, true)?, device, deadline)?;
    if unsafe { libc::unlinkat(parent.as_raw_fd(), name(leaf)?.as_ptr(), libc::AT_REMOVEDIR) } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(())
}

#[cfg(test)]
mod tests;
