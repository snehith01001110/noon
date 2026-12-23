//! Deleting folders descriptor-relative: never through a symbolic link, across
//! a mount, or into another repository's worktree. `workspace_discard` decides
//! what goes, renames it away first and holds the locks.
use crate::inspection::check_cancelled;
use anyhow::{bail, Context, Result};
use iso_code::restricted::DirectoryIdentity;
use std::{
    collections::BTreeSet,
    ffi::{CStr, CString, OsStr, OsString},
    fs::File,
    io::Read,
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::MetadataExt,
        io::{AsRawFd, FromRawFd},
    },
    path::{Component, Path, PathBuf},
    time::Instant,
};
/// Entries inside one disposable folder, and in one of its directories.
pub(crate) const DISPOSABLE_LIMIT: u64 = 2_000_000;
const DISPOSABLE_DEPTH: usize = 120;
/// The longest link target read (PATH_MAX on macOS is 1,024, on Linux 4,096).
const LINK_LIMIT: usize = 8192;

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
fn open_at(parent: &File, leaf: &OsStr, directory: bool) -> Result<File> {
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
fn directory(path: &Path) -> Result<File> {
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
fn children_up_to(file: &File, deadline: Instant, limit: usize) -> Result<Vec<OsString>> {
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
        names.push(OsString::from_vec(bytes.to_vec()));
        if names.len() > limit {
            bail!("Cleanup entry limit exceeded; retained");
        }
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
/// WL2: whether `folder` (workspace-relative, inside `workspace`) is a linked
/// worktree or submodule checkout of a repository that lives outside the
/// workspace: its `.git` is a file naming a Git directory elsewhere. Such a
/// folder is that repository's, registered there and perhaps holding
/// uncommitted work, so an ignored folder holding one is never deleted
/// wholesale. A repository of its own (`.git` is a folder: a clone, a
/// package-manager checkout, a test fixture) and a worktree of one inside the
/// workspace are ignored content like any other. The path is compared as
/// written: no link is followed.
fn outside_worktree(dir: &File, workspace: &Path, folder: &Path) -> Result<bool> {
    let stat = lstat_at(dir, OsStr::new(".git"))?;
    if stat.st_mode & libc::S_IFMT != libc::S_IFREG {
        return Ok(false);
    }
    let mut text = Vec::new();
    open_at(dir, OsStr::new(".git"), false)?
        .take(LINK_LIMIT as u64 + 16)
        .read_to_end(&mut text)?;
    let Some(named) = text.strip_prefix(b"gitdir: ") else {
        return Ok(false);
    };
    let named = named.strip_suffix(b"\n").unwrap_or(named);
    if named.len() > LINK_LIMIT {
        return Ok(true);
    }
    let resolved = resolve(&workspace.join(folder), Path::new(OsStr::from_bytes(named)));
    Ok(!resolved.starts_with(workspace) && !own_submodule(&resolved, workspace))
}

/// A submodule of the workspace itself: its repository is in the workspace's own
/// registration (`…/worktrees/<task>/modules/…`; the task's id names no other).
/// The cleanup's proof refuses these before it gets here.
fn own_submodule(resolved: &Path, workspace: &Path) -> bool {
    let Some(task) = workspace.file_name().map(OsStr::as_bytes) else {
        return false;
    };
    let parts: Vec<&[u8]> = resolved.iter().map(OsStr::as_bytes).collect();
    parts
        .windows(3)
        .any(|w| w[0] == b"worktrees" && w[1].starts_with(task) && w[2] == b"modules")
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

/// Measure `path` (a workspace or one of its disposable folders). With
/// `disposable`, refuse what cleanup must not delete wholesale: a worktree of
/// a repository outside the workspace (`outside_worktree`), a mount, or
/// excessive depth. `relative` places `path` inside its workspace.
pub(crate) fn measure(
    path: &Path,
    relative: &Path,
    deadline: Instant,
    disposable: bool,
) -> Result<Usage> {
    let root = directory(path)?;
    let device = root.metadata()?.dev();
    let mut usage = Usage::default();
    let mut linked = BTreeSet::new();
    // `path` ends with `relative`: what precedes it is the workspace.
    let workspace = path
        .ancestors()
        .nth(relative.components().count())
        .context("Disposable folder lies outside its workspace")?;
    measure_in(
        &root,
        workspace,
        relative,
        device,
        deadline,
        0,
        disposable,
        &mut usage,
        &mut linked,
    )?;
    Ok(usage)
}

#[allow(clippy::too_many_arguments)] // Recursive walk state.
fn measure_in(
    dir: &File,
    workspace: &Path,
    relative: &Path,
    device: u64,
    deadline: Instant,
    depth: usize,
    disposable: bool,
    usage: &mut Usage,
    linked: &mut BTreeSet<(u64, u64)>,
) -> Result<()> {
    if depth > DISPOSABLE_DEPTH {
        bail!(Uncleanable(
            "A folder is nested too deeply for cleanup; retained".into()
        ));
    }
    for leaf in children_up_to(dir, deadline, DISPOSABLE_LIMIT as usize)? {
        live(deadline)?;
        let path = relative.join(&leaf);
        let stat = lstat_at(dir, &leaf)?;
        usage.entries += 1;
        if usage.entries > DISPOSABLE_LIMIT {
            bail!(Uncleanable(format!(
                "{} holds more than {DISPOSABLE_LIMIT} entries; retained",
                relative.display()
            )));
        }
        if disposable && leaf == ".git" && outside_worktree(dir, workspace, relative)? {
            bail!(Uncleanable(format!(
                "{} is a worktree of a repository outside this workspace; retained",
                relative.display()
            )));
        }
        if stat.st_dev as u64 != device {
            if disposable {
                bail!(Uncleanable(format!(
                    "{} contains a mounted volume; retained",
                    relative.display()
                )));
            }
            continue;
        }
        if is_directory_mode(&stat) {
            let child = open_at(dir, &leaf, true)?;
            measure_in(
                &child,
                workspace,
                &path,
                device,
                deadline,
                depth + 1,
                disposable,
                usage,
                linked,
            )?;
        } else if stat.st_nlink <= 1 || linked.insert((stat.st_dev as u64, stat.st_ino)) {
            usage.bytes = usage.bytes.saturating_add(allocated(&stat));
        }
    }
    Ok(())
}

/// A refusal reason for content cleanup must not delete wholesale.
#[derive(Debug)]
pub(crate) struct Uncleanable(pub String);
impl std::fmt::Display for Uncleanable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for Uncleanable {}

/// Remove everything inside `dir` (descriptor-relative, without following
/// links or crossing mounts). `check` runs every 1,000 entries. Returns bytes.
/// `scope` is the workspace and `dir`'s place in it, for a disposable folder:
/// a worktree of a repository outside the workspace stops the removal
/// (`outside_worktree`). Without it (Noon's own registration folder) any
/// `.git` does.
fn empty_folder(
    dir: &File,
    device: u64,
    deadline: Instant,
    depth: usize,
    scope: Option<(&Path, &Path)>,
    count: &mut u64,
    check: &mut dyn FnMut() -> Result<()>,
) -> Result<u64> {
    if depth > DISPOSABLE_DEPTH {
        bail!("Disposable folder is nested too deeply; remaining files retained");
    }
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
    let mut removed = 0;
    for leaf in children_up_to(dir, deadline, DISPOSABLE_LIMIT as usize)? {
        live(deadline)?;
        if leaf == ".git"
            && match scope {
                None => true,
                Some((workspace, folder)) => outside_worktree(dir, workspace, folder)?,
            }
        {
            bail!(
                "A worktree of another repository appeared in a disposable folder; remaining files retained"
            );
        }
        let stat = lstat_at(dir, &leaf)?;
        if stat.st_dev as u64 != device {
            bail!("Cleanup refuses filesystem mount boundaries; remaining files retained");
        }
        let folder = is_directory_mode(&stat);
        if folder {
            let child = open_at(dir, &leaf, true)?;
            let opened = child.metadata()?;
            if opened.dev() != stat.st_dev as u64 || opened.ino() != stat.st_ino {
                bail!("Disposable folder changed during cleanup; remaining files retained");
            }
            let inner = scope.map(|(workspace, folder)| (workspace, folder.join(&leaf)));
            removed += empty_folder(
                &child,
                device,
                deadline,
                depth + 1,
                inner
                    .as_ref()
                    .map(|(workspace, folder)| (*workspace, folder.as_path())),
                count,
                check,
            )?;
        } else {
            removed += allocated(&stat);
        }
        let flags = if folder { libc::AT_REMOVEDIR } else { 0 };
        if unsafe { libc::unlinkat(dir.as_raw_fd(), name(&leaf)?.as_ptr(), flags) } != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        *count += 1;
        if (*count).is_multiple_of(1000) {
            check()?;
        }
    }
    Ok(removed)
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
    let mut count = 0;
    empty_folder(
        &child,
        parent.device,
        deadline,
        0,
        None,
        &mut count,
        &mut || Ok(()),
    )?;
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

/// WL4: refuses a workspace holding, in any folder, a worktree of a repository
/// outside it (`outside_worktree`) or a mount. Its own `.git` is its own.
pub(crate) fn holds_no_outside_worktree(workspace: &Path, deadline: Instant) -> Result<()> {
    let root = directory(workspace)?;
    let device = root.metadata()?.dev();
    for leaf in children_up_to(&root, deadline, DISPOSABLE_LIMIT as usize)? {
        let stat = lstat_at(&root, &leaf)?;
        if !is_directory_mode(&stat) {
            continue;
        }
        if stat.st_dev as u64 != device {
            bail!(Uncleanable(format!(
                "{} is a mounted volume; nothing was deleted",
                Path::new(&leaf).display()
            )));
        }
        measure_in(
            &open_at(&root, &leaf, true)?,
            workspace,
            Path::new(&leaf),
            device,
            deadline,
            1,
            true,
            &mut Usage::default(),
            &mut BTreeSet::new(),
        )?;
    }
    Ok(())
}

fn not_found(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<std::io::Error>()
        .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound)
}

/// WL4: deletes a workspace already renamed to `trash/leaf`; `original` is
/// where it was, which is what the worktrees inside it still name.
pub(crate) fn remove_discarded(
    trash: &Path,
    leaf: &OsStr,
    original: &Path,
    deadline: Instant,
) -> Result<()> {
    let parent = directory(trash)?;
    let device = parent.metadata()?.dev();
    let stat = lstat_at(&parent, leaf)?;
    if !is_directory_mode(&stat) || stat.st_dev as u64 != device {
        bail!("Not a workspace folder; kept");
    }
    let child = open_at(&parent, leaf, true)?;
    // Its own link to the repository, whose registration is already gone.
    match lstat_at(&child, OsStr::new(".git")) {
        Ok(stat) if stat.st_mode & libc::S_IFMT == libc::S_IFREG => {
            if unsafe { libc::unlinkat(child.as_raw_fd(), name(OsStr::new(".git"))?.as_ptr(), 0) }
                != 0
            {
                return Err(std::io::Error::last_os_error().into());
            }
        }
        Ok(_) => {}
        Err(error) if not_found(&error) => {}
        Err(error) => return Err(error),
    }
    empty_folder(
        &child,
        device,
        deadline,
        0,
        Some((original, Path::new(""))),
        &mut 0,
        &mut || Ok(()),
    )?;
    if unsafe { libc::unlinkat(parent.as_raw_fd(), name(leaf)?.as_ptr(), libc::AT_REMOVEDIR) } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(())
}

#[cfg(test)]
mod tests;
