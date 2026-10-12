//! Fixed-manifest removal for explicitly admitted cleanup only. No recursive
//! sweeping, Git subprocesses, symlink traversal, recovery retry or discovery.
//! The caller owns the journal, repository/ISO locks and stopped-session proof.
//! External writers must remain closed throughout deletion (accepted boundary A).
use crate::inspection::check_cancelled;
use anyhow::{bail, Context, Result};
use iso_code::restricted::DirectoryIdentity;
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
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
const ENTRY_LIMIT: usize = 20_000;
const BYTE_LIMIT: u64 = 1024 * 1024 * 1024;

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
struct Node {
    stamp: Stamp,
    digest: Option<String>,
}
impl Node {
    fn is_directory(&self) -> bool {
        self.digest.is_none()
    }
}

pub(crate) struct Tree {
    identity: DirectoryIdentity,
    parent_identity: DirectoryIdentity,
    root: File,
    parent: File,
    root_stamp: Stamp,
    nodes: BTreeMap<PathBuf, Node>,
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
#[cfg(target_os = "macos")]
fn errno() -> *mut libc::c_int {
    unsafe { libc::__error() }
}
#[cfg(not(target_os = "macos"))]
fn errno() -> *mut libc::c_int {
    unsafe { libc::__errno_location() }
}
fn children(file: &File, deadline: Instant) -> Result<Vec<OsString>> {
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
        if names.len() > ENTRY_LIMIT {
            bail!("Cleanup entry limit exceeded; retained");
        }
    }
    names.sort();
    Ok(names)
}
fn named_stamp(parent: &File, leaf: &OsStr, is_directory: bool) -> Result<Stamp> {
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
    // Open without following links, then bind the descriptor to fstatat's entry.
    let stat = unsafe { stat.assume_init() };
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
        digest: Some(format!("{:x}", hash.finalize())),
    })
}
fn walk(
    file: &File,
    prefix: &Path,
    result: &mut BTreeMap<PathBuf, Node>,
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
                    digest: None,
                },
            );
            walk(
                &child,
                &relative,
                result,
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
    pub(crate) fn capture(path: &Path, deadline: Instant) -> Result<Self> {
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
            deadline,
        };
        walk(
            &value.root,
            Path::new(""),
            &mut value.nodes,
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
            > 4 * 1024 * 1024
        {
            bail!("Cleanup manifest name budget exceeded");
        }
        value.verify()?;
        Ok(value)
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
        for path in paths {
            boundary(&path)?;
            let node = self.nodes.get(&path).context("Manifest entry missing")?;
            let parent = self.parent_for(&path)?;
            let leaf = path.file_name().context("Manifest leaf missing")?;
            if node.is_directory() {
                let child = open_at(&parent, leaf, true)?;
                if !children(&child, self.deadline)?.is_empty() {
                    bail!("Unexpected cleanup entries remain; retained");
                }
            } else {
                if file_node(&parent, leaf, self.deadline, &mut 0)? != *node {
                    bail!("Cleanup file changed; retained");
                }
            }
            validate(self.nodes.contains_key(Path::new(".git")))?;
            self.root_valid()?;
            let current_parent = self.parent_for(&path)?;
            if Stamp::directory(&current_parent.metadata()?)
                != Stamp::directory(&parent.metadata()?)
            {
                bail!("Cleanup parent changed after validation; retained");
            }
            if named_stamp(&current_parent, leaf, node.is_directory())? != node.stamp {
                bail!("Cleanup original entry changed; retained");
            }
            let flags = if node.is_directory() {
                libc::AT_REMOVEDIR
            } else {
                0
            };
            if unsafe { libc::unlinkat(current_parent.as_raw_fd(), name(leaf)?.as_ptr(), flags) }
                != 0
            {
                return Err(std::io::Error::last_os_error().into());
            }
            current_parent.sync_all()?;
            if !node.is_directory() {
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
        Tree::capture(p, Instant::now() + Duration::from_secs(5)).unwrap()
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
        assert!(Tree::capture(&alias, Instant::now() + Duration::from_secs(5)).is_err());
        let fifo = name(p.join("fifo").as_os_str()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        assert!(Tree::capture(&p, Instant::now() + Duration::from_secs(5)).is_err());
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
}
