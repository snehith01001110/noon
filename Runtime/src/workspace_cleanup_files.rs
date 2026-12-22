//! Fixed-manifest removal for explicitly admitted cleanup only. No Git
//! subprocesses, symlink traversal, recovery retry or discovery.
//! The caller owns the journal, repository/ISO locks and stopped-session proof.
//! External writers must remain closed throughout deletion (accepted boundary A).
//!
//! Disposable entries (CL1: Git-ignored files and folders, Finder and agent
//! settings files) are listed by the caller and pinned by identity only. Their
//! contents are not hashed; a disposable folder is removed descriptor-relative,
//! never across a mount or through a symbolic link.
use crate::inspection::check_cancelled;
use anyhow::{bail, Context, Result};
use iso_code::restricted::DirectoryIdentity;
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::{CStr, CString, OsStr, OsString},
    fs::{self, File},
    io::Read,
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::MetadataExt,
        io::{AsRawFd, FromRawFd},
    },
    path::{Component, Path, PathBuf},
    time::Instant,
};
const ENTRY_LIMIT: usize = 200_000;
const BYTE_LIMIT: u64 = 2 * 1024 * 1024 * 1024;
const NAME_LIMIT: usize = 32 * 1024 * 1024;
/// Entries inside one disposable folder, and in one of its directories.
pub(crate) const DISPOSABLE_LIMIT: u64 = 2_000_000;
const DISPOSABLE_DEPTH: usize = 120;
/// The longest link target read (PATH_MAX on macOS is 1,024, on Linux 4,096).
const LINK_LIMIT: usize = 8192;

#[derive(Clone, Debug, Serialize, PartialEq, Eq)]
struct Stamp {
    device: u64,
    inode: u64,
    mode: u32,
    uid: u32,
    gid: u32,
    links: u64,
    size: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}
impl Stamp {
    /// Identity only: what a disposable entry is, not what it contains.
    fn identity(st: &libc::stat) -> Self {
        Self {
            device: st.st_dev as u64,
            inode: st.st_ino,
            mode: u32::from(st.st_mode),
            uid: st.st_uid,
            gid: st.st_gid,
            links: 0,
            size: 0,
            modified: (0, 0),
            changed: (0, 0),
        }
    }
    fn file(m: &fs::Metadata) -> Self {
        Self {
            device: m.dev(),
            inode: m.ino(),
            mode: m.mode(),
            uid: m.uid(),
            gid: m.gid(),
            links: m.nlink(),
            size: m.len(),
            modified: (m.mtime(), m.mtime_nsec()),
            changed: (m.ctime(), m.ctime_nsec()),
        }
    }
    /// A symbolic link itself, never what it names.
    fn link(st: &libc::stat) -> Self {
        Self {
            device: st.st_dev as u64,
            inode: st.st_ino,
            mode: u32::from(st.st_mode),
            uid: st.st_uid,
            gid: st.st_gid,
            links: st.st_nlink as u64,
            size: st.st_size as u64,
            modified: (st.st_mtime, st.st_mtime_nsec),
            changed: (st.st_ctime, st.st_ctime_nsec),
        }
    }
    fn directory(m: &fs::Metadata) -> Self {
        let mut value = Self::file(m);
        // Removing our own children changes directory times, size and link count.
        // Names and identities are compared separately; these are not authority.
        value.links = 0;
        value.size = 0;
        value.modified = (0, 0);
        value.changed = (0, 0);
        value
    }
}
#[derive(Clone, Debug, Serialize, PartialEq, Eq)]
enum Content {
    Directory,
    File(String),
    /// WL2: a tracked symbolic link, by the SHA-256 of the path it names. The
    /// link is read and removed; what it names is never opened.
    Link(String),
    /// Pinned by identity; a folder's contents are removed without a manifest.
    Disposable,
}
#[derive(Clone, Debug, Serialize, PartialEq, Eq)]
struct Node {
    stamp: Stamp,
    content: Content,
}
impl Node {
    fn is_directory(&self) -> bool {
        self.content == Content::Directory
    }
}

pub(crate) struct Tree {
    identity: DirectoryIdentity,
    parent_identity: DirectoryIdentity,
    root: File,
    parent: File,
    root_stamp: Stamp,
    nodes: BTreeMap<PathBuf, Node>,
    disposable: BTreeSet<PathBuf>,
    deadline: Instant,
}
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
fn children(file: &File, deadline: Instant) -> Result<Vec<OsString>> {
    children_up_to(file, deadline, ENTRY_LIMIT)
}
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
fn is_link_mode(st: &libc::stat) -> bool {
    st.st_mode & libc::S_IFMT == libc::S_IFLNK
}
/// The path a symbolic link names, read without following it.
fn read_link_at(parent: &File, leaf: &OsStr) -> Result<Vec<u8>> {
    let mut buffer = vec![0u8; LINK_LIMIT + 1];
    let read = unsafe {
        libc::readlinkat(
            parent.as_raw_fd(),
            name(leaf)?.as_ptr(),
            buffer.as_mut_ptr().cast(),
            buffer.len(),
        )
    };
    if read < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    if read as usize > LINK_LIMIT {
        bail!("A link's target is too long to check; retained");
    }
    buffer.truncate(read as usize);
    Ok(buffer)
}
/// WL2: a symbolic link's node. Its target is read between two looks at the
/// link itself, which must agree; a link shared by hard links is refused, as a
/// shared file is.
fn link_node(parent: &File, leaf: &OsStr) -> Result<Node> {
    let before = lstat_at(parent, leaf)?;
    if !is_link_mode(&before) || before.st_nlink != 1 {
        bail!("Cleanup refuses special and shared files");
    }
    let target = read_link_at(parent, leaf)?;
    let stamp = Stamp::link(&before);
    if Stamp::link(&lstat_at(parent, leaf)?) != stamp || target.len() as u64 != stamp.size {
        bail!("Cleanup link changed during verification; retained");
    }
    Ok(Node {
        stamp,
        content: Content::Link(format!("{:x}", Sha256::digest(&target))),
    })
}
fn named_stamp(parent: &File, leaf: &OsStr, is_directory: bool) -> Result<Stamp> {
    // Open without following links, then bind the descriptor to fstatat's entry.
    let stat = lstat_at(parent, leaf)?;
    let file = open_at(parent, leaf, is_directory)?;
    let m = file.metadata()?;
    if m.dev() != stat.st_dev as u64 || m.ino() != stat.st_ino {
        bail!("Cleanup entry was replaced; retained");
    }
    if is_directory && !m.is_dir() || !is_directory && (!m.is_file() || m.nlink() != 1) {
        bail!("Cleanup refuses symlinks, special and shared files");
    }
    Ok(if is_directory {
        Stamp::directory(&m)
    } else {
        Stamp::file(&m)
    })
}
fn file_node(parent: &File, leaf: &OsStr, deadline: Instant, budget: &mut u64) -> Result<Node> {
    let mut file = open_at(parent, leaf, false)?;
    let m = file.metadata()?;
    if !m.is_file() || m.nlink() != 1 {
        bail!("Cleanup refuses symlinks, special and shared files");
    }
    let stamp = Stamp::file(&m);
    *budget = budget
        .checked_add(m.len())
        .context("Cleanup byte budget overflow")?;
    if *budget > BYTE_LIMIT {
        bail!("Cleanup content budget exceeded; retained");
    }
    let mut hash = Sha256::new();
    let mut buffer = [0; 65536];
    let mut count = 0u64;
    loop {
        live(deadline)?;
        let n = file.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        count += n as u64;
        if count > stamp.size {
            bail!("Cleanup file grew during verification; retained");
        }
        hash.update(&buffer[..n]);
    }
    if count != stamp.size
        || Stamp::file(&file.metadata()?) != stamp
        || named_stamp(parent, leaf, false)? != stamp
    {
        bail!("Cleanup file changed during verification; retained");
    }
    Ok(Node {
        stamp,
        content: Content::File(format!("{:x}", hash.finalize())),
    })
}
#[allow(clippy::too_many_arguments)] // One recursive walk shared by capture and verify.
fn walk(
    file: &File,
    prefix: &Path,
    result: &mut BTreeMap<PathBuf, Node>,
    disposable: &BTreeSet<PathBuf>,
    deadline: Instant,
    device: u64,
    budget: &mut u64,
    depth: usize,
) -> Result<()> {
    if depth > 128 {
        bail!("Cleanup directory depth exceeds its limit");
    }
    for leaf in children(file, deadline)? {
        live(deadline)?;
        let relative = prefix.join(&leaf);
        if result.len() >= ENTRY_LIMIT || relative.as_os_str().len() > 4096 {
            bail!("Cleanup manifest limit exceeded");
        }
        if disposable.contains(&relative) {
            let stat = lstat_at(file, &leaf)?;
            if stat.st_dev as u64 != device {
                bail!("Cleanup refuses filesystem mount boundaries");
            }
            result.insert(
                relative,
                Node {
                    stamp: Stamp::identity(&stat),
                    content: Content::Disposable,
                },
            );
            continue;
        }
        let stat = lstat_at(file, &leaf)?;
        if is_link_mode(&stat) {
            if stat.st_dev as u64 != device {
                bail!("Cleanup refuses filesystem mount boundaries");
            }
            result.insert(relative, link_node(file, &leaf)?);
            continue;
        }
        let child = open_at(file, &leaf, false)?;
        let m = child.metadata()?;
        if m.dev() != device {
            bail!("Cleanup refuses filesystem mount boundaries");
        }
        if m.is_dir() {
            let stamp = Stamp::directory(&m);
            if named_stamp(file, &leaf, true)? != stamp {
                bail!("Cleanup directory changed");
            }
            result.insert(
                relative.clone(),
                Node {
                    stamp,
                    content: Content::Directory,
                },
            );
            walk(
                &child,
                &relative,
                result,
                disposable,
                deadline,
                device,
                budget,
                depth + 1,
            )?;
        } else {
            result.insert(relative, file_node(file, &leaf, deadline, budget)?);
        }
    }
    Ok(())
}
impl Tree {
    /// `disposable` lists workspace-relative entries removed without a content
    /// manifest; everything else is hashed and must be unchanged at removal.
    pub(crate) fn capture(
        path: &Path,
        deadline: Instant,
        disposable: BTreeSet<PathBuf>,
    ) -> Result<Self> {
        live(deadline)?;
        let identity = DirectoryIdentity::capture(path)?;
        let parent_path = path.parent().context("Cleanup workspace parent missing")?;
        let parent_identity = DirectoryIdentity::capture(parent_path)?;
        let parent = directory(parent_path)?;
        let root = open_at(
            &parent,
            path.file_name().context("Cleanup workspace name missing")?,
            true,
        )?;
        let root_stamp = Stamp::directory(&root.metadata()?);
        if root_stamp.device != identity.device || root_stamp.inode != identity.inode {
            bail!("Cleanup workspace changed");
        }
        let mut value = Self {
            identity,
            parent_identity,
            root,
            parent,
            root_stamp,
            nodes: BTreeMap::new(),
            disposable,
            deadline,
        };
        walk(
            &value.root,
            Path::new(""),
            &mut value.nodes,
            &value.disposable,
            deadline,
            value.root_stamp.device,
            &mut 0,
            0,
        )?;
        if value
            .nodes
            .keys()
            .map(|p| p.as_os_str().len())
            .sum::<usize>()
            > NAME_LIMIT
        {
            bail!("Cleanup manifest name budget exceeded");
        }
        value.verify()?;
        Ok(value)
    }
    /// Removal of a large admitted workspace may outlast the admission budget.
    pub(crate) fn extend_deadline(&mut self, deadline: Instant) {
        self.deadline = self.deadline.max(deadline);
    }
    /// Manifest entries (each validated before its own removal).
    pub(crate) fn len(&self) -> usize {
        self.nodes.len()
    }
    pub(crate) fn digest(&self) -> Result<String> {
        // Stable original evidence only; this digest never authorizes recovery.
        Ok(format!(
            "{:x}",
            Sha256::digest(serde_json::to_vec(&(&self.root_stamp, &self.nodes))?)
        ))
    }
    fn root_valid(&self) -> Result<()> {
        live(self.deadline)?;
        self.identity.validate()?;
        self.parent_identity.validate()?;
        if Stamp::directory(&self.root.metadata()?) != self.root_stamp
            || named_stamp(
                &self.parent,
                self.identity
                    .path
                    .file_name()
                    .context("Missing original leaf")?,
                true,
            )? != self.root_stamp
        {
            bail!("Cleanup original workspace directory changed; retained");
        }
        Ok(())
    }
    pub(crate) fn verify(&self) -> Result<()> {
        self.root_valid()?;
        let mut observed = BTreeMap::new();
        walk(
            &self.root,
            Path::new(""),
            &mut observed,
            &self.disposable,
            self.deadline,
            self.root_stamp.device,
            &mut 0,
            0,
        )?;
        if observed != self.nodes {
            bail!("Cleanup file inventory/content changed; remaining files retained");
        }
        self.root_valid()
    }
    fn parent_for(&self, path: &Path) -> Result<File> {
        let mut file = self.root.try_clone()?;
        let mut relative = PathBuf::new();
        for component in path
            .parent()
            .context("Manifest parent missing")?
            .components()
        {
            let Component::Normal(leaf) = component else {
                bail!("Invalid cleanup manifest component");
            };
            relative.push(leaf);
            file = open_at(&file, leaf, true)?;
            let node = self
                .nodes
                .get(&relative)
                .context("Manifest directory missing")?;
            if !node.is_directory() || Stamp::directory(&file.metadata()?) != node.stamp {
                bail!("Cleanup manifest directory changed; retained");
            }
        }
        Ok(file)
    }
    /// `validate` rechecks the original owner/locks/journal/administration. It
    /// runs after hashing and immediately before each exact unlink. A failure
    /// never falls back to recursive removal and may leave a partial workspace.
    /// Returns the bytes removed. `validate` also runs every 1,000 entries
    /// inside a disposable folder.
    pub(crate) fn remove(self, validate: impl Fn(bool) -> Result<()>) -> Result<u64> {
        self.remove_with(validate, |_| Ok(()))
    }
    fn remove_with(
        mut self,
        validate: impl Fn(bool) -> Result<()>,
        boundary: impl Fn(&Path) -> Result<()>,
    ) -> Result<u64> {
        self.verify()?;
        validate(self.nodes.contains_key(Path::new(".git")))?;
        self.root_valid()?;
        let mut paths: Vec<_> = self.nodes.keys().cloned().collect();
        paths.sort_by(|a, b| {
            b.components()
                .count()
                .cmp(&a.components().count())
                .then_with(|| a.cmp(b))
        });
        // Preserve the .git pointer until other files are gone; it is validated
        // by the caller throughout ordinary file effects.
        paths.retain(|p| p != Path::new(".git"));
        if self.nodes.contains_key(Path::new(".git")) {
            paths.push(PathBuf::from(".git"));
        }
        let mut removed = 0;
        // The caller's full proof (journal, locks, Git administration) costs
        // milliseconds; it runs before the first and the last removal and then
        // every 32 entries or 100 ms. Each entry's own identity, content and
        // parent checks still run immediately before its unlink.
        let last = paths.len().saturating_sub(1);
        let mut checked = Instant::now();
        for (index, path) in paths.into_iter().enumerate() {
            boundary(&path)?;
            let node = self.nodes.get(&path).context("Manifest entry missing")?;
            let parent = self.parent_for(&path)?;
            let leaf = path.file_name().context("Manifest leaf missing")?;
            match node.content {
                Content::Directory => {
                    let child = open_at(&parent, leaf, true)?;
                    if !children(&child, self.deadline)?.is_empty() {
                        bail!("Unexpected cleanup entries remain; retained");
                    }
                }
                Content::File(_) => {
                    if file_node(&parent, leaf, self.deadline, &mut 0)? != *node {
                        bail!("Cleanup file changed; retained");
                    }
                }
                Content::Link(_) => {
                    if link_node(&parent, leaf)? != *node {
                        bail!("Cleanup link changed; retained");
                    }
                }
                Content::Disposable => {
                    if Stamp::identity(&lstat_at(&parent, leaf)?) != node.stamp {
                        bail!("Cleanup disposable entry was replaced; retained");
                    }
                }
            }
            if index == 0
                || index == last
                || index.is_multiple_of(32)
                || checked.elapsed() >= std::time::Duration::from_millis(100)
            {
                validate(self.nodes.contains_key(Path::new(".git")))?;
                checked = Instant::now();
            }
            self.root_valid()?;
            let current_parent = self.parent_for(&path)?;
            if Stamp::directory(&current_parent.metadata()?)
                != Stamp::directory(&parent.metadata()?)
            {
                bail!("Cleanup parent changed after validation; retained");
            }
            let disposable = node.content == Content::Disposable;
            let stat = lstat_at(&current_parent, leaf)?;
            if disposable {
                if Stamp::identity(&stat) != node.stamp {
                    bail!("Cleanup disposable entry was replaced; retained");
                }
            } else if matches!(node.content, Content::Link(_)) {
                // Never opened: `unlinkat` below removes the link itself.
                if link_node(&current_parent, leaf)? != *node {
                    bail!("Cleanup original entry changed; retained");
                }
            } else if named_stamp(&current_parent, leaf, node.is_directory())? != node.stamp {
                bail!("Cleanup original entry changed; retained");
            }
            let folder = is_directory_mode(&stat);
            if disposable && folder {
                let child = open_at(&current_parent, leaf, true)?;
                let opened = child.metadata()?;
                if opened.dev() != stat.st_dev as u64 || opened.ino() != stat.st_ino {
                    bail!("Cleanup disposable folder was replaced; retained");
                }
                let mut count = 0;
                removed += empty_folder(
                    &child,
                    self.root_stamp.device,
                    self.deadline,
                    0,
                    Some((&self.identity.path, &path)),
                    &mut count,
                    &mut || validate(self.nodes.contains_key(Path::new(".git"))),
                )?;
            } else if disposable {
                removed += allocated(&stat);
            }
            let flags = if folder { libc::AT_REMOVEDIR } else { 0 };
            if unsafe { libc::unlinkat(current_parent.as_raw_fd(), name(leaf)?.as_ptr(), flags) }
                != 0
            {
                return Err(std::io::Error::last_os_error().into());
            }
            // One full flush of the workspace's parent follows the last removal;
            // an interrupted removal is never resumed from these entries.
            if !disposable && !folder {
                removed += node.stamp.size;
            }
            self.nodes.remove(&path);
        }
        boundary(Path::new(""))?;
        if !children(&self.root, self.deadline)?.is_empty() {
            bail!("Unexpected cleanup entries remain; retained");
        }
        validate(self.nodes.contains_key(Path::new(".git")))?;
        self.root_valid()?;
        if unsafe {
            libc::unlinkat(
                self.parent.as_raw_fd(),
                name(
                    self.identity
                        .path
                        .file_name()
                        .context("Missing workspace leaf")?,
                )?
                .as_ptr(),
                libc::AT_REMOVEDIR,
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        self.parent.sync_all()?;
        Ok(removed)
    }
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
    let named = Path::new(OsStr::from_bytes(named));
    let mut resolved = if named.is_absolute() {
        PathBuf::new()
    } else {
        workspace.join(folder)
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
    Ok(!resolved.starts_with(workspace))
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

/// A tracked file of the commit an interrupted cleanup's workspace is put
/// back to (CL8).
#[derive(Clone, Debug)]
pub(crate) struct TrackedFile {
    pub(crate) path: PathBuf,
    pub(crate) executable: bool,
    /// WL2: a symbolic link; its blob is the path it names.
    pub(crate) link: bool,
    pub(crate) oid: String,
}

fn not_found(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<std::io::Error>()
        .is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound)
}

/// The workspace's original folder, opened without following links and
/// bound to its recorded identity.
fn bound_root(identity: &DirectoryIdentity) -> Result<File> {
    identity.validate()?;
    let root = directory(&identity.path)?;
    let opened = root.metadata()?;
    // RID1: the recorded folder by inode; its device number can be an earlier
    // boot's.
    if opened.ino() != identity.inode {
        bail!("The workspace folder changed; nothing was changed");
    }
    Ok(root)
}

fn components(path: &Path) -> Result<Vec<&OsStr>> {
    let parts: Vec<_> = path
        .components()
        .map(|c| match c {
            Component::Normal(leaf) => Ok(leaf),
            _ => bail!("Invalid tracked path"),
        })
        .collect::<Result<_>>()?;
    if parts.is_empty() || parts[0] == OsStr::new(".git") {
        bail!("Invalid tracked path");
    }
    Ok(parts)
}

fn in_the_way(path: &Path, error: anyhow::Error) -> anyhow::Error {
    let blocked = error
        .downcast_ref::<std::io::Error>()
        .and_then(std::io::Error::raw_os_error)
        .is_some_and(|code| code == libc::ENOTDIR || code == libc::ELOOP);
    if !blocked {
        return error;
    }
    anyhow::anyhow!(
        "A file or link stands where this workspace has a folder ({}), so Noon changed nothing",
        path.display()
    )
}
fn other_volume(path: &Path) -> anyhow::Error {
    anyhow::anyhow!(
        "{} is on another volume, so Noon changed nothing",
        path.display()
    )
}

/// CL8: the indexes of `files` absent from the workspace. Only a missing path
/// counts; whatever is present is left alone. A folder on the way that is a
/// link, a file or on another volume refuses.
pub(crate) fn absent_files(
    root: &DirectoryIdentity,
    files: &[TrackedFile],
    deadline: Instant,
) -> Result<Vec<usize>> {
    let top = bound_root(root)?;
    // The root's volume as opened now (RID1: the recorded device number can be
    // an earlier boot's).
    let volume = top.metadata()?.dev();
    let mut absent = Vec::new();
    'files: for (index, file) in files.iter().enumerate() {
        live(deadline)?;
        let parts = components(&file.path)?;
        let mut folder = top.try_clone()?;
        let mut walked = PathBuf::new();
        for leaf in &parts[..parts.len() - 1] {
            walked.push(leaf);
            match open_at(&folder, leaf, true) {
                Ok(next) if next.metadata()?.dev() == volume => folder = next,
                Ok(_) => return Err(other_volume(&walked)),
                Err(error) if not_found(&error) => {
                    absent.push(index);
                    continue 'files;
                }
                Err(error) => return Err(in_the_way(&walked, error)),
            }
        }
        match lstat_at(&folder, parts[parts.len() - 1]) {
            Ok(_) => {}
            Err(error) if not_found(&error) => absent.push(index),
            Err(error) => return Err(error),
        }
    }
    Ok(absent)
}

fn rename_new(folder: &File, from: &CStr, to: &CStr) -> std::io::Result<()> {
    crate::platform::rename_new(folder, from, to)
}

/// CL8: "folder (3 items: a, b, c)" for a refusal, naming up to five.
pub(crate) fn describe_entries(folder: &Path, names: &[OsString]) -> String {
    let shown: Vec<_> = names
        .iter()
        .take(5)
        .map(|n| n.to_string_lossy().into_owned())
        .collect();
    let more = names.len().saturating_sub(shown.len());
    format!(
        "{} holds {} item{} Noon didn't expect: {}{}",
        folder.display(),
        names.len(),
        if names.len() == 1 { "" } else { "s" },
        shown.join(", "),
        if more > 0 {
            format!(" and {more} more")
        } else {
            String::new()
        }
    )
}

/// CL8: whether a name in an interrupted deletion's folder is only what the
/// deletion left: Finder's settings file, or the workspace's Git link.
pub(crate) fn leftover_name(name: &OsStr) -> bool {
    name == OsStr::new(".DS_Store") || name == OsStr::new(".git")
}

/// CL8: remove an interrupted deletion's original workspace folder holding
/// nothing but leftovers: Finder's `.DS_Store` (a regular file with one link,
/// written while a Finder window showed the folder) and the original `.git`
/// link (its identity is `pointer`, and `check_pointer` proves its bytes).
/// Each is unlinked descriptor-relative after an identity check, never
/// through a link; anything else refuses, naming what was found.
pub(crate) fn remove_leftovers(
    root: &DirectoryIdentity,
    pointer: Option<(u64, u64)>,
    check_pointer: &dyn Fn() -> Result<()>,
    deadline: Instant,
) -> Result<()> {
    root.validate()?;
    let parent_path = root.path.parent().context("Workspace parent missing")?;
    let leaf = root.path.file_name().context("Workspace name missing")?;
    let parent = directory(parent_path)?;
    let folder = open_at(&parent, leaf, true)?;
    let opened = folder.metadata()?;
    // RID1: the recorded folder by inode; its device number can be an earlier
    // boot's.
    if opened.ino() != root.inode {
        bail!("The workspace folder changed; nothing was changed");
    }
    let names = children(&folder, deadline)?;
    if names.iter().any(|n| !leftover_name(n)) {
        bail!(
            "Noon changed nothing: {}. Move them out, then finish the cleanup again.",
            describe_entries(&root.path, &names)
        );
    }
    for entry in &names {
        let stat = lstat_at(&folder, entry)?;
        let identity = (stat.st_dev as u64, stat.st_ino);
        let regular = stat.st_mode & libc::S_IFMT == libc::S_IFREG && stat.st_nlink == 1;
        let expected = if entry == OsStr::new(".git") {
            check_pointer()?;
            // The recorded pointer file by inode (RID1: its recorded device
            // number can be an earlier boot's).
            pointer.is_some_and(|(_, inode)| inode == identity.1)
        } else {
            true
        };
        if !regular || !expected {
            bail!(
                "Noon changed nothing: {}. Move them out, then finish the cleanup again.",
                describe_entries(&root.path, std::slice::from_ref(entry))
            );
        }
        // Bind the name to what was checked: opened without following links.
        let file = open_at(&folder, entry, false)?;
        let m = file.metadata()?;
        if (m.dev(), m.ino()) != identity || lstat_at(&folder, entry)?.st_ino != stat.st_ino {
            bail!("A leftover file changed; nothing more was changed");
        }
        if unsafe { libc::unlinkat(folder.as_raw_fd(), name(entry)?.as_ptr(), 0) } != 0 {
            return Err(std::io::Error::last_os_error().into());
        }
    }
    folder.sync_all()?;
    if unsafe { libc::unlinkat(parent.as_raw_fd(), name(leaf)?.as_ptr(), libc::AT_REMOVEDIR) } != 0
    {
        return Err(std::io::Error::last_os_error().into());
    }
    parent.sync_all()?;
    Ok(())
}

/// CL8: write one absent tracked file back, never over an existing path.
/// Missing folders are created; the bytes go to a temporary name fixed by
/// `token` in the same folder (rewritten if an interrupted attempt left it)
/// and are renamed in only while the path is still absent. Returns false
/// when the path is present (left alone).
pub(crate) fn restore_file(
    root: &DirectoryIdentity,
    file: &TrackedFile,
    content: &[u8],
    token: &str,
) -> Result<bool> {
    if token.is_empty() || !token.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') {
        bail!("Invalid restore token");
    }
    let parts = components(&file.path)?;
    let mut folder = bound_root(root)?;
    // The root's volume as opened now (RID1).
    let volume = folder.metadata()?.dev();
    let mut walked = PathBuf::new();
    for leaf in &parts[..parts.len() - 1] {
        walked.push(leaf);
        let next = match open_at(&folder, leaf, true) {
            Err(error) if not_found(&error) => {
                if unsafe { libc::mkdirat(folder.as_raw_fd(), name(leaf)?.as_ptr(), 0o755) } != 0 {
                    let error = std::io::Error::last_os_error();
                    if error.kind() != std::io::ErrorKind::AlreadyExists {
                        return Err(error.into());
                    }
                }
                folder.sync_all()?;
                open_at(&folder, leaf, true).map_err(|error| in_the_way(&walked, error))?
            }
            Err(error) => return Err(in_the_way(&walked, error)),
            Ok(next) => next,
        };
        if next.metadata()?.dev() != volume {
            return Err(other_volume(&walked));
        }
        folder = next;
    }
    let leaf = name(parts[parts.len() - 1])?;
    match lstat_at(&folder, parts[parts.len() - 1]) {
        Ok(_) => return Ok(false),
        Err(error) if not_found(&error) => {}
        Err(error) => return Err(error),
    }
    if file.link {
        // A link is made in one step and never over an existing path.
        if content.is_empty() || content.contains(&0) || content.len() > LINK_LIMIT {
            bail!("A link's recorded target can't be put back; nothing was overwritten");
        }
        let target = CString::new(content)?;
        if unsafe { libc::symlinkat(target.as_ptr(), folder.as_raw_fd(), leaf.as_ptr()) } != 0 {
            let error = std::io::Error::last_os_error();
            if error.kind() == std::io::ErrorKind::AlreadyExists {
                return Ok(false);
            }
            return Err(error.into());
        }
        folder.sync_all()?;
        return Ok(true);
    }
    let temporary = CString::new(format!(".noon-restore-{token}"))?;
    let fd = unsafe {
        libc::openat(
            folder.as_raw_fd(),
            temporary.as_ptr(),
            // Nonblocking: a FIFO here fails at once instead of waiting.
            libc::O_WRONLY | libc::O_CREAT | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
            0o600 as libc::c_uint,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let mut written = unsafe { File::from_raw_fd(fd) };
    let meta = written.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.uid() != unsafe { libc::geteuid() } {
        bail!("Unexpected temporary file in the workspace; nothing was overwritten");
    }
    written.set_len(0)?;
    std::io::Write::write_all(&mut written, content)?;
    let mode = if file.executable { 0o755 } else { 0o644 };
    if unsafe { libc::fchmod(written.as_raw_fd(), mode) } != 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    written.sync_all()?;
    match rename_new(&folder, &temporary, &leaf) {
        Ok(()) => {}
        // The path appeared meanwhile: keep it, and leave no temporary file.
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
            if unsafe { libc::unlinkat(folder.as_raw_fd(), temporary.as_ptr(), 0) } != 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            return Ok(false);
        }
        Err(error) => return Err(error.into()),
    }
    folder.sync_all()?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{os::unix::fs::symlink, time::Duration};
    fn fixture() -> (tempfile::TempDir, PathBuf) {
        let t = tempfile::tempdir().unwrap();
        let p = t.path().canonicalize().unwrap().join("workspace");
        fs::create_dir(&p).unwrap();
        fs::create_dir(p.join("src")).unwrap();
        fs::write(p.join("src/code"), b"saved code").unwrap();
        fs::write(p.join(".git"), b"original admin pointer").unwrap();
        (t, p)
    }
    fn tree(p: &Path) -> Tree {
        Tree::capture(p, Instant::now() + Duration::from_secs(5), BTreeSet::new()).unwrap()
    }
    #[test]
    fn disposable_folders_go_whole_without_following_links_or_crossing_into_repositories() {
        use std::os::unix::fs::PermissionsExt;
        let (_t, p) = fixture();
        let outside = p.with_file_name("outside");
        fs::create_dir(&outside).unwrap();
        fs::write(outside.join("keep"), b"keep").unwrap();
        let build = p.join("src/build");
        fs::create_dir_all(build.join("deep/er")).unwrap();
        fs::write(build.join("deep/er/out.o"), b"object").unwrap();
        symlink(&outside, build.join("link")).unwrap();
        fs::hard_link(outside.join("keep"), build.join("hard")).unwrap();
        fs::create_dir(build.join("readonly")).unwrap();
        fs::write(build.join("readonly/file"), b"x").unwrap();
        fs::set_permissions(build.join("readonly"), fs::Permissions::from_mode(0o500)).unwrap();
        fs::write(p.join(".DS_Store"), b"finder").unwrap();
        let usage = measure(
            &build,
            Path::new("src/build"),
            Instant::now() + Duration::from_secs(5),
            true,
        )
        .unwrap();
        assert_eq!(usage.entries, 7);
        let a = Tree::capture(
            &p,
            Instant::now() + Duration::from_secs(5),
            BTreeSet::from([PathBuf::from("src/build"), PathBuf::from(".DS_Store")]),
        )
        .unwrap();
        a.remove(|_| Ok(())).unwrap();
        assert!(!p.exists());
        assert_eq!(fs::read(outside.join("keep")).unwrap(), b"keep");

        // WL2: repositories of their own go with the ignored folder holding them.
        let (_t, p) = fixture();
        let deadline = Instant::now() + Duration::from_secs(5);
        for clone in ["vendor/lib", "vendor/.build/checkouts/pkg"] {
            fs::create_dir_all(p.join(clone).join(".git/objects")).unwrap();
        }
        // And a worktree of one of them, absolute or relative.
        for (folder, named) in [
            (
                "vendor/tree",
                p.join("vendor/lib/.git/worktrees/tree")
                    .display()
                    .to_string(),
            ),
            ("vendor/near", "../lib/.git/worktrees/near".into()),
        ] {
            fs::create_dir_all(p.join(folder)).unwrap();
            fs::write(p.join(folder).join(".git"), format!("gitdir: {named}\n")).unwrap();
        }
        measure(&p.join("vendor"), Path::new("vendor"), deadline, true).unwrap();
        let a = Tree::capture(&p, deadline, BTreeSet::from([PathBuf::from("vendor")])).unwrap();
        a.remove(|_| Ok(())).unwrap();
        assert!(!p.exists());
    }

    #[test]
    fn an_outside_repositorys_worktree_in_an_ignored_folder_is_never_deleted() {
        for named in ["/elsewhere/repo/.git/worktrees/tree", "../../../repo/.git"] {
            let (_t, p) = fixture();
            fs::create_dir_all(p.join("vendor/tree")).unwrap();
            fs::write(p.join("vendor/tree/work"), b"uncommitted").unwrap();
            fs::write(
                p.join("vendor/tree/.git"),
                format!("gitdir: {named}\n").as_bytes(),
            )
            .unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            let refused =
                measure(&p.join("vendor"), Path::new("vendor"), deadline, true).unwrap_err();
            assert!(
                refused.downcast_ref::<Uncleanable>().is_some(),
                "{refused:#}"
            );
            // Also when it appears after the check: its files stay.
            let a = Tree::capture(&p, deadline, BTreeSet::from([PathBuf::from("vendor")])).unwrap();
            assert!(a.remove(|_| Ok(())).is_err());
            assert_eq!(
                fs::read(p.join("vendor/tree/work")).unwrap(),
                b"uncommitted"
            );
        }
    }

    #[test]
    fn a_tracked_link_is_removed_itself_and_a_changed_one_kept() {
        let (_t, p) = fixture();
        let outside = p.with_file_name("outside");
        fs::create_dir(&outside).unwrap();
        fs::write(outside.join("keep"), b"keep").unwrap();
        symlink(&outside, p.join("folder-link")).unwrap();
        symlink(outside.join("keep"), p.join("src/file-link")).unwrap();
        symlink("nowhere", p.join("dangling")).unwrap();
        // Pointed elsewhere after the check: everything stays.
        let a = tree(&p);
        fs::remove_file(p.join("dangling")).unwrap();
        symlink("elsewhere", p.join("dangling")).unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert!(p.join("src/file-link").is_symlink());
        tree(&p).remove(|_| Ok(())).unwrap();
        assert!(!p.exists());
        assert_eq!(fs::read(outside.join("keep")).unwrap(), b"keep");
    }

    #[test]
    fn replaced_disposable_entry_is_retained() {
        let (_t, p) = fixture();
        fs::create_dir(p.join("build")).unwrap();
        let a = Tree::capture(
            &p,
            Instant::now() + Duration::from_secs(5),
            BTreeSet::from([PathBuf::from("build")]),
        )
        .unwrap();
        fs::rename(p.join("build"), p.with_file_name("moved")).unwrap();
        fs::create_dir(p.join("build")).unwrap();
        fs::write(p.join("build/new"), b"keep").unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(fs::read(p.join("build/new")).unwrap(), b"keep");
    }

    #[test]
    fn fixed_manifest_removes_only_original_files_and_root() {
        let (_t, p) = fixture();
        let parent = p.parent().unwrap();
        fs::write(parent.join("source-sentinel"), b"source").unwrap();
        let a = tree(&p);
        assert_eq!(a.digest().unwrap().len(), 64);
        assert_eq!(a.remove(|_| Ok(())).unwrap(), 32);
        assert!(!p.exists());
        assert_eq!(fs::read(parent.join("source-sentinel")).unwrap(), b"source");
    }
    #[test]
    fn late_ignored_file_refuses_and_retains_it() {
        let (_t, p) = fixture();
        let a = tree(&p);
        fs::write(p.join(".DS_Store"), b"unsaved").unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(fs::read(p.join("src/code")).unwrap(), b"saved code");
        assert_eq!(fs::read(p.join(".DS_Store")).unwrap(), b"unsaved");
    }
    #[test]
    fn edited_same_size_file_refuses_without_deleting_originals() {
        let (_t, p) = fixture();
        let a = tree(&p);
        fs::write(p.join("src/code"), b"newer code").unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(fs::read(p.join("src/code")).unwrap(), b"newer code");
        assert!(p.join(".git").exists());
    }
    #[test]
    fn replacement_root_symlink_and_hardlink_refuse_without_external_effects() {
        for kind in [0, 1, 2] {
            let (_t, p) = fixture();
            let a = tree(&p);
            let external = p.with_file_name("external");
            fs::create_dir(&external).unwrap();
            fs::write(external.join("sentinel"), b"keep").unwrap();
            if kind == 0 {
                fs::rename(&p, p.with_file_name("old")).unwrap();
                fs::create_dir(&p).unwrap();
                fs::write(p.join("new"), b"keep").unwrap();
            } else {
                fs::remove_file(p.join("src/code")).unwrap();
                if kind == 1 {
                    symlink(external.join("sentinel"), p.join("src/code")).unwrap();
                } else {
                    fs::hard_link(external.join("sentinel"), p.join("src/code")).unwrap();
                }
            }
            assert!(a.remove(|_| Ok(())).is_err());
            assert_eq!(fs::read(external.join("sentinel")).unwrap(), b"keep");
            assert!(p.exists());
        }
    }
    #[test]
    fn admission_rejects_symlink_ancestor_and_special_file() {
        let (_t, p) = fixture();
        let alias = p.with_file_name("alias");
        symlink(&p, &alias).unwrap();
        assert!(Tree::capture(
            &alias,
            Instant::now() + Duration::from_secs(5),
            BTreeSet::new()
        )
        .is_err());
        let fifo = name(p.join("fifo").as_os_str()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        assert!(
            Tree::capture(&p, Instant::now() + Duration::from_secs(5), BTreeSet::new()).is_err()
        );
    }
    #[test]
    fn changed_nested_directory_never_follows_replacement() {
        let (_t, p) = fixture();
        let a = tree(&p);
        let old = p.join("old-src");
        fs::rename(p.join("src"), &old).unwrap();
        fs::create_dir(p.join("src")).unwrap();
        fs::write(p.join("src/code"), b"replacement").unwrap();
        assert!(a.remove(|_| Ok(())).is_err());
        assert_eq!(fs::read(old.join("code")).unwrap(), b"saved code");
        assert_eq!(fs::read(p.join("src/code")).unwrap(), b"replacement");
    }
    #[test]
    fn interruption_and_late_entry_during_effect_leave_remaining_files() {
        let (_t, p) = fixture();
        let a = tree(&p);
        assert!(a
            .remove_with(
                |_| Ok(()),
                |path| {
                    if path == Path::new("src") {
                        fs::write(p.join("src/late"), b"keep")?;
                    }
                    Ok(())
                }
            )
            .is_err());
        assert_eq!(fs::read(p.join("src/late")).unwrap(), b"keep");
        assert!(p.join(".git").exists());
        let (_t, p) = fixture();
        let a = tree(&p);
        assert!(a.remove_with(|_| Ok(()), |_| bail!("cancelled")).is_err());
        assert!(p.join("src/code").exists());
    }
    #[test]
    fn intermediate_parent_replacement_during_validator_refuses_before_unlink() {
        let (_t, p) = fixture();
        let a = tree(&p);
        let calls = std::cell::Cell::new(0);
        assert!(a
            .remove(|_| {
                let n = calls.get();
                calls.set(n + 1);
                if n == 1 {
                    fs::rename(p.join("src"), p.with_file_name("moved-src"))?;
                    fs::create_dir(p.join("src"))?;
                    fs::write(p.join("src/code"), b"replacement")?;
                }
                Ok(())
            })
            .is_err());
        assert_eq!(
            fs::read(p.with_file_name("moved-src").join("code")).unwrap(),
            b"saved code"
        );
        assert_eq!(fs::read(p.join("src/code")).unwrap(), b"replacement");
        assert!(p.join(".git").exists());
    }
    #[test]
    fn restore_writes_only_absent_files_never_through_links_and_resumes_its_own_leftover() {
        use std::os::unix::fs::PermissionsExt;
        let (t, p) = fixture();
        let root = DirectoryIdentity::capture(&p).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let file = |path: &str, executable| TrackedFile {
            path: path.into(),
            executable,
            link: false,
            oid: "0".repeat(40),
        };
        let files = [
            file("src/code", false),
            file("new/deep/tool", true),
            file("linked/x", false),
        ];
        let outside = t.path().canonicalize().unwrap().join("outside");
        fs::create_dir(&outside).unwrap();
        symlink(&outside, p.join("linked")).unwrap();
        // A link where a folder belongs refuses before anything is written.
        assert!(absent_files(&root, &files, deadline)
            .unwrap_err()
            .to_string()
            .contains("linked"));
        fs::remove_file(p.join("linked")).unwrap();
        assert_eq!(absent_files(&root, &files, deadline).unwrap(), vec![1, 2]);
        // Present files are never replaced.
        assert!(!restore_file(&root, &files[0], b"other", "ab-12").unwrap());
        assert_eq!(fs::read(p.join("src/code")).unwrap(), b"saved code");
        // A temporary file an interrupted attempt left is rewritten, then renamed in.
        fs::create_dir_all(p.join("new/deep")).unwrap();
        fs::write(p.join("new/deep/.noon-restore-ab-12"), b"partial").unwrap();
        assert!(restore_file(&root, &files[1], b"#!/bin/sh\n", "ab-12").unwrap());
        let tool = p.join("new/deep/tool");
        assert_eq!(fs::read(&tool).unwrap(), b"#!/bin/sh\n");
        assert_eq!(
            fs::metadata(&tool).unwrap().permissions().mode() & 0o777,
            0o755
        );
        assert!(!p.join("new/deep/.noon-restore-ab-12").exists());
        assert!(restore_file(&root, &files[2], b"x", "ab-12").unwrap());
        assert!(absent_files(&root, &files, deadline).unwrap().is_empty());
        // WL2: a link is put back as a link, never over an existing path.
        let mut link = file("src/link", false);
        link.link = true;
        assert!(restore_file(&root, &link, b"../nowhere", "ab-12").unwrap());
        assert_eq!(
            fs::read_link(root.path.join("src/link")).unwrap(),
            Path::new("../nowhere")
        );
        assert!(!restore_file(&root, &link, b"other", "ab-12").unwrap());
        assert!(fs::read_dir(&outside).unwrap().next().is_none());
        // A link in place of a folder is never followed while writing.
        fs::remove_dir_all(p.join("linked")).unwrap();
        symlink(&outside, p.join("linked")).unwrap();
        assert!(restore_file(&root, &files[2], b"x", "ab-12").is_err());
        assert!(fs::read_dir(&outside).unwrap().next().is_none());
        // Another folder at the workspace's path refuses.
        fs::rename(&p, p.with_file_name("moved")).unwrap();
        fs::create_dir(&p).unwrap();
        assert!(restore_file(&root, &files[1], b"x", "ab-12").is_err());
        assert!(fs::read_dir(&p).unwrap().next().is_none());
    }
}
